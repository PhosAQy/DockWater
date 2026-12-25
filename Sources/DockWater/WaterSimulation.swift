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

final class WaterSimulation {
    let columnCount = 200
    private(set) var frontHeights: [Float]
    private(set) var backHeights: [Float]
    private(set) var foam: [Float]
    private(set) var particles: [WaterParticle] = []
    private(set) var sandGrains: [SandGrain] = []

    private var frontVel: [Float]
    private var backVel: [Float]
    private var leftDelta: [Float]
    private var rightDelta: [Float]
    private var sandBins = [Float](repeating: 0, count: 200)
    private var prevSandEnergy = [Float](repeating: 0, count: 200)
    private var smoothCentroid: Float = 0.35
    private var shimmerPhase: Float = 0
    private var rngState: UInt64 = 0x9E3779B97F4A7C15
    private let maxParticles = 160
    private let maxSandAirborne = 360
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

    private struct SpectrumProfile {
        let levels: [Float]     // columnCount left->right (bass -> mid -> treble) with strong pitch contrast
        let energy: Float       // merged stereo RMS energy
        let hold: Float         // merged stereo slow hold
        let agitation: Float    // merged spectral flux + high energy
        let centroid: Float     // smoothed pitch center of mass (0.06 ... 0.94)
    }

    private func computeSpectrumProfile(audio: AudioSnapshot, peakExp: Float, dtScale: Float) -> SpectrumProfile {
        let count = columnCount
        let energy = max(audio.energyL, audio.energyR) * 0.55 + (audio.energyL + audio.energyR) * 0.225
        let hold = max(audio.holdL, audio.holdR) * 0.55 + (audio.holdL + audio.holdR) * 0.225
        let agitation = max(audio.agitationL, audio.agitationR) * 0.55 + (audio.agitationL + audio.agitationR) * 0.225

        let bandCount = min(audio.bandsL.count, audio.bandsR.count)
        guard !audio.isSilent && bandCount > 1 else {
            return SpectrumProfile(
                levels: [Float](repeating: 0, count: count),
                energy: energy,
                hold: hold,
                agitation: agitation,
                centroid: smoothCentroid
            )
        }

        var mergedCols = [Float](repeating: 0, count: count)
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

            func sample(_ bands: [Float]) -> Float {
                let c = bands[idx0] * (1 - frac) + bands[idx1] * frac
                return bands[prevIdx] * 0.08 + c * 0.84 + bands[nextIdx] * 0.08
            }

            let vL = sample(audio.bandsL)
            let vR = sample(audio.bandsR)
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
        var out = [Float](repeating: 0, count: count)
        for i in 0..<count {
            let u = Float(i) / Float(count - 1)
            let m = mergedCols[i]
            let rel = max(0, min(1.0, (m - floorCut) / denom))
            let contrast = m * 0.22 + pow(rel, 1.85) * maxVal * 0.78
            // Narrower centroid swell preserves simultaneous distinct peaks across the spectrum.
            let dist = (u - smoothCentroid) / 0.17
            let centSwell = exp(-dist * dist) * maxVal
            let combined = contrast * 0.86 + centSwell * 0.14
            out[i] = pow(max(0, min(1.0, combined)), peakExp)
        }
        return SpectrumProfile(levels: out, energy: energy, hold: hold, agitation: agitation, centroid: smoothCentroid)
    }

    func step(audio: AudioSnapshot, settings: SettingsStore, config: VisualConfig, style: VisualStyle, dt: Float) {
        if style != lastStyle {
            lastStyle = style
            particles.removeAll(keepingCapacity: true)
            for i in 0..<columnCount { foam[i] *= 0.25 }
            if style == .dune {
                initSandBed()
            }
        }

        let clampedDT = min(0.033, max(0.001, dt))
        let dtScale = clampedDT * 60.0
        shimmerPhase += clampedDT

        let targetVis: Float = (!settings.autoFadeWhenSilent || !audio.isSilent) ? 1.0 : 0.0
        let visRate: Float
        switch style {
        case .ocean: visRate = targetVis > visibility ? 0.14 : 0.032
        case .honey: visRate = targetVis > visibility ? 0.11 : 0.025
        case .dune:  visRate = targetVis > visibility ? 0.14 : 0.028
        }
        visibility += (targetVis - visibility) * min(1.0, visRate * dtScale)

        if style == .dune {
            stepSolidSand(audio: audio, maxCap: max(0.45, min(0.86, Float(config.physics.maxHeight) + 0.10)), dt: clampedDT, dtScale: dtScale)
            return
        }

        stepLiquid(audio: audio, settings: settings, config: config, isHoney: style == .honey, dt: clampedDT, dtScale: dtScale)
    }

    // MARK: - Solid Granular Sand (Heightfield Dune Pile + Angle of Repose + Airborne Spray)

    private func stepSolidSand(audio: AudioSnapshot, maxCap: Float, dt: Float, dtScale: Float) {
        let count = columnCount
        if sandBins.count != count {
            initSandBed()
        }

        // 1. Acoustic mounding & dry-sand settling on the solid bottom-anchored pile.
        let profile = computeSpectrumProfile(audio: audio, peakExp: 0.96, dtScale: dtScale)
        var colLevel = [Float](repeating: 0, count: count)
        var colKick = [Float](repeating: 0, count: count)
        let riseRate = min(1.0, 0.26 * dtScale)
        let fallRate = min(1.0, 0.082 * dtScale)

        for i in 0..<count {
            let u = Float(i) / Float(count - 1)
            let lvl = audio.isSilent ? 0 : min(1.0, profile.levels[i])
            colLevel[i] = lvl
            let kick = audio.isSilent ? 0 : max(0, lvl - prevSandEnergy[i])
            colKick[i] = kick
            prevSandEnergy[i] += (lvl - prevSandEnergy[i]) * (lvl > prevSandEnergy[i] ? 0.54 : 0.20)

            let rest = restingSandHeight(u: u)
            let target = min(maxCap, rest + lvl * 0.48)
            let rate = target > sandBins[i] ? riseRate : fallRate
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

        for i in 0..<count {
            sandBins[i] = max(0.105, min(maxCap, sandBins[i]))
        }

        // 3. Eject real dry-sand grains straight off the visible sand pile surface on beats/energy.
        if !audio.isSilent && sandGrains.count < maxSandAirborne {
            let spawnAttempts = 30
            for _ in 0..<spawnAttempts where sandGrains.count < maxSandAirborne {
                let col = 1 + Int(nextRandom() * Float(count - 2))
                let lvl = colLevel[col]
                let kick = colKick[col]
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

    // MARK: - Fluids (Ocean Wave & Golden Honey)

    private func stepLiquid(audio: AudioSnapshot, settings: SettingsStore, config: VisualConfig, isHoney: Bool, dt clampedDT: Float, dtScale: Float) {
        let smooth = Float(settings.smoothness)
        let freqW = Float(settings.freqWeight)
        let phys = config.physics
        let foamCfg = config.foam
        let partCfg = config.particles

        let stiffness: Float = isHoney ? 0.082 : (Float(phys.stiffnessBase) - smooth * 0.042)
        let damping: Float = isHoney ? 0.115 : (Float(phys.dampingBase) + smooth * 0.048)
        let spread: Float = isHoney ? 0.072 : max(0.02, min(0.055, Float(phys.spreadBase) * 0.38 - smooth * 0.020))
        let baseLevel: Float = isHoney
            ? (audio.isSilent ? 0.095 : 0.135)
            : (audio.isSilent ? max(0.09, Float(phys.baseLevelSilent)) : max(0.13, Float(phys.baseLevelActive)))
        let floorClamp: Float = audio.isSilent ? 0.08 : 0.115
        let maxCap: Float = max(0.35, min(1.0, Float(phys.maxHeight)))
        let ceilStart: Float = max(0.20, min(maxCap - 0.08, Float(phys.softCeilingStart) + 0.06))
        let ceilSpan: Float = max(0.05, maxCap - ceilStart)
        let peakExp: Float = isHoney ? 0.94 : max(0.5, Float(phys.peakExponent))
        let agGain = Float(phys.agitationGain)
        let agSpeed = Float(phys.agitationSpeed)
        let profile = computeSpectrumProfile(audio: audio, peakExp: peakExp, dtScale: dtScale)
        let localAgitation = profile.agitation

        for i in 0..<columnCount {
            let u = Float(i) / Float(columnCount - 1)
            let sharpBand = profile.levels[i]
            // Pure frequency-driven lift so inactive far edges stay calm and active bands pop unmistakably.
            let freqLift = sharpBand * (isHoney ? 0.56 : 0.61) * max(0.65, freqW)
            let localDrive = audio.isSilent ? 0 : (0.04 + 0.96 * sharpBand)

            // Cohesive left-to-right traveling ocean swell + localized crest chop.
            let rollSwell = audio.isSilent ? 0 : sin(u * 10.5 - shimmerPhase * 3.2 * agSpeed) * 0.036 * localDrive
            let p1 = sin(u * Float(phys.chopFreq1) - shimmerPhase * 7.8 * agSpeed)
            let p2 = sin(u * Float(phys.chopFreq2) - shimmerPhase * 11.8 * agSpeed)
            let p3 = sin(u * 37.0 - shimmerPhase * 15.6 * agSpeed + Float(i) * 0.07)
            let boilRaw = (pow(max(0, 0.5 + 0.5 * p1), 2.1) - 0.32) * 0.65
                + p2 * 0.38
                + p3 * 0.30
            let agitationWave = audio.isSilent ? 0 : boilRaw * agGain * (0.28 + 0.92 * localAgitation) * localDrive

            let chop1 = audio.isSilent ? 0 : pow(max(0, 0.5 + 0.5 * sin(u * Float(phys.chopFreq1) - shimmerPhase * 6.2)), 2.2) * Float(phys.chopAmplitude1) * localDrive
            let chop2 = audio.isSilent ? 0 : sin(u * Float(phys.chopFreq2) - shimmerPhase * 9.8) * Float(phys.chopAmplitude2) * localDrive

            let combined: Float
            if isHoney {
                let viscousRipple = audio.isSilent ? 0 : sin(u * 16.0 - shimmerPhase * 2.4) * 0.026 * localDrive
                combined = baseLevel
                    + freqLift
                    + viscousRipple
            } else {
                combined = baseLevel
                    + freqLift
                    + rollSwell
                    + agitationWave
                    + chop1 + chop2
            }

            let targetFront: Float
            if combined <= ceilStart {
                targetFront = max(floorClamp, combined)
            } else {
                let excess = combined - ceilStart
                targetFront = ceilStart + ceilSpan * tanh(excess / ceilSpan)
            }
            let pull: Float = isHoney ? 0.165 : (0.36 - smooth * 0.14)
            let fForce = (targetFront - frontHeights[i]) * pull
                + (baseLevel - frontHeights[i]) * stiffness * 0.14
            frontVel[i] += fForce * dtScale
            frontVel[i] *= pow(1.0 - damping, dtScale)

            let backWave = sin(u * (isHoney ? 13.0 : 22.0) - shimmerPhase * (isHoney ? 1.55 : 4.2 * agSpeed))
                * (isHoney ? (0.018 + 0.022 * localDrive) : (0.020 + 0.044 * localDrive))
            let rawBack = baseLevel * 0.92 + (targetFront - baseLevel) * 0.68 + backWave
            let backTarget: Float
            if rawBack <= ceilStart {
                backTarget = max(floorClamp - 0.01, rawBack)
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

        for i in 0..<columnCount {
            if frontHeights[i] >= maxCap {
                frontHeights[i] = maxCap
                if frontVel[i] > 0 { frontVel[i] = 0 }
            } else if frontHeights[i] < floorClamp {
                frontHeights[i] = floorClamp
                if frontVel[i] < 0 { frontVel[i] = 0 }
            }
            if backHeights[i] >= maxCap {
                backHeights[i] = maxCap
                if backVel[i] > 0 { backVel[i] = 0 }
            } else if backHeights[i] < (floorClamp - 0.01) {
                backHeights[i] = floorClamp - 0.01
                if backVel[i] < 0 { backVel[i] = 0 }
            }
        }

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
                let sheenTarget = audio.isSilent ? 0 : min(1.0, (h * 0.7 + slope * 6.0) * 0.85)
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
                        particles.append(WaterParticle(
                            x: u + (nextRandom() - 0.5) * 0.008,
                            y: isBubble ? max(0.05, h - 0.04 - nextRandom() * 0.16) : min(maxCap - 0.01, h + 0.01),
                            vx: (-sideSlope * 0.65) + (nextRandom() - 0.5) * 0.065,
                            vy: isBubble ? (0.05 + nextRandom() * 0.14) : (0.34 + nextRandom() * 0.66 * min(1.4, breakStrength)),
                            radius: isBubble ? (bMin + nextRandom() * bSpan) : (sMin + nextRandom() * sSpan),
                            life: life,
                            maxLife: life,
                            isBubble: isBubble
                        ))
                    }
                }
            }
        }
        foam[0] = foam[1] * 0.6
        foam[columnCount - 1] = foam[columnCount - 2] * 0.6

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

                let sprayCeiling = min(0.985, maxCap + 0.09)
                if p.y >= sprayCeiling {
                    p.y = sprayCeiling
                    if p.vy > 0 { p.vy = -p.vy * 0.15 }
                }
                let col = max(0, min(columnCount - 1, Int(p.x * Float(columnCount - 1))))
                if p.y < frontHeights[col] - 0.01 && p.vy < 0 {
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
