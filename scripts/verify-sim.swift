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

        print("ALL SIMULATION CHECKS PASSED")
    }
}
