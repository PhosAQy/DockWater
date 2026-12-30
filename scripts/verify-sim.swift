import Foundation

@main
enum VerifySim {
    static func silentSnap() -> AudioSnapshot {
        AudioSnapshot(
            energyL: 0, energyR: 0, holdL: 0, holdR: 0,
            agitationL: 0, agitationR: 0, peak: 0, rawRMS: 0,
            bandsL: [Float](repeating: 0, count: 96),
            bandsR: [Float](repeating: 0, count: 96),
            isSilent: true
        )
    }

    static func loudSnap(bassOnly: Bool = false) -> AudioSnapshot {
        var b = [Float](repeating: 0, count: 96)
        if bassOnly {
            for i in 0..<10 { b[i] = 0.88 - Float(i) * 0.05 }
        } else {
            for i in 0..<96 {
                let u = Float(i) / 95.0
                b[i] = 0.25 + 0.60 * exp(-pow((u - 0.45) / 0.25, 2))
            }
        }
        return AudioSnapshot(
            energyL: 0.68, energyR: 0.68, holdL: 0.65, holdR: 0.65,
            agitationL: 0.50, agitationR: 0.50, peak: 0.88, rawRMS: 0.58,
            bandsL: b, bandsR: b, isSilent: false
        )
    }

    static func assert(_ cond: Bool, _ msg: String) {
        if !cond {
            fputs("FAIL: \(msg)\n", stderr)
            exit(1)
        }
    }

    // Integrate the line segments used by DockWaterView, including both end caps.
    static func waterArea(_ heights: [Float]) -> Double {
        var sum = 0.0
        for i in 1..<heights.count {
            sum += (Double(heights[i - 1]) + Double(heights[i])) * 0.5
        }
        return sum / Double(heights.count - 1)
    }

    static func verifyWater(_ style: VisualStyle, config: VisualConfig, fps: Int) {
        let settings = SettingsStore.shared
        let sim = WaterSimulation()
        let dt = 1 / Float(fps)
        let level = config.physics.waterLevel ?? 0.27
        let quiet = silentSnap(), full = loudSnap(), bass = loudSnap(bassOnly: true)
        var maxError = 0.0
        var peak: Float = 0
        var trough: Float = 1
        sim.triggerPourIn(style: style)
        for frame in 0..<(fps * 13) {
            let t = Float(frame) * dt
            if frame == fps * 4 { sim.triggerTrackChangeSwell() }
            let pointer = PointerInteraction(active: t >= 5 && t < 7, u: (t - 5) / 2,
                                             proximity: 1, halfWidthU: 0.08)
            let audio = t >= 8 ? quiet : (t >= 3 && frame % fps < fps / 5 ? bass : full)
            sim.step(audio: audio, settings: settings, config: config, style: style, pointer: pointer, dt: dt)
            if frame == fps / 2 {
                assert(sim.frontHeights.last! < 0.01, "Water reached the far end before the pour")
            }
            if t < 1.8 { continue }
            let front = sim.frontHeights, back = sim.backHeights
            maxError = max(maxError, abs(waterArea(front) - level), abs(waterArea(back) - level * 0.92))
            assert(maxError < 0.00001, "\(style) changed volume at \(t)s, error \(maxError)")
            for i in front.indices {
                assert(back[i] >= 0 && back[i] <= front[i] && front[i] <= Float(config.physics.maxHeight),
                       "\(style) invalid water layers at \(t)s, column \(i)")
            }
            if t >= 2.2 && t < 4 {
                peak = max(peak, front.max()!)
                trough = min(trough, front.min()!)
            }
        }
        assert(peak > Float(level) + 0.09 && trough < Float(level) - 0.05, "Missing crests or troughs")
        assert(!sim.hasActiveMotion, "Water failed to settle at \(fps) FPS")
        assert(sim.frontHeights.allSatisfy { abs($0 - Float(level)) < 0.002 }, "Uneven resting waterline")
        print("OK [\(style) \(fps) FPS] range \(trough)...\(peak), max area error \(maxError)")
    }

    static func verifyImpacts(_ style: VisualStyle, config: VisualConfig, fps: Int) {
        let sim = WaterSimulation()
        let dt = 1 / Float(fps)
        let quiet = silentSnap(), bass = loudSnap(bassOnly: true)
        func step(_ audio: AudioSnapshot, pointer: PointerInteraction = PointerInteraction()) {
            sim.step(audio: audio, settings: .shared, config: config, style: style, pointer: pointer, dt: dt)
            assert(abs(waterArea(sim.frontHeights) - 0.27) < 0.00001, "Impact changed water area")
        }
        for _ in 0..<fps { step(quiet) }
        step(bass)
        assert(sim.foam.prefix(10).max()! > 0.8, "Bass onset missing its flash")
        assert(sim.particles.contains { !$0.isBubble }, "Bass onset missing spray")
        var wavePeak: Float = 0
        for frame in 1...fps {
            step(frame < fps / 10 ? bass : quiet)
            wavePeak = max(wavePeak, sim.frontHeights[65...120].max()!)
            assert(sim.foam.dropFirst(12).allSatisfy { $0 < 0.001 }, "A travelling wave lit up")
            assert(sim.particles.allSatisfy { $0.x < 0.10 }, "Spray travelled with the wave")
            if frame >= fps / 2 {
                assert(sim.foam.max()! < 0.02, "Flash persisted after the strike")
            }
        }
        assert(wavePeak > 0.32, "No visible wave after bass strike")

        // A new band must light up even if the overall level is unchanged. Keep it
        // playing while a track swell and pointer pass through unrelated columns.
        let held = loudSnap()
        step(held)
        let flashIndex = sim.foam.firstIndex(of: sim.foam.max()!)!
        assert((84...96).contains(flashIndex) && sim.foam[flashIndex] > 0.8, "Midrange flash misplaced")
        let initialCount = sim.particles.count
        assert(initialCount > 0, "Missing midrange spray")
        for frame in 1...(fps * 2) {
            if frame == fps { sim.triggerTrackChangeSwell() }
            let pointer = PointerInteraction(active: frame >= fps, u: 0.72, proximity: 1)
            step(held, pointer: pointer)
            assert(sim.particles.count <= initialCount, "Sustained note sprayed repeatedly")
            if frame >= fps {
                assert(sim.foam.max()! < 0.001 && sim.particles.isEmpty, "Motion re-triggered a flash or spray")
            }
        }
        step(bass)
        assert(sim.foam.prefix(10).max()! > 0.8 && !sim.particles.isEmpty, "New beat failed to retrigger")
        print("OK [\(style) \(fps) FPS] source flash, travelling peak \(wavePeak), no false spray")
    }

    static func verifyAlbumBreathing(fps: Int) {
        let sim = WaterSimulation()
        let dt = 1 / Float(fps)
        let full = loudSnap(), silent = silentSnap()
        let level = VisualConfig.default.physics.waterLevel ?? 0.27
        var maxError = 0.0
        func step(_ drive: Float, _ audio: AudioSnapshot) -> Float {
            sim.albumDrive = drive
            sim.step(audio: audio, settings: .shared, config: .default, style: .albumWave, dt: dt)
            let front = sim.frontHeights, back = sim.backHeights
            maxError = max(maxError, abs(waterArea(front) - level), abs(waterArea(back) - level * 0.92))
            assert(maxError < 0.00001 && zip(front, back).allSatisfy { $0 >= $1 && $1 >= 0 },
                   "Album breathing changed water volume or layer order")
            return front.max()! - front.min()!
        }
        for _ in 0..<(fps * 2) { _ = step(0, silent) }
        assert(!sim.hasActiveMotion, "Paused track should start at rest")
        sim.albumDrive = 0.10
        assert(sim.hasActiveMotion, "Quiet intro did not wake the renderer")
        for _ in 0..<fps { _ = step(0.5, silent) }
        let gentle = step(0.5, silent)
        assert(gentle > 0.02 && gentle < 0.08 && sim.particles.isEmpty, "Quiet intro was too strong or invisible")
        for _ in 0..<(fps * 2) { _ = step(0, silent) }
        var growing = [Float]()
        for i in 0...(fps * 6) {
            let x = Float(i) / Float(6 * fps)
            let height = step(x * x * (3 - 2 * x), full)
            if i % (fps * 2) == 0 { growing.append(height) }
        }
        assert(growing[0] < 0.015 && growing[1] < growing[2] && growing[2] < growing[3],
               "Intro ramp did not grow gently: \(growing)")
        let peak = sim.albumIntensity
        for _ in 0..<fps { _ = step(0, silent) }
        let coast = step(0, silent)
        assert(sim.albumIntensity < peak * 0.25 && coast > 0.01 && coast < 0.10, "Pause did not coast")
        for _ in 0..<(5 * fps) { _ = step(0, full) }
        assert(!sim.hasActiveMotion && sim.particles.isEmpty && step(0, full) < 0.001, "Paused surface did not settle")
        for _ in 0..<(3 * fps) { _ = step(1, full) }
        assert(sim.albumIntensity > 0.55, "Resuming playback failed")
        var falling = [Float]()
        for i in 0...(fps * 8) {
            let x = 1 - Float(i) / Float(8 * fps)
            let height = step(x * x * (3 - 2 * x), full)
            if i % (fps * 4) == 0 { falling.append(height) }
        }
        assert(falling[0] > falling[1] && falling[1] > falling[2] && falling[2] < 0.025,
               "Outro left a strong wave: \(falling)")
        print("OK [breathing \(fps) FPS] intro \(growing), coast \(coast), outro \(falling), error \(maxError)")
    }

    static func main() throws {
        let settings = SettingsStore.shared
        let cfg = VisualConfig.default
        let dt: Float = 1.0 / 60.0

        // 1. All styles pour, stay finite & bounded, and settle cleanly to hasActiveMotion == false.
        for st in VisualStyle.allCases {
            let sim = WaterSimulation()
            sim.triggerPourIn(style: st)
            var settled = false
            for f in 0..<450 {
                let snap = f < 40 ? loudSnap() : silentSnap()
                sim.step(audio: snap, settings: settings, config: cfg, style: st, dt: dt)
                for h in sim.frontHeights {
                    assert(h.isFinite && h >= 0 && h <= 1.0, "\(st.rawValue) frontHeight out of bounds: \(h)")
                }
                for h in sim.backHeights {
                    assert(h.isFinite && h >= 0 && h <= 1.0, "\(st.rawValue) backHeight out of bounds: \(h)")
                }
                if f > 180 && !sim.hasActiveMotion {
                    settled = true
                    print("OK [\(st.rawValue)] settled at frame \(f)")
                    break
                }
            }
            assert(settled, "\(st.rawValue) failed to settle to hasActiveMotion == false")
        }

        // 2. All water styles conserve area across music, interaction and silence.
        let data = try Data(contentsOf: URL(fileURLWithPath: "Resources/visuals.json"))
        let bundled = try JSONDecoder().decode(VisualConfig.self, from: data)
        assert(bundled.physics.waterLevel == 0.27, "Unexpected bundled fill level")
        for style in VisualStyle.allCases where style.isWater {
            for fps in [30, 60, 120] {
                verifyWater(style, config: fps == 60 ? cfg : bundled, fps: fps)
                verifyImpacts(style, config: bundled, fps: fps)
            }
        }

        for fps in [30, 60, 120] { verifyAlbumBreathing(fps: fps) }

        // Hold the spectrum flat to isolate broad swells from individual notes.
        let tide = WaterSimulation()
        func playSection(_ level: Float, frames: Int) -> Float {
            let bands = [Float](repeating: level * 0.25, count: 96)
            let snap = AudioSnapshot(energyL: level, energyR: level, holdL: level, holdR: level,
                                     agitationL: level, agitationR: level, peak: level, rawRMS: level * 0.2,
                                     bandsL: bands, bandsR: bands, isSilent: level == 0)
            for _ in 0..<frames {
                tide.step(audio: snap, settings: settings, config: bundled, style: .albumWave, dt: dt)
                assert(abs(waterArea(tide.frontHeights) - 0.27) < 0.00001, "Album wave changed volume")
            }
            return tide.frontHeights.max()! - tide.frontHeights.min()!
        }
        let verse = playSection(0.28, frames: 240)
        _ = playSection(0.98, frames: 2)
        assert(tide.albumIntensity < 0.35, "A single beat drove a full swell")
        let chorus = playSection(0.92, frames: 240)
        assert(verse > 0.004 && verse < 0.035 && chorus > verse * 5 && chorus > 0.15,
               "Quiet and sustained sections are not distinct")
        _ = playSection(0, frames: 8)
        assert(tide.albumIntensity > 0.4, "Abrupt stop at silence")
        let calm = playSection(0, frames: 240)
        assert(calm < 0.002 && !tide.hasActiveMotion, "Swell did not decay")
        print("OK [albumWave] quiet \(verse), sustained \(chorus), settled \(calm)")

        // The normalized spectrum can be equally strong for a soft syllable and
        // a drum hit. Keep the first small, with no spray, then preserve the beat.
        for fps in [30, 60, 120] {
            let sim = WaterSimulation()
            sim.albumDrive = 1
            let hit = loudSnap(bassOnly: true)
            let soft = AudioSnapshot(energyL: hit.energyL, energyR: hit.energyR, holdL: hit.holdL, holdR: hit.holdR,
                                     agitationL: hit.agitationL, agitationR: hit.agitationR, peak: hit.peak,
                                     rawRMS: 0.025, bandsL: hit.bandsL, bandsR: hit.bandsR, isSilent: false)
            var quietRange: Float = 0
            for frame in 0..<(fps * 5) {
                let input = frame % fps < fps / 2 ? soft : silentSnap()
                sim.step(audio: input, settings: settings, config: bundled, style: .albumWave, dt: 1 / Float(fps))
                assert(abs(waterArea(sim.frontHeights) - 0.27) < 0.00001, "Quiet front layer drift")
                assert(abs(waterArea(sim.backHeights) - 0.27 * 0.92) < 0.00001, "Quiet rear layer drift")
                assert(sim.particles.isEmpty, "Quiet syllable caused a splash")
                if frame >= fps { quietRange = max(quietRange, sim.frontHeights.max()! - sim.frontHeights.min()!) }
            }
            assert(quietRange > 0.005 && quietRange < 0.095, "Quiet response outside range: \(quietRange)")
            sim.step(audio: hit, settings: settings, config: bundled, style: .albumWave, dt: 1 / Float(fps))
            assert(sim.foam.max()! > 0.8 && !sim.particles.isEmpty, "Strong attack lost after a soft passage")
            print("OK [contrast \(fps) FPS] quiet transient range \(quietRange), strong attack preserved")
        }

        // 3. Pointer curved dip lowers center cleanly below flanking shoulders without snapping off-bounds.
        let sPtr = WaterSimulation()
        let ptr = PointerInteraction(active: true, u: 0.50, speedU: 0, proximity: 1.0, halfWidthU: 0.049)
        for _ in 0..<60 { sPtr.step(audio: loudSnap(), settings: settings, config: cfg, style: .ocean, pointer: ptr, dt: dt) }
        let center = sPtr.frontHeights[100]
        let leftShoulder = sPtr.frontHeights[88]
        let rightShoulder = sPtr.frontHeights[112]
        assert(center < 0.11 && center > 0.06, "Pointer center out of expected trough range: \(center)")
        assert(leftShoulder > center + 0.15 && rightShoulder > center + 0.15, "Pointer shoulders too shallow: L=\(leftShoulder) C=\(center) R=\(rightShoulder)")
        print("OK [pointer] L=\(String(format: "%.3f", leftShoulder)) C=\(String(format: "%.3f", center)) R=\(String(format: "%.3f", rightShoulder))")

        // 4. Track-change swell & bass ripple trigger active motion from calm state.
        let sSwell = WaterSimulation()
        for _ in 0..<240 { sSwell.step(audio: silentSnap(), settings: settings, config: cfg, style: .ocean, dt: dt) }
        assert(!sSwell.hasActiveMotion, "Expected calm before swell")
        sSwell.triggerTrackChangeSwell()
        assert(sSwell.hasActiveMotion, "Expected active motion after track-change swell")
        for _ in 0..<25 { sSwell.step(audio: silentSnap(), settings: settings, config: cfg, style: .ocean, dt: dt) }
        let maxSwell = sSwell.frontHeights.max() ?? 0
        assert(maxSwell > 0.45, "Track-change swell peak too low: \(maxSwell)")
        print("OK [track-swell] peak = \(String(format: "%.3f", maxSwell))")

        for fps in [30, 60, 120] {
            let sim = WaterSimulation()
            let dt = 1 / Float(fps)
            let quiet = silentSnap()
            sim.albumDrive = 1
            for _ in 0..<(fps * 4) { sim.step(audio: quiet, settings: settings, config: cfg, style: .albumWave, dt: dt) }
            sim.triggerTrackChangeSwell()
            assert(sim.rippleFront == nil, "Swell started before the needle landed")
            sim.triggerNeedleDrop()
            assert(sim.rippleFront == 0, "Needle drop should start from the left edge")
            let level = cfg.physics.waterLevel ?? 0.27
            var lastPeak = 0
            for frame in 1...(fps * 4) {
                sim.step(audio: quiet, settings: settings, config: cfg, style: .albumWave, dt: dt)
                assert(abs(waterArea(sim.frontHeights) - level) < 0.00001, "Needle ripple changed water volume")
                assert(abs(waterArea(sim.backHeights) - level * 0.92) < 0.00001, "Rear wave volume changed")
                assert(sim.particles.isEmpty, "Silent needle drop produced spray")
                if [fps / 4, fps / 2, fps * 3 / 4].contains(frame) {
                    let peak = sim.frontHeights.firstIndex(of: sim.frontHeights.max()!)!
                    assert(peak > lastPeak && sim.frontHeights[peak] > Float(level) + 0.03, "Needle ripple stalled")
                    assert(abs(Float(peak) / Float(sim.frontHeights.count - 1) - (sim.rippleFront ?? -1)) < 0.10,
                           "Colour and crest drifted apart")
                    lastPeak = peak
                }
            }
            assert(sim.rippleFront == nil && !sim.hasActiveMotion, "Needle ripple did not settle")
            print("OK [needle \(fps) FPS] one travelling crest, constant volume, no false spray")
        }

        let sBass = WaterSimulation()
        for _ in 0..<180 { sBass.step(audio: silentSnap(), settings: settings, config: cfg, style: .ocean, dt: dt) }
        for _ in 0..<4 { sBass.step(audio: loudSnap(bassOnly: true), settings: settings, config: cfg, style: .ocean, dt: dt) }
        for _ in 0..<20 { sBass.step(audio: silentSnap(), settings: settings, config: cfg, style: .ocean, dt: dt) }
        let maxRight = sBass.frontHeights[70...150].max() ?? 0
        assert(maxRight > 0.32, "Bass ripple did not visibly travel across Dock: maxRight=\(maxRight)")
        print("OK [bass-ripple] right-side peak = \(String(format: "%.3f", maxRight))")

        // 5. Piano glissando enters cleanly & lights exact pressed keys.
        let sPiano = WaterSimulation()
        var chord = [Float](repeating: 0, count: 88)
        chord[39] = 0.92 // C4
        chord[43] = 0.85 // E4
        chord[46] = 0.80 // G4
        let pianoSnap = AudioSnapshot(
            energyL: 0.6, energyR: 0.6, holdL: 0.6, holdR: 0.6,
            agitationL: 0.3, agitationR: 0.3, peak: 0.9, rawRMS: 0.5,
            bandsL: [Float](repeating: 0, count: 96),
            bandsR: [Float](repeating: 0, count: 96),
            isSilent: false,
            pianoKeys: chord
        )
        for _ in 0..<20 { sPiano.step(audio: pianoSnap, settings: settings, config: cfg, style: .piano, dt: dt) }
        assert(sPiano.pianoKeys[39] > 0.7 && sPiano.pianoKeys[40] < 0.05, "Piano key isolation failed: C4=\(sPiano.pianoKeys[39]) C#4=\(sPiano.pianoKeys[40])")
        print("OK [piano] C4=\(String(format: "%.3f", sPiano.pianoKeys[39])) C#4=\(String(format: "%.3f", sPiano.pianoKeys[40]))")

        // 6. Strict <= 10 voice cap + smart neighbor bleed filter (allow real loud clusters, drop weak bleed).
        let sVoice = WaterSimulation()
        var bleed = [Float](repeating: 0, count: 88)
        bleed[39] = 0.92 // C4 (loud fundamental)
        bleed[40] = 0.42 // C#4 (weak bleed: 0.42/0.92 = 0.46 < 0.74 -> drop)
        bleed[41] = 0.48 // D4  (weak neighbor: 0.48/0.92 = 0.52 < 0.60 -> drop)
        bleed[43] = 0.88 // E4  (real chord tone)
        bleed[46] = 0.85 // G4  (real chord tone)
        let bleedSnap = AudioSnapshot(
            energyL: 0.6, energyR: 0.6, holdL: 0.6, holdR: 0.6,
            agitationL: 0.3, agitationR: 0.3, peak: 0.9, rawRMS: 0.5,
            bandsL: [Float](repeating: 0, count: 96), bandsR: [Float](repeating: 0, count: 96),
            isSilent: false, pianoKeys: bleed
        )
        sVoice.step(audio: bleedSnap, settings: settings, config: cfg, style: .piano, dt: dt)
        let bleedLit = sVoice.pianoKeys.enumerated().compactMap { $0.element > 0 ? $0.offset : nil }
        assert(bleedLit == [39, 43, 46], "Expected bleed-filtered triad [39,43,46], got \(bleedLit)")

        // Real loud adjacent notes (C4 + C#4 both strong) MUST stay lit side-by-side.
        var realCluster = [Float](repeating: 0, count: 88)
        realCluster[39] = 0.92
        realCluster[40] = 0.82 // 0.82/0.92 = 0.89 >= 0.74 -> keep!
        let realClusterSnap = AudioSnapshot(
            energyL: 0.6, energyR: 0.6, holdL: 0.6, holdR: 0.6,
            agitationL: 0.3, agitationR: 0.3, peak: 0.9, rawRMS: 0.5,
            bandsL: [Float](repeating: 0, count: 96), bandsR: [Float](repeating: 0, count: 96),
            isSilent: false, pianoKeys: realCluster
        )
        sVoice.step(audio: realClusterSnap, settings: settings, config: cfg, style: .piano, dt: dt)
        let realLit = sVoice.pianoKeys.enumerated().compactMap { $0.element > 0 ? $0.offset : nil }
        assert(realLit.contains(39) && realLit.contains(40), "Expected real loud adjacent pair [39,40], got \(realLit)")

        // Full 10-voice switch & partial switch.
        let sTen = WaterSimulation()
        var groupA = [Float](repeating: 0, count: 88)
        for k in stride(from: 6, through: 60, by: 6) { groupA[k] = 0.90 } // 10 notes
        let snapA = AudioSnapshot(
            energyL: 0.6, energyR: 0.6, holdL: 0.6, holdR: 0.6,
            agitationL: 0.3, agitationR: 0.3, peak: 0.9, rawRMS: 0.5,
            bandsL: [Float](repeating: 0, count: 96), bandsR: [Float](repeating: 0, count: 96),
            isSilent: false, pianoKeys: groupA
        )
        for _ in 0..<5 { sTen.step(audio: snapA, settings: settings, config: cfg, style: .piano, dt: dt) }
        assert(sTen.pianoKeys.filter { $0 > 0 }.count == 10, "Expected 10 active keys for groupA")

        var groupB = [Float](repeating: 0, count: 88)
        for k in stride(from: 9, through: 63, by: 6) { groupB[k] = 0.86 } // 10 completely different notes
        let snapB = AudioSnapshot(
            energyL: 0.6, energyR: 0.6, holdL: 0.6, holdR: 0.6,
            agitationL: 0.3, agitationR: 0.3, peak: 0.9, rawRMS: 0.5,
            bandsL: [Float](repeating: 0, count: 96), bandsR: [Float](repeating: 0, count: 96),
            isSilent: false, pianoKeys: groupB
        )
        sTen.step(audio: snapB, settings: settings, config: cfg, style: .piano, dt: dt)
        let activeAfterFull = sTen.pianoKeys.filter { $0 > 0 }.count
        assert(activeAfterFull == 10, "Expected 10 after full switch, got \(activeAfterFull)")
        assert(stride(from: 6, through: 60, by: 6).allSatisfy { sTen.pianoKeys[$0] == 0 }, "Old keys lingered during 10-key switch")
        print("OK [piano-smart-10] bleed=\(bleedLit) realCluster=\(realLit) fullSwitch=\(activeAfterFull)")

        print("ALL SIMULATION CHECKS PASSED")
    }
}
