import Foundation
import CoreAudio
import AudioToolbox
import Accelerate
import os

struct AudioSnapshot {
    private static let zeros = [Float](repeating: 0, count: AudioTapEngine.bandCount)
    static let silence = AudioSnapshot(energyL: 0, energyR: 0, holdL: 0, holdR: 0,
                                       agitationL: 0, agitationR: 0, peak: 0, rawRMS: 0,
                                       bandsL: zeros, bandsR: zeros, isSilent: true)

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
    let pianoKeys: [Float]

    init(
        energyL: Float,
        energyR: Float,
        holdL: Float,
        holdR: Float,
        agitationL: Float,
        agitationR: Float,
        peak: Float,
        rawRMS: Float,
        bandsL: [Float],
        bandsR: [Float],
        isSilent: Bool,
        pianoKeys: [Float] = []
    ) {
        self.energyL = energyL
        self.energyR = energyR
        self.holdL = holdL
        self.holdR = holdR
        self.agitationL = agitationL
        self.agitationR = agitationR
        self.peak = peak
        self.rawRMS = rawRMS
        self.bandsL = bandsL
        self.bandsR = bandsR
        self.isSilent = isSilent
        self.pianoKeys = pianoKeys
    }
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
    static let pianoKeyCount = 88
    private static let fftSize = 2048
    private static let pianoRingSize = 16384
    private static let ringSize = 16384

    /// Enabled only while `.piano` style is active so fluid modes pay zero extra CPU.
    var enablePianoAnalysis: Bool = false
    var pianoMode: PianoMode = .transcription
    var pianoVocalCut: Bool = true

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
    private var lastInputTime: UInt64 = 0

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

    // Pre-allocated 94-bin Goertzel constant-Q resonator bank: 3 guard bins below A0 + 88 piano keys (A0..C8) + 3 guard bins above C8.
    // Guard bins eliminate edge asymmetry so A0 and C8 have real neighbors for spectral contrast & broadband rejection.
    private static let pianoGuardBins = 3
    private static let pianoTotalBins = 88 + pianoGuardBins * 2
    private static let pianoHarmonics: [(semitones: Int, weight: Float)] = [
        (12, 0.56), // 2nd harmonic (octave) — strong on piano bass strings
        (19, 0.36), // 3rd harmonic (octave + fifth)
        (24, 0.26), // 4th harmonic (2 octaves)
        (28, 0.19), // 5th harmonic (2 oct + major 3rd)
        (31, 0.15), // 6th harmonic (2 oct + fifth)
        (34, 0.09), // 7th harmonic (-31 cents off ET)
        (36, 0.12), // 8th harmonic (3 octaves)
        (38, 0.07), // 9th harmonic (3 oct + M2)
        (40, 0.06), // 10th harmonic (3 oct + M3)
        (42, 0.04), // 11th harmonic
        (43, 0.05)  // 12th harmonic (3 oct + 5th)
    ]
    private let pianoFreqs: [Float] = (0..<(88 + 6)).map { b in
        Float(440.0 * pow(2.0, (Double(b - 3) - 48.0) / 12.0))
    }
    private let pianoTiltTable: [Float] = (0..<(88 + 6)).map { b in
        Float(pow(2.0, Double(b - 3) / 12.0 * 0.16)) // Gentle +0.96 dB/oct physical compensation (applied AFTER harmonic subtraction)
    }
    private var pianoMono = [Float](repeating: 0, count: 16384)
    private var pianoSide = [Float](repeating: 0, count: 16384)
    private var pianoDecim = [Float](repeating: 0, count: 2048)
    private var pianoRaw = [Float](repeating: 0, count: 94)
    private var pianoResidual = [Float](repeating: 0, count: 94)
    private var pianoClean = [Float](repeating: 0, count: 94)
    private var pianoUsed = [Bool](repeating: false, count: 94)
    private var pianoSmoothedEnergy = [Float](repeating: 0, count: 88)
    private var pianoActiveTarget = [Float](repeating: 0, count: 88)
    private var pianoKeyHeld = [Bool](repeating: false, count: 88)
    private var pianoHoldTimer = [Float](repeating: 0, count: 88)
    private var pianoCooldownTimer = [Float](repeating: 0, count: 88)
    private var pianoExplainedTime = [Float](repeating: 0, count: 88)
    private var smoothPianoKeys = [Float](repeating: 0, count: 88)
    private var pianoBassPeakHold: Float = 0.14
    private var pianoTreblePeakHold: Float = 0.10
    private var hannCache: [Int: [Float]] = [:]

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
    var onOutputChange: ((String?, String?) -> Void)?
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

    private func defaultOutput() -> (uid: String, name: String)? {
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

        func string(_ selector: AudioObjectPropertySelector) -> String? {
            var result: Unmanaged<CFString>?
            var bytes = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            var address = addr
            address.mSelector = selector
            guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &bytes, &result) == noErr,
                  let value = result?.takeRetainedValue() else { return nil }
            return value as String
        }
        guard let uid = string(kAudioDevicePropertyDeviceUID) else { return nil }
        return (uid, string(kAudioObjectPropertyName) ?? "当前输出设备")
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

        let output = defaultOutput()
        DispatchQueue.main.async { [weak self] in
            self?.onOutputChange?(output?.uid, output?.name)
        }
        guard let outputUID = output?.uid else {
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
            if frames > 0 { lastInputTime = DispatchTime.now().uptimeNanoseconds }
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
            if frames > 0 { lastInputTime = DispatchTime.now().uptimeNanoseconds }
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

        let wantPiano = enablePianoAnalysis
        os_unfair_lock_lock(&lock)
        // Some output devices stop delivering callbacks on pause. Never keep
        // analysing the last non-silent buffer when that happens.
        let fresh = lastInputTime != 0 && DispatchTime.now().uptimeNanoseconds - lastInputTime < 180_000_000
        if fresh {
            let cap = Self.ringSize
            let start = (writeIndex - Self.fftSize + cap) % cap
            for i in 0..<Self.fftSize {
                let idx = (start + i) % cap
                frameL[i] = ringL[idx]
                frameR[i] = ringR[idx]
            }
            if wantPiano {
                let pStart = (writeIndex - Self.pianoRingSize + cap) % cap
                for i in 0..<Self.pianoRingSize {
                    let idx = (pStart + i) % cap
                    let l = ringL[idx]
                    let r = ringR[idx]
                    pianoMono[i] = 0.5 * (l + r)
                    pianoSide[i] = 0.5 * (l - r)
                }
            }
        }
        os_unfair_lock_unlock(&lock)

        guard fresh else { return .silence }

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
            if silentFrames > 75 && !wantPiano { return .silence }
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

        if wantPiano {
            if pianoMode == .rhythm {
                computePianoRhythm(isSilent: isFrameSilent, dt: dt)
            } else {
                computePianoKeys(normDiv: normDiv, isSilent: isFrameSilent, dt: dt)
            }
        }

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
            isSilent: silentFrames > 75,
            pianoKeys: wantPiano ? smoothPianoKeys : []
        )
    }

    private func hannWindow(length n: Int) -> [Float] {
        if let cached = hannCache[n] { return cached }
        var w = [Float](repeating: 0, count: n)
        if n > 1 {
            let inv = 1.0 / Float(n - 1)
            // Right-skewed smooth cosine window (peak at 82% of buffer): cuts piano onset delay in half
            // (~22ms vs ~44ms at C4) while keeping adjacent-semitone leakage below -11 dB.
            let peak: Float = 0.82
            for i in 0..<n {
                let t = Float(i) * inv
                let u = t < peak ? (t / peak) : ((1.0 - t) / (1.0 - peak))
                w[i] = 0.5 * (1.0 - cos(Float.pi * max(0, min(1, u))))
            }
        }
        hannCache[n] = w
        return w
    }

    /// Beat-locked continuous 88-key spectrum visualizer designed for vocal + drum + backing mixed songs.
    /// Uses stereo width (Mid/Side) to accentuate accompaniment when `pianoVocalCut` is enabled, with crisp <18ms attack.
    private func computePianoRhythm(isSilent: Bool, dt: Float) {
        let clampedDT = min(0.08, max(1.0 / 240.0, dt))
        if isSilent {
            let decay = exp(-clampedDT / 0.14)
            for k in 0..<Self.pianoKeyCount {
                smoothPianoKeys[k] *= decay
                if smoothPianoKeys[k] < 0.004 { smoothPianoKeys[k] = 0 }
            }
            return
        }

        // Gentle stereo-side boost in mid/high band when track has real stereo width (attenuates dead-center vocals).
        var sideWeight: Float = 0.0
        if pianoVocalCut {
            let tailStart = Self.pianoRingSize - 4096
            var midRMS: Float = 0
            var sideRMS: Float = 0
            pianoMono.withUnsafeBufferPointer { mp in
                vDSP_rmsqv(mp.baseAddress! + tailStart, 1, &midRMS, 4096)
            }
            pianoSide.withUnsafeBufferPointer { sp in
                vDSP_rmsqv(sp.baseAddress! + tailStart, 1, &sideRMS, 4096)
            }
            let width = sideRMS / max(1e-5, midRMS)
            if width > 0.14 {
                sideWeight = min(0.55, (width - 0.14) / 0.40 * 0.55)
            }
        }

        let bCount = Self.bandCount
        let attack = 1.0 - exp(-clampedDT / 0.014)
        let release = 1.0 - exp(-clampedDT / 0.095)

        // First compute raw stereo/side-weighted profile and global mean so loud flat mixes never light all 88 keys.
        var rawProfile = [Float](repeating: 0, count: Self.pianoKeyCount)
        var meanSum: Float = 0
        for k in 0..<Self.pianoKeyCount {
            let u = Float(k) / Float(Self.pianoKeyCount - 1)
            let fIdx = u * Float(bCount - 1)
            let i0 = max(0, min(bCount - 1, Int(floor(fIdx))))
            let i1 = min(bCount - 1, i0 + 1)
            let frac = fIdx - Float(i0)
            let lVal = smoothBandsL[i0] * (1.0 - frac) + smoothBandsL[i1] * frac
            let rVal = smoothBandsR[i0] * (1.0 - frac) + smoothBandsR[i1] * frac
            let merged = 0.5 * (lVal + rVal)
            let stereoDiff = abs(lVal - rVal)
            let raw: Float
            if k >= 24 && sideWeight > 0.02 {
                raw = min(1.0, merged * (1.0 - sideWeight * 0.65) + stereoDiff * (1.6 * sideWeight))
            } else {
                raw = merged
            }
            rawProfile[k] = raw
            meanSum += raw
        }
        let meanVal = meanSum / Float(Self.pianoKeyCount)
        let normDenom = max(0.24, 1.0 - meanVal * 0.72)

        // Subtract baseline loudness + apply sharp local peak contrast so glowing rhythmic crests pop cleanly on white ivory.
        for k in 0..<Self.pianoKeyCount {
            let raw = rawProfile[k]
            let prev = k > 0 ? rawProfile[k - 1] : raw
            let next = k < Self.pianoKeyCount - 1 ? rawProfile[k + 1] : raw
            let localAvg = 0.5 * (prev + next)
            let lifted = max(0, (raw - meanVal * 0.72) / normDenom)
            let ridge = max(0, raw - localAvg * 0.85) * 3.0
            let combined = max(0, min(1.0, lifted * 0.75 + ridge * 0.25))
            let gated = max(0, (combined - 0.16) / 0.84)
            let shaped = pow(gated, 1.75)
            let a = shaped > smoothPianoKeys[k] ? attack : release
            smoothPianoKeys[k] += (shaped - smoothPianoKeys[k]) * a
            if smoothPianoKeys[k] < 0.008 && shaped == 0 {
                smoothPianoKeys[k] = 0
            }
        }
    }

    /// Dual-rate right-skewed Goertzel resonator bank tuned precisely to the 88 piano pitches
    /// (A0=27.5 Hz ... C8=4186.01 Hz), with low-latency onset tracking (~33ms total at C4),
    /// harmonic suppression, Schmitt-trigger hysteresis, and minimum hold/cooldown timers.
    private func computePianoKeys(normDiv: Float, isSilent: Bool, dt: Float) {
        let clampedDT = min(0.08, max(1.0 / 240.0, dt))
        for k in 0..<Self.pianoKeyCount {
            if pianoHoldTimer[k] > 0 { pianoHoldTimer[k] = max(0, pianoHoldTimer[k] - clampedDT) }
            if pianoCooldownTimer[k] > 0 { pianoCooldownTimer[k] = max(0, pianoCooldownTimer[k] - clampedDT) }
        }

        if isSilent {
            let decay = exp(-clampedDT / 0.10)
            let energyDecay = exp(-clampedDT / 0.08)
            for k in 0..<Self.pianoKeyCount {
                pianoSmoothedEnergy[k] *= energyDecay
                pianoKeyHeld[k] = false
                pianoActiveTarget[k] = 0
                pianoHoldTimer[k] = 0
                pianoCooldownTimer[k] = 0
                pianoExplainedTime[k] = 0
                smoothPianoKeys[k] *= decay
                if smoothPianoKeys[k] < 0.004 { smoothPianoKeys[k] = 0 }
            }
            return
        }

        // Low-pass decimate 16384 @ 48 kHz -> 2048 @ 6 kHz by 8-sample boxcar average for bass notes (A0..G#3).
        let decFactor = 8
        let decimCount = Self.pianoRingSize / decFactor
        let decimSR = Float(sampleRate / Double(decFactor))
        let fullSR = Float(sampleRate)
        for j in 0..<decimCount {
            let base = j * decFactor
            var s: Float = 0
            for t in 0..<decFactor { s += pianoMono[base + t] }
            pianoDecim[j] = s * 0.125
        }

        let bassSplit = 36 // Left hand / bass: A0..G#3 (27.5–208 Hz); right hand / melody & treble: A3..C8 (220–4186 Hz)
        // Adaptive Mid/Side stereo vocal attenuation: only active above 220 Hz when track is truly stereo.
        // Mono or narrow solo piano recordings automatically stay 100% on `pianoMono`.
        var sideMix: Float = 0.0
        var sideGain: Float = 1.0
        if pianoVocalCut {
            let tailStart = Self.pianoRingSize - 4096
            var midRMS: Float = 0
            var sideRMS: Float = 0
            pianoMono.withUnsafeBufferPointer { mp in
                vDSP_rmsqv(mp.baseAddress! + tailStart, 1, &midRMS, 4096)
            }
            pianoSide.withUnsafeBufferPointer { sp in
                vDSP_rmsqv(sp.baseAddress! + tailStart, 1, &sideRMS, 4096)
            }
            let width = sideRMS / max(1e-5, midRMS)
            if width > 0.14 {
                sideMix = min(0.85, (width - 0.14) / 0.36 * 0.85)
                sideGain = min(3.2, midRMS / max(1e-4, sideRMS))
            }
        }

        let guardBins = Self.pianoGuardBins
        let minTrebleWin = max(480, Int(round(0.012 * Double(fullSR)))) // >=12ms physically separates 3–5ms hammer clicks from tones
        for b in 0..<Self.pianoTotalBins {
            let freq = pianoFreqs[b]
            let keyIdx = b - guardBins
            let useDecim = (keyIdx < bassSplit)
            let sr = useDecim ? decimSR : fullSR
            let avail = useDecim ? decimCount : Self.pianoRingSize
            // 22 cycles with right-skewed peak=0.82 cuts onset lag ~2x while preserving semitone isolation & >=12ms treble floor.
            let minWin = useDecim ? 384 : minTrebleWin
            let winLen = min(avail, max(minWin, Int(round(22.0 * sr / freq))))
            let start = avail - winLen
            let w = hannWindow(length: winLen)

            let omega = 2.0 * Float.pi * freq / sr
            let coeff = 2.0 * cos(omega)
            var q0: Float = 0
            var q1: Float = 0
            var q2: Float = 0
            if useDecim {
                for i in 0..<winLen {
                    q0 = coeff * q1 - q2 + pianoDecim[start + i] * w[i]
                    q2 = q1
                    q1 = q0
                }
                let power = max(0, q1 * q1 + q2 * q2 - q1 * q2 * coeff)
                pianoRaw[b] = sqrt(power) / max(1.0, Float(winLen) * 0.25)
            } else {
                for i in 0..<winLen {
                    q0 = coeff * q1 - q2 + pianoMono[start + i] * w[i]
                    q2 = q1
                    q1 = q0
                }
                let midMag = sqrt(max(0, q1 * q1 + q2 * q2 - q1 * q2 * coeff)) / max(1.0, Float(winLen) * 0.25)
                if sideMix > 0.04 {
                    var sq0: Float = 0
                    var sq1: Float = 0
                    var sq2: Float = 0
                    for i in 0..<winLen {
                        sq0 = coeff * sq1 - sq2 + pianoSide[start + i] * w[i]
                        sq2 = sq1
                        sq1 = sq0
                    }
                    let sideMag = (sqrt(max(0, sq1 * sq1 + sq2 * sq2 - sq1 * sq2 * coeff)) / max(1.0, Float(winLen) * 0.25)) * sideGain
                    // Magnitude-space blend avoids phase cancellation bias toward L or R ear.
                    pianoRaw[b] = midMag * (1.0 - sideMix) + sideMag * sideMix
                } else {
                    pianoRaw[b] = midMag
                }
            }
        }

        // Iterative Klapuri-style harmonic comb subtraction in true UN-TILTED physical amplitude space:
        // picks strongest fundamentals first, strips h=2..12 partials WITH matched Goertzel window side-lobes
        // (+/-1 semitone) and stiff-string inharmonicity stretch (+1 semitone for h>=5) so no carved twin-peaks remain.
        var globalRawMax: Float = 0
        for b in 0..<Self.pianoTotalBins {
            pianoResidual[b] = pianoRaw[b]
            pianoClean[b] = 0
            pianoUsed[b] = false
            if b >= guardBins && b < guardBins + Self.pianoKeyCount && pianoRaw[b] > globalRawMax {
                globalRawMax = pianoRaw[b]
            }
        }
        let iterFloor = globalRawMax * 0.12
        for _ in 0..<14 {
            var bestB = -1
            var bestSal: Float = 0
            for b in guardBins..<(guardBins + Self.pianoKeyCount) where !pianoUsed[b] {
                let v = pianoResidual[b]
                if v < iterFloor { continue }
                if v >= pianoResidual[b - 1] && v >= pianoResidual[b + 1] {
                    // Slight salience boost for true fundamentals carrying matching 2nd/3rd/4th harmonics.
                    let sal = v
                        + (b + 12 < Self.pianoTotalBins ? 0.12 * pianoResidual[b + 12] : 0)
                        + (b + 19 < Self.pianoTotalBins ? 0.06 * pianoResidual[b + 19] : 0)
                        + (b + 24 < Self.pianoTotalBins ? 0.04 * pianoResidual[b + 24] : 0)
                    if sal > bestSal {
                        bestSal = sal
                        bestB = b
                    }
                }
            }
            guard bestB >= 0 else { break }
            let fundAmp = pianoResidual[bestB]
            pianoUsed[bestB] = true
            pianoClean[bestB] = fundAmp

            // Subtract fundamental's own +/-1 window side-lobe footprint so adjacent weak bleed vanishes cleanly
            // while a genuine loud semitone cluster stays strong.
            let fundSide = fundAmp * 0.30
            if bestB - 1 >= 0 { pianoResidual[bestB - 1] = max(0, pianoResidual[bestB - 1] - fundSide) }
            if bestB + 1 < Self.pianoTotalBins { pianoResidual[bestB + 1] = max(0, pianoResidual[bestB + 1] - fundSide) }

            for h in Self.pianoHarmonics {
                let hb = bestB + h.semitones
                guard hb < Self.pianoTotalBins else { break }
                let sub = fundAmp * h.weight
                let sideLobe = sub * 0.32
                let stretchBonus: Float = h.semitones >= 28 ? 0.25 : 0.0
                pianoResidual[hb] = max(0, pianoResidual[hb] - sub)
                if hb - 1 >= 0 { pianoResidual[hb - 1] = max(0, pianoResidual[hb - 1] - sideLobe) }
                if hb + 1 < Self.pianoTotalBins { pianoResidual[hb + 1] = max(0, pianoResidual[hb + 1] - sub * (0.32 + stretchBonus)) }
            }
        }

        // Independent two-hand rolling peaks measured AFTER iterative harmonic extraction (dt-normalized).
        var bassFrameMax: Float = 0
        var trebleFrameMax: Float = 0
        for k in 0..<Self.pianoKeyCount {
            let b = k + guardBins
            let val = pianoClean[b] * pianoTiltTable[b]
            if k < bassSplit {
                if val > bassFrameMax { bassFrameMax = val }
            } else {
                if val > trebleFrameMax { trebleFrameMax = val }
            }
        }
        let kRise = 1.0 - exp(-clampedDT / 0.055)
        let kFall = 1.0 - exp(-clampedDT / 0.45)
        if bassFrameMax > pianoBassPeakHold {
            pianoBassPeakHold += (bassFrameMax - pianoBassPeakHold) * kRise
        } else {
            pianoBassPeakHold += (max(bassFrameMax, normDiv * 0.24, 0.025) - pianoBassPeakHold) * kFall
        }
        // Keep treble floor linked to bass (0.30x) so faint uncancelled 13th+ overtones never stretch to full brightness,
        // while real EDM/pop synth leads (>=30% of bass kick) still shine vividly on the right hand.
        let trebleFloor = max(normDiv * 0.18, pianoBassPeakHold * 0.30, 0.022)
        if trebleFrameMax > pianoTreblePeakHold {
            pianoTreblePeakHold += (trebleFrameMax - pianoTreblePeakHold) * kRise
        } else {
            pianoTreblePeakHold += (max(trebleFrameMax, trebleFloor) - pianoTreblePeakHold) * kFall
        }
        let bassScale = 1.0 / max(0.025, pianoBassPeakHold)
        let trebleScale = 1.0 / max(trebleFloor, pianoTreblePeakHold)

        // Asymmetric dt-normalized envelope: extracted fundamental amplitude weighted by broadband tonality/SNR
        // measured on the ORIGINAL un-sparse `pianoRaw` (using real guard bins at edges).
        let attackAlpha = 1.0 - exp(-clampedDT / 0.010)
        let releaseAlpha = 1.0 - exp(-clampedDT / 0.130)
        var bassTop: Float = 0
        var trebleTop: Float = 0
        for k in 0..<Self.pianoKeyCount {
            let b = k + guardBins
            let c = pianoClean[b]
            let rawScore: Float
            if c > 0 {
                pianoExplainedTime[k] = 0
                let v = c * pianoTiltTable[b]
                let wideFloor = 0.25 * (pianoRaw[b - 3] + pianoRaw[b - 2] + pianoRaw[b + 2] + pianoRaw[b + 3])
                let snr = pianoRaw[b] / max(1e-5, wideFloor)
                let tonality = min(1.0, max(0.0, (snr - 1.25) / 1.75))
                let regScale = k < bassSplit ? bassScale : trebleScale
                let combined = v * tonality * regScale
                rawScore = max(0, min(1.0, (combined - 0.14) / 0.86))
            } else {
                pianoExplainedTime[k] += clampedDT
                rawScore = 0
            }
            let a = rawScore > pianoSmoothedEnergy[k] ? attackAlpha : releaseAlpha
            pianoSmoothedEnergy[k] += (rawScore - pianoSmoothedEnergy[k]) * a
            if k < bassSplit {
                if pianoSmoothedEnergy[k] > bassTop { bassTop = pianoSmoothedEnergy[k] }
            } else {
                if pianoSmoothedEnergy[k] > trebleTop { trebleTop = pianoSmoothedEnergy[k] }
            }
        }

        // Evaluate key press/release EVERY frame (0ms queue delay); up to 10 keys total, with max 4 left-hand bass keys
        // so kick drums / sub-bass never swallow melody & treble synth keys.
        let maxVoices = 10
        let maxBassVoices = 4
        let bassOnThresh = max(0.32, bassTop * 0.52)
        let bassOffThresh = max(0.16, bassTop * 0.30)
        let trebleOnThresh = max(0.28, trebleTop * 0.44)
        let trebleOffThresh = max(0.14, trebleTop * 0.25)
        func neighborBleedRatio(_ dist: Int) -> Float {
            dist == 1 ? 0.74 : 0.60
        }

        // 1. Hold or release existing sounding keys using per-register Schmitt thresholds.
        //    If iterative harmonic extraction completely strips a note for >=40ms (e.g. a slower bass fundamental
        //    just finished rising and explained away an early overtone flash), break holdTimer immediately.
        var heldIndices: [Int] = []
        heldIndices.reserveCapacity(maxVoices + 2)
        for k in 0..<Self.pianoKeyCount where pianoKeyHeld[k] {
            let offT = k < bassSplit ? bassOffThresh : trebleOffThresh
            let explainedAway = pianoExplainedTime[k] >= 0.040
            if !explainedAway && (pianoHoldTimer[k] > 0 || pianoSmoothedEnergy[k] >= offT) {
                heldIndices.append(k)
            } else {
                pianoKeyHeld[k] = false
                pianoCooldownTimer[k] = 0.12
            }
        }

        // 2. Collect prominent new note candidates sorted strongest-first.
        var newCandidates: [(index: Int, energy: Float)] = []
        newCandidates.reserveCapacity(24)
        for k in 0..<Self.pianoKeyCount where !pianoKeyHeld[k] {
            let e = pianoSmoothedEnergy[k]
            let onT = k < bassSplit ? bassOnThresh : trebleOnThresh
            guard e >= onT else { continue }
            if pianoCooldownTimer[k] > 0 && e < 0.78 { continue }
            newCandidates.append((index: k, energy: e))
        }
        newCandidates.sort { $0.energy > $1.energy }

        // 3. Apply symmetric amplitude-ratio neighbor filter + left-hand bass cap (<= 4) + total voice cap (<= 10).
        for cand in newCandidates {
            let neighbors = heldIndices.filter { abs($0 - cand.index) <= 2 }
            var blockedAsBleed = false
            var weakNeighborsToDrop: [Int] = []
            for h in neighbors {
                let d = abs(h - cand.index)
                let ratio = neighborBleedRatio(d)
                let hE = pianoSmoothedEnergy[h]
                if cand.energy < hE * ratio {
                    blockedAsBleed = true
                    break
                } else if hE < cand.energy * ratio {
                    let lockFactor: Float = pianoHoldTimer[h] > 0 ? 1.15 : 1.0
                    if cand.energy > hE / ratio * lockFactor {
                        weakNeighborsToDrop.append(h)
                    } else {
                        blockedAsBleed = true
                        break
                    }
                }
            }
            if blockedAsBleed { continue }

            if !weakNeighborsToDrop.isEmpty {
                for w in weakNeighborsToDrop {
                    pianoKeyHeld[w] = false
                    pianoCooldownTimer[w] = 0.12
                }
                heldIndices.removeAll { weakNeighborsToDrop.contains($0) }
            }

            let isBassCand = cand.index < bassSplit
            let bassHeldCount = heldIndices.reduce(0) { $0 + ($1 < bassSplit ? 1 : 0) }
            if isBassCand && bassHeldCount >= maxBassVoices {
                // Bass hand is full: only steal another unlocked bass key (never crowd out right-hand melody).
                if let victimPos = heldIndices.enumerated()
                    .filter({ $0.element < bassSplit && pianoHoldTimer[$0.element] <= 0 })
                    .min(by: { pianoSmoothedEnergy[$0.element] < pianoSmoothedEnergy[$1.element] })?.offset {
                    let victimKey = heldIndices[victimPos]
                    if cand.energy > pianoSmoothedEnergy[victimKey] * 1.18 {
                        pianoKeyHeld[victimKey] = false
                        pianoCooldownTimer[victimKey] = 0.12
                        pianoKeyHeld[cand.index] = true
                        pianoHoldTimer[cand.index] = 0.15
                        heldIndices[victimPos] = cand.index
                    }
                }
            } else if heldIndices.count < maxVoices {
                pianoKeyHeld[cand.index] = true
                pianoHoldTimer[cand.index] = 0.15
                heldIndices.append(cand.index)
            } else if let victimPos = heldIndices.enumerated()
                .filter({ pianoHoldTimer[$0.element] <= 0 })
                .min(by: { pianoSmoothedEnergy[$0.element] < pianoSmoothedEnergy[$1.element] })?.offset {
                let victimKey = heldIndices[victimPos]
                if cand.energy > pianoSmoothedEnergy[victimKey] * 1.18 {
                    pianoKeyHeld[victimKey] = false
                    pianoCooldownTimer[victimKey] = 0.12
                    pianoKeyHeld[cand.index] = true
                    pianoHoldTimer[cand.index] = 0.15
                    heldIndices[victimPos] = cand.index
                }
            }
        }

        // 4. Refresh target brightness only for held main keys.
        for k in 0..<Self.pianoKeyCount {
            if pianoKeyHeld[k] {
                let level = max(0.32, min(1.0, pianoSmoothedEnergy[k]))
                pianoActiveTarget[k] = pow(level, 0.90)
            } else {
                pianoActiveTarget[k] = 0
            }
        }

        // Instant visual strike (6ms attack) + crisp natural damper release (105ms).
        let visAttack = 1.0 - exp(-clampedDT / 0.006)
        let visRelease = 1.0 - exp(-clampedDT / 0.105)
        var nonzeroCount = 0
        for k in 0..<Self.pianoKeyCount {
            let target = pianoActiveTarget[k]
            let a = target > smoothPianoKeys[k] ? visAttack : visRelease
            smoothPianoKeys[k] += (target - smoothPianoKeys[k]) * a
            if smoothPianoKeys[k] < 0.004 && target == 0 {
                smoothPianoKeys[k] = 0
            } else if smoothPianoKeys[k] > 0 {
                nonzeroCount += 1
            }
        }

        // Hard 10-voice output invariant: active notes take priority; fading neighbors within <= 2 semitones clear cleanly.
        if nonzeroCount > 0 {
            var pressed: [(index: Int, value: Float)] = []
            pressed.reserveCapacity(maxVoices)
            var fading: [(index: Int, value: Float)] = []
            fading.reserveCapacity(nonzeroCount)
            for k in 0..<Self.pianoKeyCount where smoothPianoKeys[k] > 0 {
                if pianoActiveTarget[k] > 0.02 {
                    pressed.append((index: k, value: pianoActiveTarget[k]))
                } else {
                    fading.append((index: k, value: smoothPianoKeys[k]))
                }
            }
            pressed.sort { $0.value > $1.value }
            var keep: [Int] = []
            keep.reserveCapacity(maxVoices)
            for item in pressed where keep.count < maxVoices {
                let dominated = keep.contains { prev in
                    let d = abs(prev - item.index)
                    guard d <= 2 else { return false }
                    let prevVal = pianoActiveTarget[prev]
                    return item.value < prevVal * neighborBleedRatio(d)
                }
                if !dominated { keep.append(item.index) }
            }
            if keep.count < maxVoices {
                fading.sort { $0.value > $1.value }
                for item in fading where keep.count < maxVoices {
                    let nearPressed = keep.contains { abs($0 - item.index) <= 2 }
                    if !nearPressed { keep.append(item.index) }
                }
            }
            var mask = [Bool](repeating: false, count: Self.pianoKeyCount)
            for k in keep { mask[k] = true }
            for k in 0..<Self.pianoKeyCount where !mask[k] {
                smoothPianoKeys[k] = 0
            }
        }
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
