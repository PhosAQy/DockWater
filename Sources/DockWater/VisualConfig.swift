import Foundation
import AppKit

struct PaletteConfig: Codable {
    var backTop: [Double]
    var backBottom: [Double]
    var frontTop: [Double]
    var frontMid: [Double]
    var frontBottom: [Double]
    var foamBand: [Double]
    var crestStroke: [Double]
    var foamTuft: [Double]
    var bubble: [Double]
    var spray: [Double]

    func color(_ arr: [Double], alphaScale: CGFloat) -> CGColor {
        let r = arr.count > 0 ? arr[0] : 0.5
        let g = arr.count > 1 ? arr[1] : 0.6
        let b = arr.count > 2 ? arr[2] : 0.7
        let a = (arr.count > 3 ? arr[3] : 0.6) * Double(alphaScale)
        return NSColor(calibratedRed: r, green: g, blue: b, alpha: max(0, min(1, a))).cgColor
    }
}

struct PhysicsConfig: Codable {
    var baseLevelActive: Double = 0.08
    var baseLevelSilent: Double = 0.03
    var softCeilingStart: Double = 0.46
    var maxHeight: Double = 0.78
    var peakExponent: Double = 1.15
    var lateralSmoothingPasses: Int = 1
    var spreadBase: Double = 0.095
    var stiffnessBase: Double = 0.145
    var dampingBase: Double = 0.068
    var chopAmplitude1: Double = 0.055
    var chopFreq1: Double = 68.0
    var chopAmplitude2: Double = 0.026
    var chopFreq2: Double = 118.0
    var freqGain: Double = 0.56
    var stereoGain: Double = 0.46
    var stereoBalanceStrength: Double = 0.90
    var holdWeight: Double = 0.42
    var agitationGain: Double = 0.18
    var agitationSpeed: Double = 1.45
}

struct FoamConfig: Codable {
    var sharpnessWeight: Double = 46.0
    var slopeWeight: Double = 7.5
    var riseWeight: Double = 22.0
    var agitationBoost: Double = 0.65
    var decayPerFrame: Double = 0.955
    var bandThickness: Double = 12.0
    var tuftThreshold: Double = 0.14
    var tuftSize: Double = 2.6
    var crestLineWidth: Double = 1.7
}

struct ParticleConfig: Codable {
    var maxCount: Int = 240
    var breakThreshold: Double = 0.34
    var spawnProbability: Double = 0.48
    var bubbleRatio: Double = 0.42
    var sprayGravity: Double = 2.45
    var sprayRadiusMin: Double = 0.85
    var sprayRadiusMax: Double = 2.35
    var bubbleRadiusMin: Double = 0.75
    var bubbleRadiusMax: Double = 1.95
}

struct VisualConfig: Codable {
    var dark: PaletteConfig
    var light: PaletteConfig
    var physics: PhysicsConfig
    var foam: FoamConfig
    var particles: ParticleConfig

    static let `default` = VisualConfig(
        dark: PaletteConfig(
            backTop: [0.24, 0.39, 0.46, 0.52],
            backBottom: [0.10, 0.20, 0.26, 0.38],
            frontTop: [0.54, 0.72, 0.79, 0.80],
            frontMid: [0.22, 0.41, 0.51, 0.70],
            frontBottom: [0.09, 0.20, 0.28, 0.62],
            foamBand: [0.93, 0.97, 0.99, 0.72],
            crestStroke: [0.95, 0.98, 1.00, 0.82],
            foamTuft: [0.96, 0.99, 1.00, 0.90],
            bubble: [0.92, 0.96, 0.99, 0.56],
            spray: [0.97, 0.99, 1.00, 0.92]
        ),
        light: PaletteConfig(
            backTop: [0.30, 0.45, 0.54, 0.40],
            backBottom: [0.17, 0.29, 0.36, 0.30],
            frontTop: [0.42, 0.59, 0.68, 0.68],
            frontMid: [0.24, 0.41, 0.51, 0.60],
            frontBottom: [0.13, 0.25, 0.33, 0.52],
            foamBand: [0.97, 0.99, 1.00, 0.82],
            crestStroke: [0.98, 0.995, 1.00, 0.90],
            foamTuft: [0.99, 0.995, 1.00, 0.95],
            bubble: [0.95, 0.98, 1.00, 0.62],
            spray: [0.99, 0.998, 1.00, 0.96]
        ),
        physics: PhysicsConfig(),
        foam: FoamConfig(),
        particles: ParticleConfig()
    )
}

final class VisualConfigLoader {
    private(set) var current: VisualConfig = .default
    let configURL: URL
    private var lastModDate: Date?
    private var lastCheck: TimeInterval = 0

    init() {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = appSupport.appendingPathComponent("DockWater", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let userConfigURL = dir.appendingPathComponent("visuals.json")
        if !fm.fileExists(atPath: userConfigURL.path) {
            if let bundledURL = Bundle.main.url(forResource: "visuals", withExtension: "json") {
                try? fm.copyItem(at: bundledURL, to: userConfigURL)
            } else if let encoded = try? JSONEncoder.pretty.encode(VisualConfig.default) {
                try? encoded.write(to: userConfigURL, options: .atomic)
            }
        }
        configURL = userConfigURL
        reloadIfNeeded(force: true)
    }

    func tick(now: TimeInterval) {
        if now - lastCheck < 0.45 { return }
        lastCheck = now
        reloadIfNeeded(force: false)
    }

    func openInEditor() {
        NSWorkspace.shared.open(configURL)
    }

    func resetToDefaults() {
        let fm = FileManager.default
        if let bundledURL = Bundle.main.url(forResource: "visuals", withExtension: "json"),
           let data = try? Data(contentsOf: bundledURL) {
            try? data.write(to: configURL, options: .atomic)
        } else if let encoded = try? JSONEncoder.pretty.encode(VisualConfig.default) {
            try? encoded.write(to: configURL, options: .atomic)
        } else {
            _ = fm
        }
        reloadIfNeeded(force: true)
    }

    func reloadIfNeeded(force: Bool) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: configURL.path) else { return }
        guard let attrs = try? fm.attributesOfItem(atPath: configURL.path),
              let mod = attrs[.modificationDate] as? Date
        else { return }
        if !force && mod == lastModDate { return }
        lastModDate = mod

        guard let data = try? Data(contentsOf: configURL),
              let decoded = try? JSONDecoder().decode(VisualConfig.self, from: data)
        else { return }
        current = decoded
    }
}

private extension JSONEncoder {
    static var pretty: JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        return e
    }
}
