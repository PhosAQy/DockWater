import Foundation
import CoreAudio
import AudioToolbox
import Accelerate
import os

struct AudioSnapshot {
    let energyL: Float
    let energyR: Float
    let holdL: Float
    let holdR: Float
    let agitationL: Float
    let agitationR: Float
    let peak: Float
    let rawRMS: Float
    let bandsL: [Float]
    let bandsR: [Float]
    let isSilent: Bool
}

enum AudioTapStatus: Equatable {
    case idle
    case active
    case error(String)

    var label: String {
        switch self {
        case .idle: return "未启动"
        case .active: return "实时系统声音"
        case .error(let msg): return "采集异常：\(msg)"
        }
    }
}

final class AudioTapEngine {
    static let bandCount = 96
    private static let fftSize = 2048
    private static let ringSize = 4096

    private let stateQueue = DispatchQueue(label: "local.phosa.DockWater.audioTap")
    private var tapID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var aggregateID: AudioObjectID = AudioObjectID(kAudioObjectUnknown)
    private var ioProcID: AudioDeviceIOProcID?
    private var outputDeviceListenerInstalled = false

    private var sampleRate: Double = 48000.0
    private var streamIsInterleaved: Bool = true
    private var streamChannels: Int = 2
    private var streamIsFloat: Bool = true

    // Lock-protected ring buffer written on audio IO thread, read on analysis tick.
    private var lock = os_unfair_lock_s()
    private var ringL = [Float](repeating: 0, count: ringSize)
    private var ringR = [Float](repeating: 0, count: ringSize)
    private var writeIndex: Int = 0
    private var hasReceivedSamples = false

    // FFT scratch buffers (used only on analysis thread).
    private let log2n = vDSP_Length(11) // 2^11 = 2048
    private let fftSetup: FFTSetup?
    private var window = [Float](repeating: 0, count: fftSize)
    private var frameL = [Float](repeating: 0, count: fftSize)
    private var frameR = [Float](repeating: 0, count: fftSize)
    private var windowedBuf = [Float](repeating: 0, count: fftSize)
    private var realBuf = [Float](repeating: 0, count: fftSize / 2)
    private var imagBuf = [Float](repeating: 0, count: fftSize / 2)
    private var magnitudes = [Float](repeating: 0, count: fftSize / 2)
    private var bandRanges: [(start: Int, end: Int, weight: Float)] = []

    // Smoothed analysis state (independent L/R spectra, fast transients, slow level hold, agitation).
    private var smoothL: Float = 0
    private var smoothR: Float = 0
    private var holdL: Float = 0
    private var holdR: Float = 0
    private var agitationL: Float = 0
    private var agitationR: Float = 0
    private var prevBandsL = [Float](repeating: 0, count: bandCount)
    private var prevBandsR = [Float](repeating: 0, count: bandCount)
    private var smoothBandsL = [Float](repeating: 0, count: bandCount)
    private var smoothBandsR = [Float](repeating: 0, count: bandCount)
    private var bandPeaks = [Float](repeating: 0.25, count: bandCount)
    private var agcPeak: Float = 0.16
    private var silentFrames: Int = 100
    private var demoPhase: Double = 0
    private(set) var hasDetectedNonZeroAudio: Bool = false

    var onStatusChange: ((AudioTapStatus) -> Void)?
    private(set) var status: AudioTapStatus = .idle {
        didSet {
            if status != oldValue {
                let s = status
                DispatchQueue.main.async { [weak self] in
                    self?.onStatusChange?(s)
                }
            }
        }
    }

    init() {
        fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))
        vDSP_hann_window(&window, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
        rebuildBandRanges(sampleRate: sampleRate)
    }

    deinit {
        stop()
        if let setup = fftSetup {
            vDSP_destroy_fftsetup(setup)
        }
    }

    func start() {
        stateQueue.async { [weak self] in
            self?.installDefaultOutputListenerIfNeeded()
            self?.restartTapOnQueue()
        }
    }

    func stop() {
        stateQueue.sync {
            teardownOnQueue()
            status = .idle
        }
    }

    private func installDefaultOutputListenerIfNeeded() {
        guard !outputDeviceListenerInstalled else { return }
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let err = AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            stateQueue
        ) { [weak self] _, _ in
            self?.restartTapOnQueue()
        }
        if err == noErr {
            outputDeviceListenerInstalled = true
        }
    }

    private func teardownOnQueue() {
        if let proc = ioProcID, aggregateID != AudioObjectID(kAudioObjectUnknown) {
            AudioDeviceStop(aggregateID, proc)
            AudioDeviceDestroyIOProcID(aggregateID, proc)
            ioProcID = nil
        }
        if aggregateID != AudioObjectID(kAudioObjectUnknown) {
            AudioHardwareDestroyAggregateDevice(aggregateID)
            aggregateID = AudioObjectID(kAudioObjectUnknown)
        }
        if tapID != AudioObjectID(kAudioObjectUnknown) {
            if #available(macOS 14.2, *) {
                AudioHardwareDestroyProcessTap(tapID)
            }
            tapID = AudioObjectID(kAudioObjectUnknown)
        }
    }

    private func getDefaultOutputDeviceUID() -> String? {
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let err1 = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            &size,
            &deviceID
        )
        guard err1 == noErr, deviceID != AudioObjectID(kAudioObjectUnknown) else {
            return nil
        }

        var uid: Unmanaged<CFString>?
        var uidSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var uidAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceUID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let err2 = AudioObjectGetPropertyData(deviceID, &uidAddr, 0, nil, &uidSize, &uid)
        guard err2 == noErr, let cfUID = uid?.takeRetainedValue() else {
            return nil
        }
        return cfUID as String
    }

    private func queryTapFormat(_ tap: AudioObjectID) -> AudioStreamBasicDescription? {
        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let err = AudioObjectGetPropertyData(tap, &addr, 0, nil, &size, &asbd)
        return err == noErr ? asbd : nil
    }

    private func restartTapOnQueue() {
        teardownOnQueue()

        guard let outputUID = getDefaultOutputDeviceUID() else {
            status = .error("未找到输出设备")
            return
        }

        let tapDesc = CATapDescription()
        tapDesc.name = "DockWater System Tap"
        tapDesc.isPrivate = true
        tapDesc.isMono = false
        tapDesc.isMixdown = true
        tapDesc.isExclusive = true
        tapDesc.processes = []
        tapDesc.muteBehavior = .unmuted

        guard #available(macOS 14.2, *) else {
            status = .error("需要 macOS 14.2+")
            return
        }

        var newTapID = AudioObjectID(kAudioObjectUnknown)
        let tapErr = AudioHardwareCreateProcessTap(tapDesc, &newTapID)
        guard tapErr == noErr, newTapID != AudioObjectID(kAudioObjectUnknown) else {
            status = .error("Tap 失败 (\(tapErr))")
            return
        }
        tapID = newTapID

        if let asbd = queryTapFormat(newTapID) {
            sampleRate = asbd.mSampleRate > 8000 ? asbd.mSampleRate : 48000.0
            streamChannels = max(1, Int(asbd.mChannelsPerFrame))
            streamIsInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0
            streamIsFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
            rebuildBandRanges(sampleRate: sampleRate)
        }

        let aggUID = "local.phosa.DockWater.agg.\(UUID().uuidString)"
        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "DockWater Aggregate",
            kAudioAggregateDeviceUIDKey: aggUID,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: outputUID]
            ],
            kAudioAggregateDeviceTapListKey: [
                [
                    kAudioSubTapUIDKey: tapDesc.uuid.uuidString,
                    kAudioSubTapDriftCompensationKey: true
                ]
            ]
        ]

        var newAggID = AudioObjectID(kAudioObjectUnknown)
        let aggErr = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &newAggID)
        guard aggErr == noErr, newAggID != AudioObjectID(kAudioObjectUnknown) else {
            teardownOnQueue()
            status = .error("聚合设备失败 (\(aggErr))")
            return
        }
        aggregateID = newAggID

        var newProcID: AudioDeviceIOProcID?
        let procErr = AudioDeviceCreateIOProcIDWithBlock(&newProcID, newAggID, nil) { [weak self] _, inInputData, _, _, _ in
            self?.handleInput(inInputData)
        }
        guard procErr == noErr, let validProc = newProcID else {
            teardownOnQueue()
            status = .error("IO 回调失败 (\(procErr))")
            return
        }
        ioProcID = validProc

        let startErr = AudioDeviceStart(newAggID, validProc)
        guard startErr == noErr else {
            teardownOnQueue()
            status = .error("启动采集失败 (\(startErr))")
            return
        }

        status = .active
    }

    private func handleInput(_ inputData: UnsafePointer<AudioBufferList>) {
        let abl = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inputData))
        guard !abl.isEmpty else { return }

        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }

        let cap = Self.ringSize

        if abl.count >= 2 && abl[0].mData != nil && abl[1].mData != nil {
            // Non-interleaved stereo (L in buffer 0, R in buffer 1)
            let frames = Int(abl[0].mDataByteSize) / MemoryLayout<Float>.size
            let pL = abl[0].mData!.assumingMemoryBound(to: Float.self)
            let pR = abl[1].mData!.assumingMemoryBound(to: Float.self)
            for i in 0..<frames {
                ringL[writeIndex] = pL[i]
                ringR[writeIndex] = pR[i]
                writeIndex = (writeIndex + 1) % cap
            }
            if frames > 0 { hasReceivedSamples = true }
        } else if let raw = abl[0].mData {
            let channels = max(1, Int(abl[0].mNumberChannels))
            let totalSamples = Int(abl[0].mDataByteSize) / MemoryLayout<Float>.size
            let frames = totalSamples / channels
            let ptr = raw.assumingMemoryBound(to: Float.self)
            if channels >= 2 {
                for i in 0..<frames {
                    ringL[writeIndex] = ptr[i * channels]
                    ringR[writeIndex] = ptr[i * channels + 1]
                    writeIndex = (writeIndex + 1) % cap
                }
            } else {
                for i in 0..<frames {
                    let s = ptr[i]
                    ringL[writeIndex] = s
                    ringR[writeIndex] = s
                    writeIndex = (writeIndex + 1) % cap
                }
            }
            if frames > 0 { hasReceivedSamples = true }
        }
    }

    private func rebuildBandRanges(sampleRate: Double) {
        let half = Self.fftSize / 2
        let nyquist = Float(sampleRate * 0.5)
        let fMin: Float = 40.0
        let fMax: Float = min(12000.0, nyquist * 0.85)
        var ranges: [(Int, Int, Float)] = []
        ranges.reserveCapacity(Self.bandCount)

        for i in 0..<Self.bandCount {
            let t0 = Float(i) / Float(Self.bandCount)
            let t1 = Float(i + 1) / Float(Self.bandCount)
            let freq0 = fMin * pow(fMax / fMin, t0)
            let freq1 = fMin * pow(fMax / fMin, t1)
            let b0 = max(1, min(half - 2, Int(freq0 / nyquist * Float(half))))
            let b1 = max(b0 + 1, min(half - 1, Int(ceil(freq1 / nyquist * Float(half)))))
            // Proper perceptual pink-noise tilt (~+3.6 dB/octave) so mids & highs stay alive beside bass.
            let octaves = log2(max(1.0, freq0 / fMin))
            let tilt = 0.58 * pow(2.0, octaves * 0.58)
            ranges.append((b0, b1, tilt))
        }
        bandRanges = ranges
    }

    private func computeChannelSpectrum(
        samples: [Float],
        normDiv: Float,
        isSilent: Bool,
        prevBands: inout [Float],
        into targetBands: inout [Float]
    ) -> Float {
        guard let setup = fftSetup else { return 0 }
        for i in 0..<Self.fftSize {
            windowedBuf[i] = samples[i] * window[i]
        }

        realBuf.withUnsafeMutableBufferPointer { rPtr in
            imagBuf.withUnsafeMutableBufferPointer { iPtr in
                var split = DSPSplitComplex(realp: rPtr.baseAddress!, imagp: iPtr.baseAddress!)
                windowedBuf.withUnsafeBufferPointer { inPtr in
                    inPtr.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: Self.fftSize / 2) { cPtr in
                        vDSP_ctoz(cPtr, 2, &split, 1, vDSP_Length(Self.fftSize / 2))
                    }
                }
                vDSP_fft_zrip(setup, &split, 1, log2n, FFTDirection(FFT_FORWARD))
                vDSP_zvabs(&split, 1, &magnitudes, 1, vDSP_Length(Self.fftSize / 2))
            }
        }

        let scale: Float = 1.0 / (Float(Self.fftSize) * 0.22)
        var fluxSum: Float = 0
        var highSum: Float = 0
        let highStart = Self.bandCount / 2

        for i in 0..<Self.bandCount {
            let (b0, b1, tilt) = bandRanges[i]
            var peakMag: Float = 0
            var sumMag: Float = 0
            let count = max(1, b1 - b0)
            for b in b0..<b1 {
                let m = magnitudes[b]
                sumMag += m
                if m > peakMag { peakMag = m }
            }
            let raw = (sumMag / Float(count) * 0.45 + peakMag * 0.55) * scale * tilt

            let prevBandPeak = bandPeaks[i]
            if raw > prevBandPeak {
                bandPeaks[i] = prevBandPeak + (raw - prevBandPeak) * 0.14
            } else if !isSilent {
                bandPeaks[i] = max(0.08, prevBandPeak + (raw - prevBandPeak) * 0.004)
            }
            let denom = max(0.10, normDiv * 2.1 * 0.70 + bandPeaks[i] * 0.30)
            let compressed = min(1.0, log1p(raw * 2.1 / denom) / log1p(2.8))
            let bandTarget = isSilent ? 0 : compressed

            // Spectral flux detects rapid fast beats even when average level stays elevated.
            let diff = abs(bandTarget - prevBands[i])
            fluxSum += diff
            prevBands[i] = bandTarget
            if i >= highStart { highSum += bandTarget }

            // Snappy attack & faster release so rapid high-frequency audio stays lively instead of flattening.
            let k: Float = bandTarget > targetBands[i] ? 0.65 : 0.30
            targetBands[i] += (bandTarget - targetBands[i]) * k
        }

        let meanFlux = fluxSum / Float(Self.bandCount)
        let meanHigh = highSum / Float(max(1, Self.bandCount - highStart))
        return isSilent ? 0 : min(1.0, meanFlux * 3.2 + meanHigh * 0.85)
    }

    func snapshot(dt: Float, demoMode: Bool) -> AudioSnapshot {
        if demoMode {
            return makeDemoSnapshot(dt: dt)
        }

        var localHasSamples = false
        os_unfair_lock_lock(&lock)
        if hasReceivedSamples {
            localHasSamples = true
            let cap = Self.ringSize
            let start = (writeIndex - Self.fftSize + cap) % cap
            for i in 0..<Self.fftSize {
                let idx = (start + i) % cap
                frameL[i] = ringL[idx]
                frameR[i] = ringR[idx]
            }
        }
        os_unfair_lock_unlock(&lock)

        if !localHasSamples {
            return AudioSnapshot(
                energyL: 0,
                energyR: 0,
                holdL: 0,
                holdR: 0,
                agitationL: 0,
                agitationR: 0,
                peak: 0,
                rawRMS: 0,
                bandsL: smoothBandsL.map { _ in 0 },
                bandsR: smoothBandsR.map { _ in 0 },
                isSilent: true
            )
        }

        var rmsL: Float = 0
        var rmsR: Float = 0
        vDSP_rmsqv(frameL, 1, &rmsL, vDSP_Length(Self.fftSize))
        vDSP_rmsqv(frameR, 1, &rmsR, vDSP_Length(Self.fftSize))

        let rawPeak = max(rmsL, rmsR)
        if rawPeak > 0.0005 {
            hasDetectedNonZeroAudio = true
        }
        let silenceThreshold: Float = 0.0012
        let isFrameSilent = rawPeak < silenceThreshold
        if isFrameSilent {
            silentFrames = min(silentFrames + 1, 240)
        } else {
            silentFrames = 0
        }

        if rawPeak > agcPeak {
            agcPeak += (rawPeak - agcPeak) * 0.20
        } else {
            let floorTarget: Float = max(rawPeak, 0.045)
            agcPeak += (floorTarget - agcPeak) * 0.008
        }
        let normDiv = max(agcPeak, 0.045)

        let targetL = min(1.0, pow(min(1.0, rmsL / normDiv), 0.78))
        let targetR = min(1.0, pow(min(1.0, rmsR / normDiv), 0.78))

        // Fast L/R envelope so hard left/right panning snaps immediately.
        let fastAttack: Float = 0.68
        let fastRelease: Float = 0.34
        smoothL += (targetL - smoothL) * (targetL > smoothL ? fastAttack : fastRelease)
        smoothR += (targetR - smoothR) * (targetR > smoothR ? fastAttack : fastRelease)

        // Slow level-hold envelope keeps water height up during intense fast passages.
        let holdAttack: Float = 0.35
        let holdRelease: Float = 0.055
        holdL += (targetL - holdL) * (targetL > holdL ? holdAttack : holdRelease)
        holdR += (targetR - holdR) * (targetR > holdR ? holdAttack : holdRelease)

        // Compute independent L and R spectra + spectral flux / high-freq agitation.
        var rawAgL: Float = 0
        var rawAgR: Float = 0
        if isFrameSilent && smoothL < 0.004 && smoothR < 0.004 {
            for i in 0..<Self.bandCount {
                smoothBandsL[i] *= 0.80
                smoothBandsR[i] *= 0.80
                prevBandsL[i] *= 0.80
                prevBandsR[i] *= 0.80
            }
        } else {
            rawAgL = computeChannelSpectrum(samples: frameL, normDiv: normDiv, isSilent: isFrameSilent, prevBands: &prevBandsL, into: &smoothBandsL)
            rawAgR = computeChannelSpectrum(samples: frameR, normDiv: normDiv, isSilent: isFrameSilent, prevBands: &prevBandsR, into: &smoothBandsR)
        }

        // Combine sustained loudness with spectral flux so fast high-freq sections boil vigorously.
        let agTargetL = isFrameSilent ? 0 : min(1.0, rawAgL * 0.72 + targetL * 0.55)
        let agTargetR = isFrameSilent ? 0 : min(1.0, rawAgR * 0.72 + targetR * 0.55)
        agitationL += (agTargetL - agitationL) * (agTargetL > agitationL ? 0.52 : 0.14)
        agitationR += (agTargetR - agitationR) * (agTargetR > agitationR ? 0.52 : 0.14)

        return AudioSnapshot(
            energyL: smoothL,
            energyR: smoothR,
            holdL: holdL,
            holdR: holdR,
            agitationL: agitationL,
            agitationR: agitationR,
            peak: max(smoothL, smoothR),
            rawRMS: rawPeak,
            bandsL: smoothBandsL,
            bandsR: smoothBandsR,
            isSilent: silentFrames > 75
        )
    }

    private func makeDemoSnapshot(dt: Float) -> AudioSnapshot {
        demoPhase += Double(dt)
        let t = demoPhase
        let bpm = 86.0
        let beat = (t * bpm) / 60.0
        let beatFrac = beat - floor(beat)
        let bar = Int(floor(beat)) % 4

        let kick = Float(exp(-beatFrac * 4.8) * ((bar == 0 || bar == 2) ? 1.0 : 0.35))
        let subKick = Float(bar == 3 ? exp(-((beat + 0.5).truncatingRemainder(dividingBy: 1.0)) * 6.0) * 0.65 : 0.0)
        let panL = Float(0.5 + 0.5 * sin(t * 0.90))
        let panR = 1.0 - panL
        let swell = Float(0.5 + 0.5 * sin(t * 0.68 + sin(t * 0.27)))
        let airL = Float(exp(-((beat * 2.0).truncatingRemainder(dividingBy: 1.0)) * 8.5) * 0.72 + 0.16 * (0.5 + 0.5 * sin(t * 5.3)))
        let airR = Float(exp(-((beat * 2.0 + 0.5).truncatingRemainder(dividingBy: 1.0)) * 8.5) * 0.72 + 0.16 * (0.5 + 0.5 * cos(t * 5.9)))

        let targetL = min(1.0, 0.16 + panL * 0.78 * (0.45 + kick * 0.65))
        let targetR = min(1.0, 0.16 + panR * 0.78 * (0.45 + airR * 0.55 + subKick * 0.65))
        smoothL += (targetL - smoothL) * 0.34
        smoothR += (targetR - smoothR) * 0.34
        holdL += (targetL - holdL) * (targetL > holdL ? 0.32 : 0.08)
        holdR += (targetR - holdR) * (targetR > holdR ? 0.32 : 0.08)
        agitationL = min(1.0, 0.35 + panL * 0.55 + airL * 0.25)
        agitationR = min(1.0, 0.35 + panR * 0.55 + airR * 0.25)

        for i in 0..<Self.bandCount {
            // d=0 is low frequency (center), d=1 is high frequency (outer edges).
            let d = Float(i) / Float(Self.bandCount - 1)
            let lowG = exp(-pow(d / 0.24, 2))
            let midG = exp(-pow((d - 0.48) / 0.26, 2))
            let highG = exp(-pow((d - 0.84) / 0.22, 2))

            let chopL = pow(0.5 + 0.5 * sin(t * 5.0 - Double(d) * 24.0), 2.8)
            let chopR = pow(0.5 + 0.5 * sin(t * 5.4 - Double(d) * 24.0 + 1.4), 2.8)

            let vL = lowG * (kick + subKick) * 0.90 +
                midG * swell * Float(0.35 + 0.65 * panL) * Float(0.4 + 0.6 * chopL) * 0.85 +
                highG * airL * Float(0.35 + 0.65 * chopL) * 0.82
            let vR = lowG * (kick + subKick) * 0.90 +
                midG * swell * Float(0.35 + 0.65 * panR) * Float(0.4 + 0.6 * chopR) * 0.85 +
                highG * airR * Float(0.35 + 0.65 * chopR) * 0.82

            smoothBandsL[i] += (min(1.0, max(0.0, vL)) - smoothBandsL[i]) * 0.28
            smoothBandsR[i] += (min(1.0, max(0.0, vR)) - smoothBandsR[i]) * 0.28
        }

        silentFrames = 0
        return AudioSnapshot(
            energyL: smoothL,
            energyR: smoothR,
            holdL: holdL,
            holdR: holdR,
            agitationL: agitationL,
            agitationR: agitationR,
            peak: max(smoothL, smoothR),
            rawRMS: 0.25,
            bandsL: smoothBandsL,
            bandsR: smoothBandsR,
            isSilent: false
        )
    }
}
