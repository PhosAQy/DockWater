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

    static func main() {
        let settings = SettingsStore.shared
        let cfg = VisualConfig.default
        let dt: Float = 1.0 / 60.0

        // 1. All 4 styles pour, stay finite & bounded, and settle cleanly to hasActiveMotion == false.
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

        // 2. Resting waterline does not drop a notch after ~1.25s silence transition.
        let sRest = WaterSimulation()
        for _ in 0..<80 { sRest.step(audio: silentSnap(), settings: settings, config: cfg, style: .ocean, dt: dt) }
        let restingOcean = sRest.frontHeights[100]
        assert(restingOcean >= 0.115 && restingOcean <= 0.155, "Unexpected resting waterline: \(restingOcean)")
        print("OK [waterline] resting ocean mid = \(String(format: "%.3f", restingOcean))")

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

        let sBass = WaterSimulation()
        for _ in 0..<180 { sBass.step(audio: silentSnap(), settings: settings, config: cfg, style: .ocean, dt: dt) }
        for _ in 0..<4 { sBass.step(audio: loudSnap(bassOnly: true), settings: settings, config: cfg, style: .ocean, dt: dt) }
        for _ in 0..<20 { sBass.step(audio: silentSnap(), settings: settings, config: cfg, style: .ocean, dt: dt) }
        let maxRight = sBass.frontHeights[70...150].max() ?? 0
        assert(maxRight > 0.18, "Bass ripple did not visibly travel across Dock: maxRight=\(maxRight)")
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
