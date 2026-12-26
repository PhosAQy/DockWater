import Foundation
import Combine

enum VisualStyle: String, CaseIterable, Identifiable {
    case clearWater
    case ocean
    case honey
    case dune
    case piano

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .clearWater: return "清水"
        case .ocean: return "海浪"
        case .honey: return "蜂蜜"
        case .dune: return "流沙"
        case .piano: return "钢琴"
        }
    }

    var symbolName: String {
        switch self {
        case .clearWater: return "drop"
        case .ocean: return "water.waves"
        case .honey: return "drop.fill"
        case .dune: return "mountain.2.fill"
        case .piano: return "pianokeys"
        }
    }
}

enum PianoMode: String, CaseIterable, Identifiable {
    case transcription
    case rhythm

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .transcription: return "实音"
        case .rhythm: return "律动"
        }
    }
}

final class SettingsStore: ObservableObject {
    static let shared = SettingsStore()

    private let defaults = UserDefaults.standard

    @Published var isEnabled: Bool {
        didSet { defaults.set(isEnabled, forKey: "isEnabled") }
    }

    @Published var selectedStyle: VisualStyle {
        didSet { defaults.set(selectedStyle.rawValue, forKey: "selectedStyle") }
    }

    /// Simulated gentle music preview for tuning when nothing is playing.
    @Published var demoMode: Bool {
        didSet { defaults.set(demoMode, forKey: "demoMode") }
    }

    /// Overall water ink opacity behind the glass Dock (0.15 ... 1.0).
    @Published var opacity: Double {
        didSet { defaults.set(opacity, forKey: "opacity") }
    }

    /// How strongly L/R stereo balance tilts the water surface (0 ... 1.5).
    @Published var stereoWeight: Double {
        didSet { defaults.set(stereoWeight, forKey: "stereoWeight") }
    }

    /// How strongly low->high FFT frequency bands shape local crests (0 ... 1.5).
    @Published var freqWeight: Double {
        didSet { defaults.set(freqWeight, forKey: "freqWeight") }
    }

    /// 0 = livelier/sharper, 1 = slower/calmer viscous water.
    @Published var smoothness: Double {
        didSet { defaults.set(smoothness, forKey: "smoothness") }
    }

    /// Fade out completely when audio is silent.
    @Published var autoFadeWhenSilent: Bool {
        didSet { defaults.set(autoFadeWhenSilent, forKey: "autoFadeWhenSilent") }
    }

    /// Manual calibration offsets (especially useful before Accessibility is granted).
    @Published var widthAdjust: Double {
        didSet { defaults.set(widthAdjust, forKey: "widthAdjust") }
    }

    @Published var heightAdjust: Double {
        didSet { defaults.set(heightAdjust, forKey: "heightAdjust") }
    }

    @Published var yOffsetAdjust: Double {
        didSet { defaults.set(yOffsetAdjust, forKey: "yOffsetAdjust") }
    }

    @Published var cornerRadius: Double {
        didSet { defaults.set(cornerRadius, forKey: "cornerRadius") }
    }

    @Published var pianoMode: PianoMode {
        didSet { defaults.set(pianoMode.rawValue, forKey: "pianoMode") }
    }

    /// Adaptive Mid/Side center-vocal attenuation for stereo mixed songs in piano mode.
    @Published var pianoVocalCut: Bool {
        didSet { defaults.set(pianoVocalCut, forKey: "pianoVocalCut") }
    }

    private init() {
        defaults.register(defaults: [
            "isEnabled": true,
            "selectedStyle": VisualStyle.clearWater.rawValue,
            "demoMode": false,
            "opacity": 0.72,
            "stereoWeight": 0.85,
            "freqWeight": 0.90,
            "smoothness": 0.52,
            "autoFadeWhenSilent": false,
            "widthAdjust": 0.0,
            "heightAdjust": 0.0,
            "yOffsetAdjust": 0.0,
            "cornerRadius": 22.0,
            "pianoMode": PianoMode.transcription.rawValue,
            "pianoVocalCut": true
        ])

        isEnabled = defaults.bool(forKey: "isEnabled")
        selectedStyle = VisualStyle(rawValue: defaults.string(forKey: "selectedStyle") ?? "") ?? .clearWater
        demoMode = defaults.bool(forKey: "demoMode")
        opacity = defaults.double(forKey: "opacity")
        stereoWeight = defaults.double(forKey: "stereoWeight")
        freqWeight = defaults.double(forKey: "freqWeight")
        smoothness = defaults.double(forKey: "smoothness")
        autoFadeWhenSilent = defaults.bool(forKey: "autoFadeWhenSilent")
        widthAdjust = defaults.double(forKey: "widthAdjust")
        heightAdjust = defaults.double(forKey: "heightAdjust")
        yOffsetAdjust = defaults.double(forKey: "yOffsetAdjust")
        cornerRadius = defaults.double(forKey: "cornerRadius")
        pianoMode = PianoMode(rawValue: defaults.string(forKey: "pianoMode") ?? "") ?? .transcription
        pianoVocalCut = defaults.bool(forKey: "pianoVocalCut")
    }

    func resetCalibration() {
        widthAdjust = 0.0
        heightAdjust = 0.0
        yOffsetAdjust = 0.0
        cornerRadius = 22.0
    }
}
