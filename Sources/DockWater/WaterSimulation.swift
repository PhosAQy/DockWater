import Foundation

struct WaterParticle {
    var x: Float      // normalized 0...1 along Dock width
    var y: Float      // normalized 0...1 from bottom to top
    var vx: Float     // normalized units per second
    var vy: Float
    var radius: Float // points
    var life: Float   // 0...1 remaining
    var maxLife: Float
    var isBubble: Bool
}

struct SandGrain {
    var x: Float
    var y: Float
    var vx: Float
    var vy: Float
    var radius: Float
    var tone: UInt8      // 0 = oat cream, 1 = warm sand, 2 = roasted sandstone
    var restOffset: Float
}

struct PourSnapshot {
    var active: Bool = false
    var aperture: CGFloat = 0.0       // 0...1 recessed top opening iris scale
    var streamTop: CGFloat = 0.895    // inside top rim so it never clips the Dock border
    var streamBottom: CGFloat = 0.895
    var streamWidth: CGFloat = 0.0
    var topX: CGFloat = 0.088
    var impactX: CGFloat = 0.088
    var phase: CGFloat = 0.0
}

struct PointerInteraction {
    var active: Bool = false
    var u: Float = 0.5        // normalized 0...1 along Dock width
    var speedU: Float = 0.0   // normalized horizontal velocity (dock widths / sec)
    var proximity: Float = 0  // 0...1 falloff when near/over the Dock capsule
    var halfWidthU: Float = 0.049 // ~1.5 Dock icons full width dynamically scaled to Dock geometry
}

private struct BassRipple {
    var centerU: Float
    var age: Float
    var strength: Float
}

final class WaterSimulation {
    let columnCount = 200
    private(set) var frontHeights: [Float]
    private(set) var backHeights: [Float]
    private(set) var foam: [Float]
    private(set) var particles: [WaterParticle] = []
    private(set) var sandGrains: [SandGrain] = []
    private(set) var pianoKeys: [Float] = [Float](repeating: 0, count: 88)
    private(set) var pourSnapshot = PourSnapshot()

    private var frontVel: [Float]
    private var backVel: [Float]
    private var leftDelta: [Float]
    private var rightDelta: [Float]
    private var pressMasks: [Float]
    private var sandBins = [Float](repeating: 0, count: 200)
    private var prevSandEnergy = [Float](repeating: 0, count: 200)
    // Pre-allocated scratch buffers to avoid per-frame heap allocations at 60–120 FPS.
    private var mergedCols = [Float](repeating: 0, count: 200)
    private var spectrumOut = [Float](repeating: 0, count: 200)
    private var bandEnvelope: [Float]
    private var splashStrength: [Float]
    private var sandLevelBuf = [Float](repeating: 0, count: 200)
    private var sandKickBuf = [Float](repeating: 0, count: 200)
    private var smoothCentroid: Float = 0.35
    private var shimmerPhase: Float = 0
    private(set) var albumIntensity: Float = 0
    // nil for audio-only input, 0...1 for a timed recording.
    var albumDrive: Float?
    private var albumGain: Float = 1
    private var albumAccent: Float = 1
    private var albumPhase: Float = 0
    private var beatDensity: Float = 0
    private var pourElapsed: Float = 10.0
    private var pourDuration: Float = 1.75
    // Subtle interactive physics: track-change swell & bass-hit horizontal ripples
    private var trackWavePos: Float = -1.0
    var rippleFront: Float? { trackWavePos >= -0.15 ? trackWavePos : nil }
    private var bassRipples: [BassRipple] = []
    private var smoothBass: Float = 0.12
    private var bassRippleCooldown: Float = 0.0
    // Universal audio-gap track-change detector (works for NeteaseMusic 3.x, browsers, etc.).
    private var quietGapDuration: Float = 0.0
    private var trackGapCooldown: Float = 0.0
    private var hasSeenAudioBefore: Bool = false
    // Smooth eased pointer press-down (0 -> 1 gradually when cursor enters Dock).
    private var pointerDepth: Float = 0.0
    private var smoothPointerU: Float = 0.5
    private var smoothPointerHalfWidthU: Float = 0.049
    private var rngState: UInt64 = 0x9E3779B97F4A7C15
    private let maxParticles = 160
    private let maxSandAirborne = 360
    private var lastStyle: VisualStyle = .clearWater

    /// Visual presence (0 = faded completely out when silent, 1 = active).
    private(set) var visibility: Float = 0

    init() {
        frontHeights = [Float](repeating: 0.20, count: columnCount)
        backHeights = [Float](repeating: 0.17, count: columnCount)
        foam = [Float](repeating: 0, count: columnCount)
        frontVel = [Float](repeating: 0, count: columnCount)
        backVel = [Float](repeating: 0, count: columnCount)
        leftDelta = [Float](repeating: 0, count: columnCount)
        rightDelta = [Float](repeating: 0, count: columnCount)
        pressMasks = [Float](repeating: 0, count: columnCount)
        bandEnvelope = [Float](repeating: 0, count: columnCount)
        splashStrength = [Float](repeating: 0, count: columnCount)
        particles.reserveCapacity(maxParticles)
        initSandBed()
    }

    private func nextRandom() -> Float {
        var x = rngState
        x ^= x >> 12
        x ^= x << 25
        x ^= x >> 27
        rngState = x
        let v = x &* 0x2545F4914F6CDD1D
        return Float((v >> 40) & 0xFFFFFF) / Float(0x1000000)
    }

    private func restingSandHeight(u: Float) -> Float {
        // Gentle organic dune bed seated safely above the bottom Liquid Glass rim distortion.
        let mound1 = exp(-pow((u - 0.26) / 0.19, 2.0)) * 0.036
        let mound2 = exp(-pow((u - 0.68) / 0.22, 2.0)) * 0.030
        let micro = 0.007 * sin(u * Float.pi * 7.0 + 0.6)
        return max(0.112, 0.122 + mound1 + mound2 + micro)
    }

    private func initSandBed() {
        sandGrains.removeAll(keepingCapacity: true)
        sandGrains.reserveCapacity(maxSandAirborne)
        if sandBins.count != columnCount {
            sandBins = [Float](repeating: 0, count: columnCount)
            prevSandEnergy = [Float](repeating: 0, count: columnCount)
        }
        for i in 0..<columnCount {
            let u = Float(i) / Float(columnCount - 1)
            let h = restingSandHeight(u: u)
            sandBins[i] = h
            prevSandEnergy[i] = 0
        }
    }

    private struct SpectrumSummary {
        let energy: Float       // merged stereo RMS energy
        let hold: Float         // merged stereo slow hold
        let agitation: Float    // merged spectral flux + high energy
        let centroid: Float     // smoothed pitch center of mass (0.06 ... 0.94)
    }

    /// True whenever pouring, interactive ripples, cursor press, particles, foam, or wave velocity
    /// still need high-rate 60–120 FPS updates. When false and audio is silent, the host can drop
    /// to a low-rate idle heartbeat and skip redundant redraws.
    var hasActiveMotion: Bool {
        if pourElapsed < pourDuration { return true }
        if lastStyle == .piano {
            for k in 0..<pianoKeys.count where pianoKeys[k] > 0.006 {
                return true
            }
            return false
        }
        if lastStyle == .albumWave {
            if albumIntensity > 0.001 { return true }
            if let drive = albumDrive, drive > 0, drive < 1 { return true }
        }
        if trackWavePos >= -0.15 { return true }
        if !bassRipples.isEmpty { return true }
        if pointerDepth > 0.004 { return true }
        if !particles.isEmpty || !sandGrains.isEmpty { return true }
        for i in 0..<columnCount {
            if abs(frontVel[i]) > 0.0008 || abs(backVel[i]) > 0.0008 || foam[i] > 0.006 {
                return true
            }
        }
        return false
    }

    /// Populates `spectrumOut` in-place with zero per-frame array allocations.
    private func computeSpectrumProfile(audio: AudioSnapshot, peakExp: Float, dtScale: Float) -> SpectrumSummary {
        let count = columnCount
        if mergedCols.count != count { mergedCols = [Float](repeating: 0, count: count) }
        if spectrumOut.count != count { spectrumOut = [Float](repeating: 0, count: count) }

        let energy = max(audio.energyL, audio.energyR) * 0.55 + (audio.energyL + audio.energyR) * 0.225
        let hold = max(audio.holdL, audio.holdR) * 0.55 + (audio.holdL + audio.holdR) * 0.225
        let agitation = max(audio.agitationL, audio.agitationR) * 0.55 + (audio.agitationL + audio.agitationR) * 0.225

        let bandCount = min(audio.bandsL.count, audio.bandsR.count)
        guard !audio.isSilent && bandCount > 1 else {
            for i in 0..<count {
                mergedCols[i] = 0
                spectrumOut[i] = 0
            }
            return SpectrumSummary(
                energy: energy,
                hold: hold,
                agitation: agitation,
                centroid: smoothCentroid
            )
        }

        var sum: Float = 0
        var maxVal: Float = 0
        var centNum: Float = 0
        var centDen: Float = 0

        for i in 0..<count {
            let u = Float(i) / Float(count - 1)
            let pos = u * Float(bandCount - 1)
            let idx0 = max(0, min(bandCount - 1, Int(pos)))
            let idx1 = max(0, min(bandCount - 1, idx0 + 1))
            let frac = pos - Float(idx0)
            let prevIdx = max(0, idx0 - 1)
            let nextIdx = min(bandCount - 1, idx1 + 1)

            let lCenter = audio.bandsL[idx0] * (1 - frac) + audio.bandsL[idx1] * frac
            let vL = audio.bandsL[prevIdx] * 0.08 + lCenter * 0.84 + audio.bandsL[nextIdx] * 0.08
            let rCenter = audio.bandsR[idx0] * (1 - frac) + audio.bandsR[idx1] * frac
            let vR = audio.bandsR[prevIdx] * 0.08 + rCenter * 0.84 + audio.bandsR[nextIdx] * 0.08

            let m = max(0, max(vL, vR) * 0.55 + (vL + vR) * 0.225)
            mergedCols[i] = m
            sum += m
            if m > maxVal { maxVal = m }
            let w = pow(m, 2.6)
            centNum += u * w
            centDen += w
        }

        let targetCent: Float = centDen > 0.002 ? max(0.05, min(0.95, centNum / centDen)) : smoothCentroid
        smoothCentroid += (targetCent - smoothCentroid) * min(1.0, 0.30 * dtScale)

        let mean = sum / Float(count)
        // Aggressive floor cut + sharp exponent keeps quiet edge bands calm and active bands unmistakable.
        let floorCut = min(0.32, mean * 0.72)
        let denom = max(0.24, maxVal - floorCut)
        for i in 0..<count {
            let u = Float(i) / Float(count - 1)
            let m = mergedCols[i]
            let rel = max(0, min(1.0, (m - floorCut) / denom))
            let contrast = m * 0.22 + pow(rel, 1.85) * maxVal * 0.78
            // Narrower centroid swell preserves simultaneous distinct peaks across the spectrum.
            let dist = (u - smoothCentroid) / 0.17
            let centSwell = exp(-(dist * dist)) * maxVal
            let combined = contrast * 0.86 + centSwell * 0.14
            spectrumOut[i] = pow(max(0, min(1.0, combined)), peakExp)
        }
        return SpectrumSummary(energy: energy, hold: hold, agitation: agitation, centroid: smoothCentroid)
    }

    func triggerPourIn(style: VisualStyle) {
        albumIntensity = 0
        albumGain = albumDrive ?? 1
        beatDensity = 0
        pourElapsed = 0
        pourDuration = (style == .honey) ? 2.65 : (style == .piano ? 0.85 : 2.15)
        lastStyle = style
        particles.removeAll(keepingCapacity: true)
        sandGrains.removeAll(keepingCapacity: true)
        if style == .piano {
            for k in 0..<pianoKeys.count { pianoKeys[k] = 0 }
        }
        for i in 0..<columnCount {
            frontHeights[i] = 0.002
            backHeights[i] = 0.002
            frontVel[i] = 0
            backVel[i] = 0
            foam[i] = 0
            bandEnvelope[i] = 0
            sandBins[i] = 0.002
            prevSandEnergy[i] = 0
        }
        visibility = 1.0
        pourSnapshot = PourSnapshot(active: true, aperture: 0.0, streamTop: 0.895, streamBottom: 0.895, streamWidth: 0.0, topX: 0.088, impactX: 0.088, phase: 0)
    }

    func triggerTrackChangeSwell() {
        if albumDrive == nil { trackWavePos = -0.06 }
    }

    func triggerNeedleDrop() {
        trackWavePos = 0
        trackGapCooldown = 2.2
    }

    func step(audio: AudioSnapshot, settings: SettingsStore, config: VisualConfig, style: VisualStyle, forceFadeOut: Bool = false, pointer: PointerInteraction = PointerInteraction(), dt: Float) {
        if style != lastStyle {
            let switchingWater = lastStyle.isWater && style.isWater
            albumIntensity = 0
            albumGain = albumDrive ?? 1
            beatDensity = 0
            lastStyle = style
            particles.removeAll(keepingCapacity: true)
            for i in 0..<columnCount {
                foam[i] = 0
                if !switchingWater { bandEnvelope[i] = 0 }
            }
            if style == .dune && pourElapsed >= pourDuration {
                initSandBed()
            }
        }

        let clampedDT = min(0.033, max(0.001, dt))
        let dtScale = clampedDT * 60.0
        shimmerPhase += clampedDT

        // Advance track-change passing swell wave (sweeps visibly left -> right over ~1.05s).
        if trackWavePos >= -0.15 {
            trackWavePos += clampedDT * 1.15
            if trackWavePos > 1.24 {
                trackWavePos = -1.0
            }
        }

        // Universal audio-gap detector for players without distributed notifications (e.g. NeteaseMusic 3.x, web players).
        if trackGapCooldown > 0 {
            trackGapCooldown = max(0, trackGapCooldown - clampedDT)
        }
        let overallEnergy = max(audio.energyL, audio.energyR)
        if !audio.isSilent && overallEnergy > 0.16 {
            if hasSeenAudioBefore && quietGapDuration >= 0.16 && quietGapDuration <= 5.0 && trackGapCooldown <= 0 && !forceFadeOut && pourElapsed >= pourDuration {
                triggerTrackChangeSwell()
                trackGapCooldown = 2.2
            }
            hasSeenAudioBefore = true
            quietGapDuration = 0
        } else if overallEnergy < 0.06 {
            quietGapDuration += clampedDT
        }

        // Automatic audio gain can make a quiet voice as prominent as a drum.
        // Use the uncompressed level to keep soft passages small in album mode.
        if style == .albumWave {
            let x = min(1, max(0, (audio.rawRMS - 0.018) / 0.108))
            albumAccent = 0.10 + 0.90 * x * x * (3 - 2 * x)
        }

        // Detect crisp low-frequency bass transient (40–130 Hz) and emit a clearly visible horizontal ripple.
        if bassRippleCooldown > 0 {
            bassRippleCooldown = max(0, bassRippleCooldown - clampedDT)
        }
        let bandCount = min(audio.bandsL.count, audio.bandsR.count)
        let bassCount = min(7, bandCount)
        var bassEnergy: Float = 0
        var bassOrigin: Float = 0.10
        if !audio.isSilent && bassCount > 0 {
            var sum: Float = 0
            var peakB: Float = 0
            var strongest: Float = 0
            for b in 0..<bassCount {
                let l = audio.bandsL[b]
                let r = audio.bandsR[b]
                let v = max(l, r) * 0.6 + (l + r) * 0.2
                sum += v
                if b < 5 && v > peakB { peakB = v }
                if style.isWater && v > strongest {
                    strongest = v
                    bassOrigin = max(3 / Float(columnCount - 1), Float(b) / Float(max(1, bandCount - 1)))
                }
            }
            let avgB = sum / Float(bassCount)
            bassEnergy = max(avgB, peakB * 0.85)
        }
        let bassDelta = bassEnergy - smoothBass
        let bassRate: Float = bassEnergy > smoothBass ? 0.045 : 0.065
        smoothBass += bassDelta * min(1.0, bassRate * dtScale)
        if !audio.isSilent && !forceFadeOut && pourElapsed >= pourDuration && bassRippleCooldown <= 0
            && bassEnergy > 0.24 && bassDelta > 0.075 && (style != .albumWave || albumDrive != 0) {
            let strength = min(1.0, max(0.55, bassDelta / 0.18)) * (style == .albumWave ? albumAccent : 1)
            bassRipples.append(BassRipple(centerU: bassOrigin, age: 0, strength: strength))
            if bassRipples.count > 3 {
                bassRipples.removeFirst()
            }
            if style == .albumWave { beatDensity = min(1, beatDensity + strength * 0.32) }
            bassRippleCooldown = 0.28
        }
        if !bassRipples.isEmpty {
            var idx = bassRipples.count - 1
            while idx >= 0 {
                bassRipples[idx].age += clampedDT
                if bassRipples[idx].age > 0.95 {
                    bassRipples.remove(at: idx)
                }
                idx -= 1
            }
        }

        if forceFadeOut && pourElapsed < pourDuration {
            pourElapsed = pourDuration
            pourSnapshot = PourSnapshot()
        }

        let isPouring = !forceFadeOut && (pourElapsed < pourDuration)
        var pourT: Float = 1.0
        if isPouring {
            pourElapsed += clampedDT
            pourT = min(1.0, pourElapsed / max(0.2, pourDuration))
        }

        // Keep liquid calmly visible at the bottom when silent; fade out only when disabled or switching styles.
        let targetVis: Float = forceFadeOut ? 0.0 : 1.0
        let visRate: Float
        if forceFadeOut {
            visRate = 0.095
        } else {
            switch style {
            case .clearWater, .ocean, .albumWave: visRate = targetVis > visibility ? 0.18 : 0.032
            case .honey:              visRate = targetVis > visibility ? 0.14 : 0.025
            case .dune:               visRate = targetVis > visibility ? 0.18 : 0.028
            case .piano:              visRate = targetVis > visibility ? 0.22 : 0.032
            }
        }
        visibility += (targetVis - visibility) * min(1.0, visRate * dtScale)
        if isPouring { visibility = 1.0 }
        if forceFadeOut && visibility < 0.015 {
            visibility = 0.0
        }

        // Ease pointer press-down smoothly over ~0.28s after cursor enters the Dock (no abrupt snap).
        let targetDepth: Float = (!forceFadeOut && !isPouring && pointer.active) ? pointer.proximity : 0.0
        let depthRate: Float = targetDepth > pointerDepth ? 0.095 : 0.065
        pointerDepth += (targetDepth - pointerDepth) * min(1.0, depthRate * dtScale)
        if pointerDepth < 0.004 && targetDepth == 0 {
            pointerDepth = 0
        }
        if pointer.active {
            if pointerDepth < 0.05 {
                smoothPointerU = pointer.u
            } else {
                smoothPointerU += (pointer.u - smoothPointerU) * min(1.0, 0.28 * dtScale)
            }
            smoothPointerHalfWidthU = pointer.halfWidthU
        }
        let effectivePointer = PointerInteraction(
            active: pointerDepth > 0.004,
            u: smoothPointerU,
            speedU: pointer.speedU,
            proximity: pointerDepth,
            halfWidthU: smoothPointerHalfWidthU
        )

        if style == .piano {
            stepPiano(audio: audio, pourT: isPouring ? pourT : nil, pianoMode: settings.pianoMode, dtScale: dtScale)
            pourSnapshot = PourSnapshot()
            return
        }
        if style == .dune {
            stepSolidSand(audio: audio, maxCap: max(0.45, min(0.86, Float(config.physics.maxHeight) + 0.10)), pourT: isPouring ? pourT : nil, pointer: effectivePointer, dt: clampedDT, dtScale: dtScale)
        } else {
            stepLiquid(audio: audio, settings: settings, config: config, style: style, pourT: isPouring ? pourT : nil, pointer: effectivePointer, dt: clampedDT, dtScale: dtScale)
        }

        updatePourSnapshot(isPouring: isPouring, pourT: pourT)
    }

    private func stepPiano(audio: AudioSnapshot, pourT: Float?, pianoMode: PianoMode, dtScale: Float) {
        if pianoKeys.count != 88 {
            pianoKeys = [Float](repeating: 0, count: 88)
        }
        let hasInput = !audio.isSilent && audio.pianoKeys.count == 88
        var nonzeroCount = 0
        var targetCache = [Float](repeating: 0, count: 88)
        for k in 0..<88 {
            var target: Float = hasInput ? max(0, min(1.0, audio.pianoKeys[k])) : 0
            // Graceful left-to-right glissando key ripple on enter.
            if let pt = pourT {
                let u = Float(k) / 87.0
                let d = (u - pt * 1.15) / 0.065
                let glint = exp(-(d * d)) * 0.58
                target = max(target, glint)
            }
            targetCache[k] = target
            if target > pianoKeys[k] {
                pianoKeys[k] = target // Zero extra attack lag on piano strikes
            } else {
                pianoKeys[k] += (target - pianoKeys[k]) * min(1.0, (pianoMode == .rhythm ? 0.34 : 0.45) * dtScale)
            }
            if pianoKeys[k] < 0.004 && target == 0 {
                pianoKeys[k] = 0
            } else if pianoKeys[k] > 0 {
                nonzeroCount += 1
            }
        }

        // Strict <= 10 voices & bleed filter only in `.transcription` mode; `.rhythm` lets all 88 keys breathe continuously.
        if pianoMode == .transcription && pourT == nil && nonzeroCount > 0 {
            let maxVoices = 10
            func bleedRatio(_ dist: Int) -> Float { dist == 1 ? 0.74 : 0.60 }
            var pressed: [(index: Int, value: Float)] = []
            pressed.reserveCapacity(16)
            var fading: [(index: Int, value: Float)] = []
            fading.reserveCapacity(nonzeroCount)
            for k in 0..<88 where pianoKeys[k] > 0 {
                if targetCache[k] > 0.02 {
                    pressed.append((index: k, value: targetCache[k]))
                } else {
                    fading.append((index: k, value: pianoKeys[k]))
                }
            }
            pressed.sort { $0.value > $1.value }
            var keep: [Int] = []
            keep.reserveCapacity(maxVoices)
            for item in pressed where keep.count < maxVoices {
                let dominated = keep.contains { prev in
                    let d = abs(prev - item.index)
                    return d <= 2 && item.value < targetCache[prev] * bleedRatio(d)
                }
                if !dominated { keep.append(item.index) }
            }
            if keep.count < maxVoices {
                fading.sort { $0.value > $1.value }
                for item in fading where keep.count < maxVoices {
                    if keep.allSatisfy({ abs($0 - item.index) > 2 }) {
                        keep.append(item.index)
                    }
                }
            }
            var mask = [Bool](repeating: false, count: 88)
            for k in keep { mask[k] = true }
            for k in 0..<88 where !mask[k] {
                pianoKeys[k] = 0
            }
        }
    }

    private func updatePourSnapshot(isPouring: Bool, pourT pt: Float) {
        guard isPouring else {
            pourSnapshot = PourSnapshot()
            return
        }
        // Recessed opening sits cleanly inside the top glass edge (zero clipping past Dock border).
        let streamX: Float = 0.088
        let ceilingY: Float = 0.895
        let impactCol = max(0, min(columnCount - 1, Int(streamX * Float(columnCount - 1))))
        let surfaceY = max(0.015, min(ceilingY - 0.02, frontHeights[impactCol]))

        let apertureOpen = min(1.0, pt / 0.07)
        let apertureClose: Float = pt > 0.83 ? max(0, 1.0 - (pt - 0.83) / 0.14) : 1.0
        let aperture = apertureOpen * apertureClose

        let streamBottom: Float = pt < 0.06
            ? ceilingY
            : (pt < 0.15
                ? max(surfaceY, ceilingY - ((pt - 0.06) / 0.09) * (ceilingY - surfaceY))
                : surfaceY)
        let streamTop: Float = pt < 0.78
            ? ceilingY
            : max(surfaceY, ceilingY - ((pt - 0.78) / 0.14) * (ceilingY - surfaceY))
        let openW: Float = pt < 0.06 ? 0 : min(1.0, (pt - 0.06) / 0.06)
        let closeW: Float = pt > 0.78 ? max(0, 1.0 - (pt - 0.78) / 0.14) : 1.0
        let pulse = 0.94 + 0.06 * sin(shimmerPhase * 22.0)
        let widthScale = openW * closeW * pulse
        let active = aperture > 0.02 || ((streamTop > streamBottom + 0.012) && (widthScale > 0.03))
        pourSnapshot = PourSnapshot(
            active: active,
            aperture: CGFloat(aperture),
            streamTop: CGFloat(streamTop),
            streamBottom: CGFloat(streamBottom),
            streamWidth: CGFloat(widthScale),
            topX: CGFloat(streamX),
            impactX: CGFloat(streamX),
            phase: CGFloat(shimmerPhase)
        )
    }

    // MARK: - Solid Granular Sand (Heightfield Dune Pile + Angle of Repose + Airborne Spray)

    private func stepSolidSand(audio: AudioSnapshot, maxCap: Float, pourT: Float?, pointer: PointerInteraction, dt: Float, dtScale: Float) {
        let count = columnCount
        if sandBins.count != count {
            initSandBed()
        }

        // 1. Acoustic mounding & dry-sand settling on the solid bottom-anchored pile (reusing scratch buffers).
        _ = computeSpectrumProfile(audio: audio, peakExp: 0.96, dtScale: dtScale)
        if sandLevelBuf.count != count { sandLevelBuf = [Float](repeating: 0, count: count) }
        if sandKickBuf.count != count { sandKickBuf = [Float](repeating: 0, count: count) }
        let riseRate = min(1.0, (pourT != nil ? 0.34 : 0.26) * dtScale)
        let fallRate = min(1.0, 0.082 * dtScale)

        for i in 0..<count {
            let u = Float(i) / Float(count - 1)
            let lvl = audio.isSilent ? 0 : min(1.0, spectrumOut[i])
            sandLevelBuf[i] = lvl
            let kick = audio.isSilent ? 0 : max(0, lvl - prevSandEnergy[i])
            sandKickBuf[i] = kick
            prevSandEnergy[i] += (lvl - prevSandEnergy[i]) * (lvl > prevSandEnergy[i] ? 0.54 : 0.20)

            let rest = restingSandHeight(u: u)
            var target = min(maxCap, rest + lvl * 0.48)
            // Track-change swell visibly rolls a clean dune wave left -> right.
            if trackWavePos >= -0.15 && pourT == nil {
                let d = (u - trackWavePos) / 0.095
                let ridge = exp(-(d * d)) * 0.22
                target = min(maxCap, max(target + ridge * 0.72, 0.38 + ridge * 0.45))
            }
            // Visible horizontal seismic pulse from bass transients.
            if pourT == nil && !bassRipples.isEmpty {
                var pulse: Float = 0
                for r in bassRipples {
                    let radius = r.age * 1.25
                    let front = abs(abs(u - r.centerU) - radius)
                    if front < 0.095 {
                        let decay = pow(max(0, 1.0 - r.age / 0.95), 0.65)
                        pulse += (1.0 - front / 0.095) * decay * r.strength * 0.13
                    }
                }
                target = min(maxCap, target + pulse)
            }
            // Natural C-infinity curved thumb-press trough (no flat bottom) + twin rounded displaced sand shoulders.
            var pressMask: Float = 0
            if pourT == nil && pointer.active && pointer.proximity > 0.02 {
                let ad = abs(u - pointer.u)
                let hw = max(0.028, pointer.halfWidthU)
                let cg: Float = ad / (hw * 0.66)
                if cg < 2.6 {
                    pressMask = exp(-(cg * cg)) * pointer.proximity
                }
                let ridgeCenter = hw * 1.20
                let rg: Float = (ad - ridgeCenter) / (hw * 0.48)
                if abs(rg) < 2.3 {
                    target = min(maxCap, target + exp(-(rg * rg)) * 0.155 * pointer.proximity)
                }
            }
            if pressMask > 0.001 {
                target = target * (1.0 - pressMask) + 0.082 * pressMask
            }
            if let pt = pourT {
                let flowProg = max(0, min(1.0, (pt - 0.09) / 0.72))
                let rightEdge: Float = 0.088 + flowProg * 0.95
                let leftEdge: Float = 0.088 - min(0.088, flowProg * 0.36)
                if u > rightEdge || u < leftEdge {
                    target = 0.002
                } else {
                    let distRight = rightEdge - u
                    let nose = min(1.0, distRight / 0.07)
                    target *= (0.45 + 0.55 * nose)
                }
            }
            let rate = pressMask > 0.2 ? min(1.0, 0.58 * dtScale) : (target > sandBins[i] ? riseRate : fallRate)
            sandBins[i] += (target - sandBins[i]) * rate
        }

        // 2. Dry-sand angle-of-repose relaxation (crisp sloped sand dunes, zero liquid sloshing).
        let maxSlope: Float = 0.026
        for _ in 0..<6 {
            for i in 0..<(count - 1) {
                let d = sandBins[i] - sandBins[i + 1]
                if d > maxSlope {
                    let t = (d - maxSlope) * 0.42
                    sandBins[i] -= t
                    sandBins[i + 1] += t
                } else if d < -maxSlope {
                    let t = (-d - maxSlope) * 0.42
                    sandBins[i] += t
                    sandBins[i + 1] -= t
                }
            }
        }

        let floorSand: Float = pourT != nil ? 0.002 : 0.105
        let pressedSandFloor: Float = 0.082
        for i in 0..<count {
            var localFloor = floorSand
            if pourT == nil && pointer.active && pointer.proximity > 0.02 {
                let u = Float(i) / Float(count - 1)
                let ad = abs(u - pointer.u)
                let hw = max(0.028, pointer.halfWidthU)
                let cg: Float = ad / (hw * 0.66)
                if cg < 2.6 {
                    let m = exp(-(cg * cg)) * pointer.proximity
                    sandBins[i] = sandBins[i] * (1.0 - m) + pressedSandFloor * m
                    localFloor = floorSand * (1.0 - m) + pressedSandFloor * m
                }
            }
            sandBins[i] = max(localFloor, min(maxCap, sandBins[i]))
        }

        // 3. Eject real dry-sand grains straight off the visible sand pile surface on beats/energy (not inside cursor pocket).
        if !audio.isSilent && sandGrains.count < maxSandAirborne {
            let spawnAttempts = 30
            for _ in 0..<spawnAttempts where sandGrains.count < maxSandAirborne {
                let col = 1 + Int(nextRandom() * Float(count - 2))
                let lvl = sandLevelBuf[col]
                let kick = sandKickBuf[col]
                let slope = sandBins[col + 1] - sandBins[col - 1]
                let isSteep = abs(slope) > 0.022
                let launchProb = kick * 1.25 + max(0, lvl - 0.24) * 0.20 + (isSteep ? 0.10 : 0)
                guard launchProb > 0.04 && nextRandom() < min(0.85, launchProb) else { continue }

                let u = (Float(col) + (nextRandom() - 0.5) * 0.8) / Float(count - 1)
                let surfaceY = sandBins[col]
                let tr = nextRandom()
                let tone: UInt8 = tr < 0.36 ? 0 : (tr < 0.76 ? 1 : 2)
                let saltateOnly = kick < 0.04 && isSteep
                let vy: Float = saltateOnly
                    ? (0.10 + nextRandom() * 0.18)
                    : min(1.48, (0.34 + nextRandom() * 0.68) * (0.52 + kick * 2.4 + lvl * 0.60))
                let vx: Float = (-slope * 1.55) + (nextRandom() - 0.5) * (saltateOnly ? 0.06 : 0.11)

                sandGrains.append(SandGrain(
                    x: max(0.008, min(0.992, u)),
                    y: surfaceY + 0.004,
                    vx: vx,
                    vy: vy,
                    radius: 0.80 + nextRandom() * 0.78,
                    tone: tone,
                    restOffset: 0
                ))
            }
        }

        // 4. Advance airborne sand grains under heavy dry-sand gravity; re-deposit on contact (no floating, no rubber bounce).
        let gravity: Float = 3.85
        let sprayCeiling = min(0.92, maxCap + 0.16)
        var idx = sandGrains.count - 1
        while idx >= 0 {
            var g = sandGrains[idx]
            g.vy -= gravity * dt
            g.vx *= pow(0.96, dtScale)
            g.x += g.vx * dt
            g.y += g.vy * dt

            if g.x < 0.008 {
                g.x = 0.008
                g.vx = abs(g.vx) * 0.20
            } else if g.x > 0.992 {
                g.x = 0.992
                g.vx = -abs(g.vx) * 0.20
            }

            if g.y > sprayCeiling {
                g.y = sprayCeiling
                if g.vy > 0 { g.vy = -g.vy * 0.05 }
            }

            let col = max(0, min(count - 1, Int(g.x * Float(count - 1))))
            if g.y <= sandBins[col] && g.vy <= 0 {
                // Re-deposit into the solid pile on impact.
                sandBins[col] = min(maxCap, sandBins[col] + 0.0022)
                sandGrains.remove(at: idx)
            } else {
                sandGrains[idx] = g
            }
            idx -= 1
        }

        // Sync frontHeights & backHeights so DockWaterView draws the exact pile heightfield.
        for i in 0..<count {
            frontHeights[i] = sandBins[i]
            backHeights[i] = sandBins[i]
        }
    }

    // MARK: - Fluids

    /// The view joins adjacent samples with straight lines, so the two end samples
    /// each cover half a column. Redistribute displaced water over the free surface
    /// and remove the net vertical velocity, keeping local wave momentum intact.
    private func balanceWater(_ heights: inout [Float], velocity: inout [Float],
                              level: Float, floor: Float, ceiling: Float, front: [Float]? = nil) {
        let last = columnCount - 1
        var residual: Float = 0
        var momentum: Float = 0
        var freeWidth: Float = 0
        for i in heights.indices {
            let width: Float = (i == 0 || i == last) ? 0.5 : 1
            // The rear layer shades the water without filling in foreground troughs.
            heights[i] = min(front?[i] ?? ceiling, max(floor, heights[i]))
            residual += width * (level - heights[i])
            momentum += width * velocity[i]
            freeWidth += width * (1 - pressMasks[i])
        }

        guard freeWidth > 0 else { return }
        let drift = momentum / freeWidth

        // A column that reaches a bound cannot take any more of this correction.
        // Only split the remainder between columns that still have room.
        // Each additional pass fixes at least one more column at its limit.
        for _ in heights.indices {
            guard abs(residual) > 0.0001 && freeWidth > 0 else { break }
            let shift = residual / freeWidth
            freeWidth = 0
            for i in heights.indices {
                let upper = front?[i] ?? ceiling
                let weight = 1 - pressMasks[i]
                let proposed = heights[i] + shift * weight
                let h = min(upper, max(floor, proposed))
                let width: Float = (i == 0 || i == last) ? 0.5 : 1
                residual -= width * (h - heights[i])
                let hasRoom = shift > 0 ? h < upper : h > floor
                if hasRoom { freeWidth += width * weight }
                heights[i] = h
            }
        }
        for i in heights.indices {
            velocity[i] -= drift * (1 - pressMasks[i])
            if heights[i] <= floor { velocity[i] = max(0, velocity[i]) }
            if heights[i] >= (front?[i] ?? ceiling) { velocity[i] = min(0, velocity[i]) }
        }
    }

    /// Only a rising local peak in the input spectrum can flash or throw droplets.
    /// Read the bands before centroid smoothing, wave propagation and volume correction.
    private func updateWaterImpacts(filled: Bool, threshold: Float, gain: Float, dt: Float) {
        let follow = 1 - exp(-dt / 0.065)
        let decay = exp(-dt / 0.085)
        for i in 0..<columnCount {
            foam[i] *= decay
            splashStrength[i] = 0
        }
        for i in 0..<columnCount {
            let band = mergedCols[i]
            let rise = band - bandEnvelope[i]
            bandEnvelope[i] += rise * follow
            guard filled, band > 0.08, rise > 0.035,
                  i == 0 || band > mergedCols[i - 1],
                  i == columnCount - 1 || band >= mergedCols[i + 1] else { continue }

            // Keep edge hits just inside the rounded ends. A short envelope follows the
            // struck frequency, never the crest that subsequently travels away from it.
            let center = min(columnCount - 4, max(3, i))
            let strength = min(1, (rise - 0.035) * 5.4) * min(1, (band - 0.08) * 4) * gain
            // Compare against the previous frame before decay. A held note fires once.
            if strength > threshold && foam[center] <= threshold * decay {
                splashStrength[center] = strength
            }
            for j in max(0, center - 5)...min(columnCount - 1, center + 5) {
                let x = Float(j - center) / 2.4
                foam[j] = max(foam[j], strength * exp(-x * x))
            }
        }
    }

    // A section builds over several beats. A single hit still gets its own
    // immediate flash and travelling ripple, without lifting the whole surface.
    private func advanceAlbumWave(_ audio: AudioSnapshot, profile: SpectrumSummary, dt: Float) {
        beatDensity *= exp(-dt / 1.6)
        let loudness = min(1, sqrt(max(0, audio.rawRMS) / 0.16))
        let sustained = 0.40 * profile.energy + 0.18 * profile.hold + 0.22 * loudness
        let activity = sustained + 0.12 * profile.agitation + 0.08 * beatDensity
        // Smooth late timing data, pauses and seeks without resetting a crest.
        let drive = albumDrive ?? 1
        albumGain += (drive - albumGain) * (1 - exp(-dt / 0.18))
        if abs(albumGain - drive) < 0.001 { albumGain = drive }
        let energy: Float = audio.isSilent ? 0 : min(1, max(0, (activity - 0.18) / 0.63))
        // A slow, low swell carries quiet intros and outros. On pause the
        // existing swell coasts to rest, with no new beats or artificial loop.
        let breath = 0.88 * drive * (1 - drive)
        let target = max(breath, energy * albumAccent * drive)
        let seconds: Float
        if drive == 0 { seconds = 0.62 }
        else if drive < 1 || audio.isSilent { seconds = 0.43 }
        else { seconds = target > albumIntensity ? 1.30 : 0.78 }
        albumIntensity += (target - albumIntensity) * (1 - exp(-dt / seconds))
        if albumIntensity < 0.001 && target == 0 { albumIntensity = 0 }
        // Integrate speed so an abrupt change in rhythm never jumps the crests.
        albumPhase += dt * (0.95 + 1.65 * albumIntensity + (0.40 + beatDensity) * albumGain)
        if albumPhase > 4 * .pi { albumPhase -= 4 * .pi }
    }

    private func stepLiquid(audio: AudioSnapshot, settings: SettingsStore, config: VisualConfig, style: VisualStyle, pourT: Float?, pointer: PointerInteraction, dt clampedDT: Float, dtScale: Float) {
        let isHoney = (style == .honey)
        let isAlbum = style == .albumWave
        let smooth = Float(settings.smoothness)
        let freqW = Float(settings.freqWeight)
        let phys = config.physics
        let partCfg = config.particles

        let stiffness: Float = isHoney ? 0.082 : (Float(phys.stiffnessBase) - smooth * 0.042)
        let damping: Float = isHoney ? 0.115 : (Float(phys.dampingBase) + smooth * 0.048 + 0.065)
        let spread: Float = isHoney ? 0.072 : max(0.02, min(0.058, Float(phys.spreadBase) * 0.40 - smooth * 0.020))
        let floorClamp: Float = 0.115
        let maxCap: Float = max(0.35, min(1.0, Float(phys.maxHeight)))
        let baseLevel: Float = isHoney ? 0.135 : min(maxCap - 0.05, max(0.16, Float(phys.waterLevel ?? 0.27)))
        // Wait until the advancing pour has spanned the Dock before driving waves.
        let waterFilled = !isHoney && (pourT ?? 1) >= 0.80
        let ceilStart: Float = max(0.20, min(maxCap - 0.08, Float(phys.softCeilingStart) + 0.06))
        let ceilSpan: Float = max(0.05, maxCap - ceilStart)
        let peakExp: Float = isHoney ? 0.94 : max(0.5, Float(phys.peakExponent))
        let agGain = Float(phys.agitationGain)
        let agSpeed = Float(phys.agitationSpeed)
        let profile = computeSpectrumProfile(audio: audio, peakExp: peakExp, dtScale: dtScale)
        let localAgitation = profile.agitation
        if isAlbum { advanceAlbumWave(audio, profile: profile, dt: clampedDT) }
        let musicGain: Float = isAlbum ? albumGain : 1
        let rearGain: Float = isAlbum ? musicGain * (0.20 + 0.80 * albumIntensity) : 1
        let meanBand = isHoney ? 0 : spectrumOut.reduce(0, +) / Float(columnCount)
        if !isHoney {
            let impactGain: Float = isAlbum ? (albumDrive == 0 ? 0 : musicGain * albumAccent) : 1
            updateWaterImpacts(filled: waterFilled, threshold: Float(partCfg.breakThreshold), gain: impactGain, dt: clampedDT)
        }

        for i in 0..<columnCount {
            let u = Float(i) / Float(columnCount - 1)
            let sharpBand = spectrumOut[i]
            // Subtract the common lift before the soft ceiling compresses loud passages.
            let freqLift = (sharpBand - meanBand) * (isHoney ? 0.56 : 0.61) * max(0.65, freqW)
            let localDrive = sharpBand

            // Natural gentle rolling wave + subtle surface texture.
            let rollSwell = audio.isSilent ? 0 : sin(u * 10.5 - shimmerPhase * 3.0 * agSpeed) * 0.036 * localDrive
            let p1 = sin(u * Float(phys.chopFreq1) - shimmerPhase * 7.4 * agSpeed)
            let p2 = sin(u * Float(phys.chopFreq2) + shimmerPhase * 10.6 * agSpeed)
            let p3 = sin(u * 37.0 - shimmerPhase * 14.0 * agSpeed + Float(i) * 0.07)
            let boilRaw = (pow(max(0, 0.5 + 0.5 * p1), 2.1) - 0.32) * 0.65
                + p2 * 0.38
                + p3 * 0.30
            let agitationWave = audio.isSilent ? 0 : boilRaw * agGain * (0.28 + 0.92 * localAgitation) * localDrive

            let chop1 = audio.isSilent ? 0 : pow(max(0, 0.5 + 0.5 * sin(u * Float(phys.chopFreq1) - shimmerPhase * 6.0)), 2.2) * Float(phys.chopAmplitude1) * localDrive
            let chop2 = audio.isSilent ? 0 : sin(u * Float(phys.chopFreq2) + shimmerPhase * 9.2) * Float(phys.chopAmplitude2) * localDrive

            let combined: Float
            if isHoney {
                let viscousRipple = audio.isSilent ? 0 : sin(u * 16.0 - shimmerPhase * 2.4) * 0.026 * localDrive
                combined = baseLevel
                    + freqLift
                    + viscousRipple
            } else if isAlbum {
                let swell = sin(u * 4 * .pi - albumPhase) + 0.32 * sin(u * 6 * .pi + albumPhase * 0.5)
                let detail = freqLift + 0.55 * (agitationWave + chop1 + chop2)
                combined = baseLevel + swell * (0.105 * albumIntensity)
                    + detail * (0.065 + 0.685 * albumIntensity) * musicGain + foam[i] * 0.14
            } else {
                combined = baseLevel
                    + freqLift
                    + foam[i] * 0.14
                    + rollSwell
                    + agitationWave
                    + chop1 + chop2
            }

            // Natural C-infinity curved thumb-press trough (~1.5 Dock icons span, zero flat plateau)
            // + twin rounded liquid shoulders bulging seamlessly upward on both sides.
            var pressMask: Float = 0
            var shoulderLift: Float = 0
            if pourT == nil && pointer.active && pointer.proximity > 0.02 {
                let ad = abs(u - pointer.u)
                let hw = max(0.028, pointer.halfWidthU)
                let cg: Float = ad / (hw * 0.66)
                if cg < 2.6 {
                    pressMask = exp(-(cg * cg)) * pointer.proximity
                }
                let ridgeCenter = hw * 1.20
                let rg: Float = (ad - ridgeCenter) / (hw * 0.48)
                if abs(rg) < 2.3 {
                    shoulderLift = exp(-(rg * rg)) * (isHoney ? 0.155 : 0.195) * pointer.proximity
                }
            }

            pressMasks[i] = pressMask

            // Interactive physics overlays (track-change swell, bass transient shockwave).
            var extraLift: Float = 0
            var waveOverrideFloor: Float = 0
            if pourT == nil {
                if trackWavePos >= -0.15 {
                    let td: Float = (u - trackWavePos) / (isHoney ? 0.105 : (isAlbum ? 0.078 : 0.125))
                    let g: Float = exp(-(td * td))
                    // A narrower crest and shallow trailing trough mark the stylus contact.
                    let swell: Float = isAlbum ? (g - 0.55 * exp(-pow(td + 1.45, 2))) * 0.145
                        : g * (isHoney ? 0.30 : 0.28)
                    extraLift += swell
                    // Guarantee the page-turn roller rises cleanly above whatever music is playing.
                    waveOverrideFloor = g * (isHoney ? 0.56 : (isAlbum ? 0.37 : 0.50))
                }
                if !bassRipples.isEmpty {
                    for r in bassRipples {
                        let radius: Float = r.age * (isHoney ? 0.92 : 1.0)
                        let dist: Float = abs(u - r.centerU) - radius
                        let width: Float = isHoney ? 0.095 : 0.145
                        if abs(dist) < width {
                            let phase: Float = (dist / width) * Float.pi
                            let decay: Float = pow(max(0, 1.0 - r.age / 0.95), 0.65)
                            let amp: Float = (isHoney ? 0.16 : 0.12 * min(1, r.age / 0.12)) * decay * r.strength
                            // A crest with equal displaced troughs, joining the surface at zero slope.
                            let c = cos(phase)
                            let shape = isHoney ? c : (c + cos(2 * phase)) * 0.5
                            extraLift += shape * amp * musicGain
                        }
                    }
                }
            }
            let totalCombined = max(combined + extraLift + shoulderLift, waveOverrideFloor)

            let unpressedTarget: Float
            if totalCombined <= ceilStart {
                unpressedTarget = max(floorClamp, totalCombined)
            } else {
                let excess = totalCombined - ceilStart
                unpressedTarget = ceilStart + ceilSpan * tanh(excess / ceilSpan)
            }
            // Dip cleanly below resting floor; bottom bevel fade in DockWaterView prevents glowing double-line refraction.
            let pressedLiquidFloor: Float = 0.082
            let rawTargetFront: Float = pressMask > 0.001
                ? (unpressedTarget * (1.0 - pressMask) + pressedLiquidFloor * pressMask)
                : unpressedTarget
            if pressMask > 0.05 {
                foam[i] *= max(0, 1.0 - pressMask * 1.45)
            }
            var targetFront = rawTargetFront
            if let pt = pourT {
                // Distinct advancing flood front sweeping strictly left -> right from the vertical stream.
                let streamX: Float = 0.088
                let floodProg = max(0, min(1.0, (pt - 0.10) / 0.67))
                let rightFront: Float = streamX + pow(floodProg, 0.92) * 0.96
                let leftFront: Float = streamX - min(streamX, floodProg * 0.44)
                let musicBlend = max(0, min(1.0, isHoney ? (pt - 0.55) / 0.42 : (pt - 0.80) / 0.20))
                let baseFloodLevel: Float = isHoney ? 0.18 : baseLevel

                if u > rightFront + 0.015 || u < leftFront - 0.015 {
                    targetFront = 0.002
                } else {
                    // Blend from a smooth flooded bore into live audio as the stream finishes.
                    let behindDist = max(0, rightFront - u)
                    let frontTaper = max(0, min(1.0, behindDist / 0.055))
                    let noseBump: Float = (floodProg > 0.02 && floodProg < 0.98 && behindDist < 0.08)
                        ? sin((behindDist / 0.08) * Float.pi) * (isHoney ? 0.065 : 0.085)
                        : 0
                    let fillDepth = min(1.0, max(0, (pt - 0.09) / 0.24))
                    let impactMound = exp(-pow((u - streamX) / 0.048, 2.0)) * (pt < 0.80 ? (isHoney ? 0.075 : 0.048) : 0)
                    let flatFlood = (baseFloodLevel * (0.45 + 0.55 * fillDepth) + impactMound + noseBump) * frontTaper
                    let liveHeight = rawTargetFront * frontTaper
                    targetFront = max(0.002, flatFlood * (1.0 - musicBlend) + liveHeight * musicBlend)
                }
            }
            let pullBase: Float = isHoney
                ? (pourT != nil ? 0.28 : 0.165)
                : (pourT != nil ? 0.48 : 0.36 - smooth * 0.14 + foam[i] * 0.14)
            let pull: Float = pressMask > 0.15 ? max(pullBase, 0.58 * pressMask + pullBase * (1.0 - pressMask)) : pullBase
            let fForce = (targetFront - frontHeights[i]) * pull
                + ((pourT != nil ? targetFront : baseLevel) - frontHeights[i]) * stiffness * 0.14 * (1.0 - pressMask)
            frontVel[i] += fForce * dtScale
            frontVel[i] *= pow(1.0 - damping, dtScale)
            if pressMask > 0.75 {
                frontVel[i] *= (1.0 - 0.55 * pressMask)
            }

            let backWave: Float = audio.isSilent || (!isHoney && !waterFilled)
                ? 0
                : sin(u * (isHoney ? 13.0 : 22.0) - shimmerPhase * (isHoney ? 1.55 : 4.0 * agSpeed))
                    * (isHoney ? (0.018 + 0.022 * localDrive) : (0.020 + 0.042 * localDrive)) * rearGain
            var rawBack = (baseLevel * 0.92 + (targetFront - baseLevel) * 0.68 + backWave)
            if pressMask > 0.001 {
                rawBack = rawBack * (1.0 - pressMask) + 0.078 * pressMask
            }
            if let pt = pourT {
                let floodProg = max(0, min(1.0, (pt - 0.12) / 0.69))
                let rightFront: Float = 0.088 + pow(floodProg, 0.94) * 0.96
                let leftFront: Float = 0.088 - min(0.088, floodProg * 0.42)
                if u > rightFront || u < leftFront {
                    rawBack = 0.002
                } else {
                    rawBack = max(0.002, rawBack * min(1.0, (rightFront - u) / 0.06))
                }
            }
            let backTarget: Float
            if rawBack <= ceilStart {
                backTarget = max(pourT != nil ? 0.002 : (pressMask > 0.05 ? 0.078 : (floorClamp - 0.01)), rawBack)
            } else {
                backTarget = ceilStart + ceilSpan * tanh((rawBack - ceilStart) / ceilSpan)
            }
            let bForce = (backTarget - backHeights[i]) * (isHoney ? 0.085 : 0.14)
            backVel[i] += bForce * dtScale
            backVel[i] *= pow(1.0 - (isHoney ? 0.11 : 0.072), dtScale)
        }

        for i in 0..<columnCount {
            frontHeights[i] += frontVel[i] * dtScale
            backHeights[i] += backVel[i] * dtScale
        }

        let passes = isHoney ? 2 : max(0, min(6, phys.lateralSmoothingPasses))
        for _ in 0..<passes {
            for i in 0..<columnCount {
                if i > 0 {
                    leftDelta[i] = spread * (frontHeights[i] - frontHeights[i - 1])
                    frontVel[i - 1] += leftDelta[i] * 0.24
                }
                if i < columnCount - 1 {
                    rightDelta[i] = spread * (frontHeights[i] - frontHeights[i + 1])
                    frontVel[i + 1] += rightDelta[i] * 0.24
                }
            }
            for i in 0..<columnCount {
                if i > 0 { frontHeights[i - 1] += leftDelta[i] * 0.16 }
                if i < columnCount - 1 { frontHeights[i + 1] += rightDelta[i] * 0.16 }
            }
        }

        let minLiquidFloor: Float = pourT != nil ? 0.002 : floorClamp
        let minBackFloor: Float = pourT != nil ? 0.002 : (floorClamp - 0.01)
        let pressedLiquidFloor: Float = 0.082
        let pressedBackFloor: Float = 0.078
        for i in 0..<columnCount {
            var localMinFront = minLiquidFloor
            var localMinBack = minBackFloor
            let m = pressMasks[i]
            if m > 0 {
                frontHeights[i] = frontHeights[i] * (1.0 - m) + pressedLiquidFloor * m
                backHeights[i] = backHeights[i] * (1.0 - m) + pressedBackFloor * m
                frontVel[i] *= (1.0 - m)
                backVel[i] *= (1.0 - m)
                localMinFront = minLiquidFloor * (1.0 - m) + pressedLiquidFloor * m
                localMinBack = minBackFloor * (1.0 - m) + pressedBackFloor * m
            }
            if waterFilled { continue }
            if frontHeights[i] >= maxCap {
                frontHeights[i] = maxCap
                if frontVel[i] > 0 { frontVel[i] = 0 }
            } else if frontHeights[i] < localMinFront {
                frontHeights[i] = localMinFront
                if frontVel[i] < 0 { frontVel[i] = 0 }
            }
            if backHeights[i] >= maxCap {
                backHeights[i] = maxCap
                if backVel[i] > 0 { backVel[i] = 0 }
            } else if backHeights[i] < localMinBack {
                backHeights[i] = localMinBack
                if backVel[i] < 0 { backVel[i] = 0 }
            }
        }

        if waterFilled {
            balanceWater(&frontHeights, velocity: &frontVel, level: baseLevel,
                         floor: pressedLiquidFloor, ceiling: maxCap)
            balanceWater(&backHeights, velocity: &backVel, level: baseLevel * 0.92,
                         floor: pressedBackFloor, ceiling: maxCap, front: frontHeights)
        }

        if isHoney {
            if let pt = pourT, pt > 0.12 && pt < 0.80 && particles.count < 140 && nextRandom() < 0.45 {
                let streamX: Float = 0.088
                let surfY = frontHeights[Int(streamX * Float(columnCount - 1))]
                let life = 0.55 + nextRandom() * 0.85
                particles.append(WaterParticle(
                    x: streamX + (nextRandom() - 0.5) * 0.014,
                    y: max(0.02, surfY - nextRandom() * 0.08),
                    vx: (nextRandom() - 0.40) * 0.07,
                    vy: 0.04 + nextRandom() * 0.08,
                    radius: 1.2 + nextRandom() * 1.1,
                    life: life, maxLife: life, isBubble: true
                ))
            }
            for i in 1..<(columnCount - 1) {
                let slope = abs(frontHeights[i + 1] - frontHeights[i - 1])
                let sheenTarget = audio.isSilent ? 0 : min(1.0, (frontHeights[i] * 0.7 + slope * 6.0) * 0.85)
                foam[i] += (sheenTarget - foam[i]) * 0.15
            }
            foam[0] = foam[1] * 0.6
            foam[columnCount - 1] = foam[columnCount - 2] * 0.6
        } else {
            // A compact, mostly vertical burst per new attack, independent of render FPS.
            let limit = max(0, min(360, partCfg.maxCount))
            let density = max(0, min(1, Float(partCfg.spawnProbability)))
            for i in 0..<columnCount where splashStrength[i] > 0 && pressMasks[i] < 0.25 {
                if particles.count >= limit { break }
                let hit = splashStrength[i]
                let u = Float(i) / Float(columnCount - 1)
                let h = frontHeights[i]
                let count = min(limit - particles.count, Int((hit * density * 24).rounded()))
                for j in 0..<count {
                    let bubble = j >= 2 && nextRandom() < Float(partCfg.bubbleRatio)
                    let life = bubble ? 0.40 + nextRandom() * 0.32 : 0.24 + nextRandom() * 0.20
                    let rMin = Float(bubble ? partCfg.bubbleRadiusMin : partCfg.sprayRadiusMin)
                    let rMax = Float(bubble ? partCfg.bubbleRadiusMax : partCfg.sprayRadiusMax)
                    particles.append(WaterParticle(
                        x: u + (nextRandom() - 0.5) * 0.018,
                        y: bubble ? max(0.02, h - 0.04 - nextRandom() * 0.12) : h + 0.015,
                        vx: (nextRandom() - 0.5) * 0.09,
                        vy: bubble ? 0.08 + nextRandom() * 0.12 : 0.55 + hit * (0.45 + nextRandom() * 0.72),
                        radius: rMin + nextRandom() * max(0, rMax - rMin),
                        life: life, maxLife: life, isBubble: bubble
                    ))
                }
            }
        }

        if isHoney && !audio.isSilent && particles.count < 62 {
            for _ in 0..<3 where particles.count < 62 {
                let col = 2 + Int(nextRandom() * Float(columnCount - 4))
                let h = frontHeights[col]
                let motion = abs(frontVel[col]) * 18.0 + abs(frontHeights[col + 1] - frontHeights[col - 1]) * 5.0
                guard h > 0.14 && motion > 0.04 else { continue }
                let u = Float(col) / Float(columnCount - 1)
                if nextRandom() < min(0.55, 0.18 + motion * 0.35) {
                    let life: Float = 2.0 + nextRandom() * 2.4
                    let isHero = nextRandom() > 0.55
                    particles.append(WaterParticle(
                        x: u + (nextRandom() - 0.5) * 0.018,
                        y: 0.05 + nextRandom() * max(0.08, min(0.38, h * 0.52)),
                        vx: (nextRandom() - 0.5) * 0.010,
                        vy: 0.022 + nextRandom() * 0.038,
                        radius: isHero ? (2.3 + nextRandom() * 1.0) : (1.5 + nextRandom() * 0.8),
                        life: life,
                        maxLife: life,
                        isBubble: true
                    ))
                }
            }
        }

        var idx = particles.count - 1
        while idx >= 0 {
            var p = particles[idx]
            p.life -= clampedDT
            if p.life <= 0 {
                particles.remove(at: idx)
                idx -= 1
                continue
            }

            if p.isBubble {
                let col = max(1, min(columnCount - 2, Int(p.x * Float(columnCount - 1))))
                let localH = frontHeights[col]
                if isHoney {
                    let localSlope = frontHeights[col + 1] - frontHeights[col - 1]
                    p.vx = p.vx * pow(0.92, dtScale) - localSlope * 0.35 * clampedDT
                    p.x += p.vx * clampedDT
                    p.y += p.vy * clampedDT + frontVel[col] * clampedDT * 2.8
                    if p.y >= localH - 0.025 {
                        p.y = localH - 0.025
                        p.life = min(p.life, 0.16)
                        foam[col] = min(1.0, foam[col] + 0.06)
                    }
                } else {
                    p.vx *= pow(0.94, dtScale)
                    p.x += p.vx * clampedDT
                    p.y += p.vy * clampedDT
                    let maxY = localH - 0.02
                    if p.y > maxY {
                        p.y = maxY
                        p.life *= 0.85
                    }
                }
            } else {
                p.vy -= Float(partCfg.sprayGravity) * clampedDT
                p.vx *= pow(0.97, dtScale)
                p.x += p.vx * clampedDT
                p.y += p.vy * clampedDT

                let col = max(0, min(columnCount - 1, Int(p.x * Float(columnCount - 1))))
                // Keep the initial spray above its rapidly rising source until it separates.
                if p.maxLife - p.life < 0.065 {
                    p.y = max(p.y, frontHeights[col] + 0.012)
                }
                let sprayCeiling = min(0.985, maxCap + 0.24)
                if p.y >= sprayCeiling {
                    p.y = sprayCeiling
                    if p.vy > 0 { p.vy = -p.vy * 0.15 }
                }
                if p.y < frontHeights[col] - 0.01 && p.vy < 0 {
                    particles.remove(at: idx)
                    idx -= 1
                    continue
                }
            }

            if p.x < 0.005 || p.x > 0.995 || p.y < 0.02 {
                particles.remove(at: idx)
            } else {
                particles[idx] = p
            }
            idx -= 1
        }
    }
}
