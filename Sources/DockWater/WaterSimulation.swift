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

final class WaterSimulation {
    let columnCount = 200
    private(set) var frontHeights: [Float]
    private(set) var backHeights: [Float]
    private(set) var foam: [Float]
    private(set) var particles: [WaterParticle] = []

    private var frontVel: [Float]
    private var backVel: [Float]
    private var leftDelta: [Float]
    private var rightDelta: [Float]
    private var shimmerPhase: Float = 0
    private var rngState: UInt64 = 0x9E3779B97F4A7C15
    private let maxParticles = 160

    private var lastStyle: VisualStyle = .ocean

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
        particles.reserveCapacity(maxParticles)
    }

    private func nextRandom() -> Float {
        // Fast deterministic xorshift64* (zero allocation).
        var x = rngState
        x ^= x >> 12
        x ^= x << 25
        x ^= x >> 27
        rngState = x
        let v = x &* 0x2545F4914F6CDD1D
        return Float((v >> 40) & 0xFFFFFF) / Float(0x1000000)
    }

    func step(audio: AudioSnapshot, settings: SettingsStore, config: VisualConfig, style: VisualStyle, dt: Float) {
        if style != lastStyle {
            lastStyle = style
            particles.removeAll(keepingCapacity: true)
            for i in 0..<columnCount { foam[i] *= 0.25 }
        }
        let isHoney = (style == .honey)
        let clampedDT = min(0.033, max(0.001, dt))
        let dtScale = clampedDT * 60.0
        shimmerPhase += clampedDT

        let smooth = Float(settings.smoothness)
        let stereoW = Float(settings.stereoWeight)
        let freqW = Float(settings.freqWeight)
        let phys = config.physics
        let foamCfg = config.foam
        let partCfg = config.particles

        let targetVis: Float = (!settings.autoFadeWhenSilent || !audio.isSilent) ? 1.0 : 0.0
        let visRate: Float = targetVis > visibility ? (isHoney ? 0.11 : 0.14) : (isHoney ? 0.025 : 0.032)
        visibility += (targetVis - visibility) * min(1.0, visRate * dtScale)

        // Ocean is crisp & splashing; Honey is bright, flowing, gently viscous, and bubbly.
        let stiffness: Float = isHoney ? 0.082 : (Float(phys.stiffnessBase) - smooth * 0.042)
        let damping: Float = isHoney ? 0.115 : (Float(phys.dampingBase) + smooth * 0.048)
        let spread: Float = isHoney ? 0.17 : max(0.02, Float(phys.spreadBase) - smooth * 0.055)

        let baseLevel: Float = isHoney
            ? (audio.isSilent ? 0.07 : 0.14)
            : (audio.isSilent ? Float(phys.baseLevelSilent) : Float(phys.baseLevelActive))
        let maxCap: Float = max(0.35, min(1.0, Float(phys.maxHeight)))
        let ceilStart: Float = max(0.20, min(maxCap - 0.08, Float(phys.softCeilingStart)))
        let ceilSpan: Float = max(0.05, maxCap - ceilStart)
        let peakExp: Float = isHoney ? 0.92 : max(0.5, Float(phys.peakExponent))
        let bandCount = min(audio.bandsL.count, audio.bandsR.count)

        // Smooth stereo tilt balance (-1 = strongly left, +1 = strongly right)
        let energySum = audio.energyL + audio.energyR
        let stereoTilt: Float = energySum > 0.008 ? (audio.energyR - audio.energyL) / max(energySum, 0.05) : 0
        let stereoStrength = Float(phys.stereoBalanceStrength)
        let agGain = Float(phys.agitationGain)
        let agSpeed = Float(phys.agitationSpeed)
        let holdW = Float(phys.holdWeight)

        for i in 0..<columnCount {
            let u = Float(i) / Float(columnCount - 1)
            let sideBias = (u * 2.0 - 1.0) // -1 left ... 0 center ... +1 right
            let d = abs(sideBias)          // 0 center (low freq) -> 1 outer edges (high freq)

            // 1. Directional L/R side dominance so pure L/R panning unmistakably whips the wave side to side.
            let localEnergy = audio.energyL * (1.0 - u) + audio.energyR * u
            let localHold = audio.holdL * (1.0 - u) + audio.holdR * u
            let localAgitation = audio.agitationL * (1.0 - u) + audio.agitationR * u
            let panMaskRaw = 1.0 + stereoTilt * sideBias * 1.45 * stereoStrength * stereoW
            let panMask = max(0.14, min(1.55, panMaskRaw))
            let stereoLift = (localEnergy * 0.62 + localHold * 0.38) * Float(phys.stereoGain) * stereoW * panMask

            // 2. Center = low frequency, Left = L channel mid/highs, Right = R channel mid/highs.
            var freqLift: Float = 0
            if bandCount > 1 {
                let pos = d * Float(bandCount - 1)
                let idx0 = max(0, min(bandCount - 1, Int(pos)))
                let idx1 = max(0, min(bandCount - 1, idx0 + 1))
                let frac = pos - Float(idx0)
                let prevIdx = max(0, idx0 - 1)
                let nextIdx = min(bandCount - 1, idx1 + 1)

                func sample(_ bands: [Float]) -> Float {
                    let c = bands[idx0] * (1 - frac) + bands[idx1] * frac
                    return bands[prevIdx] * 0.14 + c * 0.72 + bands[nextIdx] * 0.14
                }

                let valL = sample(audio.bandsL)
                let valR = sample(audio.bandsR)
                let centerBlend = min(1.0, d / 0.16)
                let sideWeight = sideBias < 0 ? (0.5 - 0.5 * centerBlend) : (0.5 + 0.5 * centerBlend)
                let sharpBand = valL * (1.0 - sideWeight) + valR * sideWeight
                freqLift = pow(max(0, sharpBand), peakExp) * Float(phys.freqGain) * freqW * (0.45 + 0.55 * panMask)
            }

            // 3. Held macro level + vigorous multi-harmonic boiling surface agitation
            //    When music is fast/intense, macro level holds while surface churns fiercely instead of flattening.
            let heldLevel = localHold * holdW * 0.42 * (0.55 + 0.45 * panMask)
            let p1 = sin(u * Float(phys.chopFreq1) - shimmerPhase * 7.8 * agSpeed)
            let p2 = sin(u * Float(phys.chopFreq2) + shimmerPhase * 12.4 * agSpeed)
            let p3 = sin(u * 37.0 - shimmerPhase * 15.6 * agSpeed + Float(i) * 0.07)
            let boilRaw = (pow(max(0, 0.5 + 0.5 * p1), 2.1) - 0.32) * 0.65
                + p2 * 0.40
                + p3 * 0.32
            let agitationWave = audio.isSilent ? 0 : boilRaw * agGain * (0.25 + 0.95 * localAgitation) * (0.35 + 0.65 * panMask)

            // Fine capillary texture layered on top
            let chop1 = audio.isSilent ? 0 : pow(max(0, 0.5 + 0.5 * sin(u * Float(phys.chopFreq1) - shimmerPhase * 6.2)), 2.2) * Float(phys.chopAmplitude1) * max(localEnergy, localAgitation)
            let chop2 = audio.isSilent ? 0 : sin(u * Float(phys.chopFreq2) + shimmerPhase * 9.8) * Float(phys.chopAmplitude2) * max(localEnergy, localAgitation)

            let combined: Float
            if isHoney {
                // Smooth golden flowing honey: rounded crests, responsive rhythm, gentle sheen ripple.
                let viscousRipple = audio.isSilent ? 0 : sin(u * 18.0 - shimmerPhase * 2.4) * 0.028 * max(localHold, localEnergy * 0.9)
                combined = baseLevel
                    + heldLevel * 1.05
                    + stereoLift * 1.05
                    + freqLift * 0.92
                    + viscousRipple
            } else {
                combined = baseLevel
                    + heldLevel
                    + stereoLift
                    + freqLift
                    + agitationWave
                    + chop1 + chop2
            }

            // Smooth soft-ceiling so loud peaks hover cleanly below maxCap
            let targetFront: Float
            if combined <= ceilStart {
                targetFront = max(0.05, combined)
            } else {
                let excess = combined - ceilStart
                targetFront = ceilStart + ceilSpan * tanh(excess / ceilSpan)
            }
            let pull: Float = isHoney ? 0.155 : (0.36 - smooth * 0.14)
            let fForce = (targetFront - frontHeights[i]) * pull
                + (baseLevel - frontHeights[i]) * stiffness * 0.14
            frontVel[i] += fForce * dtScale
            frontVel[i] *= pow(1.0 - damping, dtScale)

            // Deeper counter-moving back swell for layered depth.
            let backWave = sin(u * (isHoney ? 13.0 : 26.0) + shimmerPhase * (isHoney ? 1.55 : 4.6 * agSpeed))
                * (isHoney ? (0.026 + 0.024 * localHold) : (0.036 + 0.048 * localAgitation))
            let rawBack = baseLevel * 0.90 + (targetFront - baseLevel) * 0.68 + backWave
            let backTarget: Float
            if rawBack <= ceilStart {
                backTarget = max(0.04, rawBack)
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

        // Physical lid: strictly [0.04, maxCap] so water & crest never crowd the Liquid Glass top rim.
        for i in 0..<columnCount {
            if frontHeights[i] >= maxCap {
                frontHeights[i] = maxCap
                if frontVel[i] > 0 { frontVel[i] = 0 }
            } else if frontHeights[i] < 0.04 {
                frontHeights[i] = 0.04
                if frontVel[i] < 0 { frontVel[i] = 0 }
            }

            if backHeights[i] >= maxCap {
                backHeights[i] = maxCap
                if backVel[i] > 0 { backVel[i] = 0 }
            } else if backHeights[i] < 0.04 {
                backHeights[i] = 0.04
                if backVel[i] < 0 { backVel[i] = 0 }
            }
        }

        // Generate crest foam from local sharpness (curvature) + upward surge velocity,
        // and spawn fine arcing spray droplets & submerged froth bubbles at steep breaking peaks.
        let foamDecay = pow(max(0.7, min(0.995, Float(foamCfg.decayPerFrame))), dtScale)
        let foamAgBoost = Float(foamCfg.agitationBoost)
        let effectiveMaxParticles = max(0, min(360, partCfg.maxCount))
        for i in 1..<(columnCount - 1) {
            let u = Float(i) / Float(columnCount - 1)
            let localAgitation = audio.agitationL * (1.0 - u) + audio.agitationR * u
            let h = frontHeights[i]
            let prevH = frontHeights[i - 1]
            let nextH = frontHeights[i + 1]
            let sharpness = max(0, h - 0.5 * (prevH + nextH))
            let slope = abs(nextH - prevH)
            let rise = max(0, frontVel[i])

            if isHoney {
                // Honey stores glossy rim sheen proportional to swell height & gentle motion.
                let sheenTarget = audio.isSilent ? 0 : min(1.0, (h * 0.7 + abs(nextH - prevH) * 6.0) * 0.85)
                foam[i] += (sheenTarget - foam[i]) * 0.15
            } else {
                let generated = audio.isSilent ? 0 : (
                    sharpness * Float(foamCfg.sharpnessWeight) +
                    slope * Float(foamCfg.slopeWeight) +
                    rise * Float(foamCfg.riseWeight) +
                    localAgitation * foamAgBoost
                )
                let heightBoost: Float = h > 0.24 ? min(1.0, (h - 0.16) * 1.45) : 0.45
                let targetFoam = min(1.0, generated * heightBoost)

                if targetFoam > foam[i] {
                    foam[i] += (targetFoam - foam[i]) * 0.55
                } else {
                    foam[i] *= foamDecay
                }

                if !audio.isSilent && particles.count < effectiveMaxParticles {
                    let breakStrength = sharpness * Float(foamCfg.sharpnessWeight) + rise * Float(foamCfg.riseWeight) + localAgitation * foamAgBoost * 0.65
                    if breakStrength > Float(partCfg.breakThreshold) && h > 0.20 && h < (maxCap - 0.02) && nextRandom() < min(Float(partCfg.spawnProbability), breakStrength * 0.28) {
                        let isBubble = nextRandom() < Float(partCfg.bubbleRatio)
                        let sideSlope = nextH - prevH
                        let life: Float = isBubble ? (0.45 + nextRandom() * 0.70) : (0.28 + nextRandom() * 0.46)
                        let sMin = Float(partCfg.sprayRadiusMin)
                        let sSpan = max(0.1, Float(partCfg.sprayRadiusMax) - sMin)
                        let bMin = Float(partCfg.bubbleRadiusMin)
                        let bSpan = max(0.1, Float(partCfg.bubbleRadiusMax) - bMin)
                        let p = WaterParticle(
                            x: u + (nextRandom() - 0.5) * 0.008,
                            y: isBubble ? max(0.05, h - 0.04 - nextRandom() * 0.16) : min(maxCap - 0.01, h + 0.01),
                            vx: (-sideSlope * 0.65) + (nextRandom() - 0.5) * 0.065,
                            vy: isBubble ? (0.05 + nextRandom() * 0.14) : (0.34 + nextRandom() * 0.66 * min(1.4, breakStrength)),
                            radius: isBubble ? (bMin + nextRandom() * bSpan) : (sMin + nextRandom() * sSpan),
                            life: life,
                            maxLife: life,
                            isBubble: isBubble
                        )
                        particles.append(p)
                    }
                }
            }
        }
        foam[0] = foam[1] * 0.6
        foam[columnCount - 1] = foam[columnCount - 2] * 0.6

        // Spawn honey bubbles from the bottom/core of actively moving swells, evenly across the whole Dock.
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
                    let p = WaterParticle(
                        x: u + (nextRandom() - 0.5) * 0.018,
                        // Born near the deep lower body of moving swells so they visibly travel with the honey.
                        y: 0.05 + nextRandom() * max(0.08, min(0.38, h * 0.52)),
                        vx: (nextRandom() - 0.5) * 0.010,
                        vy: 0.022 + nextRandom() * 0.038,
                        radius: isHero ? (2.3 + nextRandom() * 1.0) : (1.5 + nextRandom() * 0.8),
                        life: life,
                        maxLife: life,
                        isBubble: true
                    )
                    particles.append(p)
                }
            }
        }

        // Step active spray droplets and submerged bubbles (strictly clamped inside [0.02, 0.99]).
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
                    // Advect bubbles WITH the flowing honey: vertical surge + horizontal slope drift.
                    let localSlope = frontHeights[col + 1] - frontHeights[col - 1]
                    p.vx = p.vx * pow(0.92, dtScale) - localSlope * 0.35 * clampedDT
                    p.x += p.vx * clampedDT
                    p.y += p.vy * clampedDT + frontVel[col] * clampedDT * 2.8
                    // Pop softly right at the honey meniscus surface.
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
                // Sea spray arcs gently under gravity inside the glass Dock height.
                p.vy -= Float(partCfg.sprayGravity) * clampedDT
                p.vx *= pow(0.97, dtScale)
                p.x += p.vx * clampedDT
                p.y += p.vy * clampedDT

                let sprayCeiling = min(0.985, maxCap + 0.09)
                if p.y >= sprayCeiling {
                    p.y = sprayCeiling
                    if p.vy > 0 { p.vy = -p.vy * 0.15 }
                }
                let col = max(0, min(columnCount - 1, Int(p.x * Float(columnCount - 1))))
                if p.y < frontHeights[col] - 0.01 && p.vy < 0 {
                    // Splash back into the wave
                    foam[col] = min(1.0, foam[col] + 0.18)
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
