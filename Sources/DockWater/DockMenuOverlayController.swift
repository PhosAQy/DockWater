import AppKit
import SwiftUI

final class DockMenuState: ObservableObject {
    @Published var isBubbleVisible = false
    @Published var isBubbleHovered = false
    @Published var isMenuOpen = false
    @Published var hoverStyle: VisualStyle? = nil
    @Published var selectedStyle: VisualStyle = .clearWater
    @Published var isPoweredOn = true
    @Published var opacity: Double = 0.86
    @Published var cornerRadius: CGFloat = 22.0
    @Published var isDark = true
    @Published var pianoMode: PianoMode = .transcription
    @Published var pianoVocalCut = true
}

private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

struct DockQuickControls: View {
    @ObservedObject var state: DockMenuState
    var onOpen: () -> Void
    var onToggleEnabled: () -> Void

    private var accentColor: Color {
        state.isDark ? Color.white : Color.primary
    }

    var body: some View {
        HStack(spacing: 6) {
            Button(action: onOpen) {
                ZStack {
                    Circle()
                        .fill(
                            state.isDark
                                ? Color(white: 0.14).opacity(state.isBubbleHovered ? 0.78 : 0.62)
                                : Color.white.opacity(state.isBubbleHovered ? 0.82 : 0.66)
                        )
                        .background(
                            VisualEffectBridge(
                                material: .popover,
                                blendingMode: .behindWindow,
                                appearanceName: state.isDark ? .darkAqua : .aqua
                            )
                            .clipShape(Circle())
                        )
                    Circle()
                        .stroke(
                            state.isDark
                                ? Color.white.opacity(state.isBubbleHovered ? 0.42 : 0.24)
                                : Color.white.opacity(state.isBubbleHovered ? 0.90 : 0.72),
                            lineWidth: 1.0
                        )
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(accentColor.opacity(state.isBubbleHovered ? 0.98 : 0.84))
                        .rotationEffect(.degrees(state.isBubbleVisible ? (state.isBubbleHovered ? 24 : 0) : -50))
                }
                .frame(width: 42, height: 42)
                .shadow(color: .black.opacity(state.isDark ? 0.34 : 0.14), radius: 7, x: 0, y: 2)
                .scaleEffect(state.isBubbleVisible ? (state.isBubbleHovered ? 1.07 : 1.0) : 0.56)
                .opacity(state.isBubbleVisible ? 1.0 : 0.0)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .focusEffectDisabled()
            .contentShape(Circle())
            .onHover { inside in
                withAnimation(.spring(response: 0.24, dampingFraction: 0.72)) {
                    state.isBubbleHovered = inside
                }
            }
            .accessibilityLabel("DockWater 设置")
            .help("DockWater 设置与实时预览")

            PowerCircleButton(isEnabled: state.isPoweredOn, action: onToggleEnabled)
                .scaleEffect(state.isBubbleVisible ? 1 : 0.56)
                .opacity(state.isBubbleVisible ? 1 : 0)
        }
        .offset(x: state.isBubbleVisible ? 0 : -36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .animation(.spring(response: 0.32, dampingFraction: 0.76), value: state.isBubbleVisible)
    }
}

private struct VisualEffectBridge: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode
    var appearanceName: NSAppearance.Name

    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.state = .active
        v.material = material
        v.blendingMode = blendingMode
        v.appearance = NSAppearance(named: appearanceName)
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.appearance = NSAppearance(named: appearanceName)
    }
}

private struct StyleTintPalette {
    static func color(for style: VisualStyle) -> Color {
        switch style {
        case .clearWater: return Color(red: 0.62, green: 0.78, blue: 0.94)
        case .albumWave: return Color(red: 0.63, green: 0.43, blue: 1.00)
        case .ocean: return Color(red: 0.08, green: 0.58, blue: 1.00)
        case .honey: return Color(red: 0.96, green: 0.72, blue: 0.14)
        case .dune: return Color(red: 0.80, green: 0.64, blue: 0.44)
        case .piano: return Color(red: 0.96, green: 0.66, blue: 0.16)
        }
    }
}

private struct SlimCapsuleSlider: View {
    @Binding var value: Double
    var isDark: Bool
    var range: ClosedRange<Double> = 0.25...1.0

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let norm = CGFloat(max(0, min(1, (value - range.lowerBound) / (range.upperBound - range.lowerBound))))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(isDark ? Color.white.opacity(0.18) : Color.black.opacity(0.14))
                    .frame(height: 6)
                Capsule()
                    .fill(isDark ? Color.white.opacity(0.86) : Color.black.opacity(0.68))
                    .frame(width: max(6, w * norm), height: 6)
                Circle()
                    .fill(Color.white)
                    .frame(width: 13, height: 13)
                    .shadow(color: .black.opacity(0.28), radius: 2, y: 1)
                    .offset(x: max(0, min(w - 13, norm * (w - 13))))
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let frac = max(0, min(1, g.location.x / max(1, w)))
                        value = range.lowerBound + Double(frac) * (range.upperBound - range.lowerBound)
                    }
            )
        }
        .frame(width: 78, height: 22)
    }
}

private struct StylePillButton: View {
    let style: VisualStyle
    let isSelected: Bool
    let isHovered: Bool
    let isDark: Bool
    let onSelect: () -> Void
    let onHoverChange: (Bool) -> Void

    private var tint: Color { StyleTintPalette.color(for: style) }

    private var iconColor: Color {
        if style == .clearWater {
            return isDark ? .white.opacity(isSelected || isHovered ? 0.96 : 0.84) : .black.opacity(isSelected || isHovered ? 0.88 : 0.72)
        }
        if isSelected || isHovered { return tint }
        return isDark ? .white.opacity(0.84) : .black.opacity(0.72)
    }

    private var textColor: Color {
        if isDark { return .white.opacity(isSelected ? 0.98 : 0.84) }
        return .black.opacity(isSelected ? 0.92 : 0.72)
    }

    private var fillColor: Color {
        if isSelected {
            return isDark ? Color.black.opacity(0.64) : Color.white.opacity(0.95)
        }
        if isHovered {
            return isDark ? Color.black.opacity(0.56) : Color.white.opacity(0.90)
        }
        return isDark ? Color.black.opacity(0.46) : Color.white.opacity(0.80)
    }

    private var strokeColor: Color {
        if isSelected && style != .clearWater { return tint.opacity(0.92) }
        if isHovered { return Color.white.opacity(isDark ? 0.56 : 0.92) }
        return isDark ? Color.white.opacity(0.22) : Color.black.opacity(0.10)
    }

    private var strokeWidth: CGFloat {
        (isSelected && style != .clearWater) ? 1.5 : 0.85
    }

    private var glowColor: Color {
        (isSelected && style != .clearWater) ? tint.opacity(0.32) : .black.opacity(isDark ? 0.24 : 0.08)
    }

    private var glowRadius: CGFloat {
        (isSelected && style != .clearWater) ? 5 : 3
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 5) {
                Image(systemName: style.symbolName)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(iconColor)
                Text(style.displayName)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(textColor)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .background(Capsule(style: .continuous).fill(fillColor))
            .overlay(Capsule(style: .continuous).stroke(strokeColor, lineWidth: strokeWidth))
            .shadow(color: glowColor, radius: glowRadius, y: 1)
            .scaleEffect(isHovered ? 1.04 : 1.0)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .onHover(perform: onHoverChange)
    }
}

private struct PowerCircleButton: View {
    let isEnabled: Bool
    let action: () -> Void
    @State private var hovered = false
    private let mint = Color(red: 0.34, green: 1, blue: 0.79)

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .fill(isEnabled ? mint : Color(white: 0.13).opacity(0.94))
                    .overlay(Circle().stroke(.white.opacity(isEnabled ? 0.70 : 0.24), lineWidth: 1))
                    .shadow(color: isEnabled ? mint.opacity(0.52) : .black.opacity(0.20), radius: 5, y: 1)
                Image(systemName: "power")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(isEnabled ? Color(red: 0.02, green: 0.23, blue: 0.20) : .white.opacity(0.64))
            }
            .frame(width: 34, height: 34)
            .scaleEffect(hovered ? 1.07 : 1)
            .animation(.easeOut(duration: 0.12), value: hovered)
            .animation(.easeInOut(duration: 0.16), value: isEnabled)
            .padding(2)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .onHover { hovered = $0 }
        .accessibilityLabel("Dock 动效和歌词总开关")
        .accessibilityValue(isEnabled ? "已开启" : "已关闭")
        .help(isEnabled ? "关闭 Dock 动效和歌词" : "恢复之前的动效和歌词设置")
    }
}

private struct CloseCircleButton: View {
    let isDark: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 11.5, weight: .bold))
                .foregroundStyle(isDark ? Color.white.opacity(0.94) : Color.black.opacity(0.82))
                .frame(width: 30, height: 30)
                .background(Circle().fill(isDark ? Color.black.opacity(0.56) : Color.white.opacity(0.88)))
                .overlay(Circle().stroke(isDark ? Color.white.opacity(0.28) : Color.black.opacity(0.12), lineWidth: 0.9))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .focusEffectDisabled()
        .help("返回 Dock（Esc）")
    }
}

private struct PianoInlineOptionsBar: View {
    let mode: PianoMode
    let vocalCut: Bool
    let isDark: Bool
    let onSelectMode: (PianoMode) -> Void
    let onToggleVocalCut: () -> Void

    private var containerFill: Color {
        isDark ? Color.black.opacity(0.50) : Color.white.opacity(0.82)
    }

    private var containerStroke: Color {
        isDark ? Color.white.opacity(0.20) : Color.black.opacity(0.10)
    }

    private var vocalFill: Color {
        if vocalCut {
            return isDark ? Color.black.opacity(0.62) : Color.white.opacity(0.95)
        }
        return containerFill
    }

    private var vocalStroke: Color {
        if vocalCut {
            return Color(red: 0.96, green: 0.66, blue: 0.16).opacity(0.85)
        }
        return containerStroke
    }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(PianoMode.allCases) { m in
                    let active = (mode == m)
                    Button {
                        onSelectMode(m)
                    } label: {
                        Text(m.displayName)
                            .font(.system(size: 11, weight: active ? .semibold : .medium))
                            .foregroundStyle(isDark ? Color.white.opacity(active ? 0.98 : 0.72) : Color.black.opacity(active ? 0.92 : 0.62))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(active ? (isDark ? Color.white.opacity(0.22) : Color.black.opacity(0.10)) : Color.clear)
                            )
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .focusEffectDisabled()
                }
            }
            .padding(2)
            .background(Capsule(style: .continuous).fill(containerFill))
            .overlay(Capsule(style: .continuous).stroke(containerStroke, lineWidth: 0.85))
            .help("实音：低延迟扒谱（适合纯钢琴）；律动：频谱连续呼吸（适合流行混音）")

            Button(action: onToggleVocalCut) {
                HStack(spacing: 3) {
                    Image(systemName: vocalCut ? "person.slash.fill" : "person.fill")
                        .font(.system(size: 10, weight: .semibold))
                    Text("去人声")
                        .font(.system(size: 11, weight: vocalCut ? .semibold : .medium))
                }
                .foregroundStyle(
                    vocalCut
                        ? Color(red: 0.96, green: 0.66, blue: 0.16)
                        : (isDark ? Color.white.opacity(0.72) : Color.black.opacity(0.62))
                )
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Capsule(style: .continuous).fill(vocalFill))
                .overlay(Capsule(style: .continuous).stroke(vocalStroke, lineWidth: vocalCut ? 1.1 : 0.85))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .focusEffectDisabled()
            .help("自适应 Mid/Side 立体声去人声（单声道或纯钢琴曲自动保留原信号）")
        }
    }
}

struct DockSettingsMenuControlsView: View {
    @ObservedObject var state: DockMenuState
    var onSelectStyle: (VisualStyle) -> Void
    var onSelectPianoMode: (PianoMode) -> Void
    var onToggleVocalCut: () -> Void
    var onToggleEnabled: () -> Void
    var onChangeOpacity: (Double) -> Void
    var onClose: () -> Void

    var body: some View {
        ZStack {
            // Thin translucent scrim ensures crisp pill legibility while keeping live waves/sand/piano vivid underneath.
            LinearGradient(
                colors: state.isDark
                    ? [Color.black.opacity(0.32), Color.black.opacity(0.18)]
                    : [Color.white.opacity(0.42), Color.white.opacity(0.24)],
                startPoint: .top,
                endPoint: .bottom
            )

            HStack(spacing: 8) {
                // Game-style horizontal style picker
                HStack(spacing: 6) {
                    ForEach(VisualStyle.allCases) { style in
                        StylePillButton(
                            style: style,
                            isSelected: state.selectedStyle == style,
                            isHovered: state.hoverStyle == style,
                            isDark: state.isDark,
                            onSelect: { onSelectStyle(style) },
                            onHoverChange: { inside in
                                withAnimation(.easeOut(duration: 0.12)) {
                                    if inside {
                                        state.hoverStyle = style
                                    } else if state.hoverStyle == style {
                                        state.hoverStyle = nil
                                    }
                                }
                            }
                        )
                    }
                }

                if state.selectedStyle == .piano {
                    PianoInlineOptionsBar(
                        mode: state.pianoMode,
                        vocalCut: state.pianoVocalCut,
                        isDark: state.isDark,
                        onSelectMode: onSelectPianoMode,
                        onToggleVocalCut: onToggleVocalCut
                    )
                }

                Spacer(minLength: 8)

                // Compact enable/disable pill
                PowerCircleButton(isEnabled: state.isPoweredOn, action: onToggleEnabled)

                // Slim opacity slider
                HStack(spacing: 5) {
                    Image(systemName: "circle.lefthalf.filled")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(state.isDark ? Color.white.opacity(0.86) : Color.black.opacity(0.74))
                    SlimCapsuleSlider(
                        value: Binding(
                            get: { state.opacity },
                            set: { onChangeOpacity($0) }
                        ),
                        isDark: state.isDark
                    )
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule(style: .continuous)
                        .fill(state.isDark ? Color.black.opacity(0.52) : Color.white.opacity(0.84))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(state.isDark ? Color.white.opacity(0.22) : Color.black.opacity(0.10), lineWidth: 0.85)
                )
                .help("透明度")

                // Done / exit back to native Dock
                CloseCircleButton(isDark: state.isDark, action: onClose)
            }
            .padding(.horizontal, 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: state.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: state.cornerRadius, style: .continuous)
                .stroke(
                    state.isDark ? Color.white.opacity(0.26) : Color.white.opacity(0.78),
                    lineWidth: 1.0
                )
        )
    }
}

final class DockMenuOverlayController {
    let state = DockMenuState()
    private let settings: SettingsStore
    private static let controlsWidth: CGFloat = 106
    private let bubbleWindow: NSPanel
    private let menuWindow: KeyablePanel
    private let menuBackdropView: NSVisualEffectView
    let previewWaterView: DockWaterView
    private let menuControlsHost: FirstMouseHostingView<DockSettingsMenuControlsView>

    private var lastDockFrame: NSRect = .zero
    private var leaveZoneSince: TimeInterval?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var isAnimatingClose = false
    private var didOverridePresentation = false
    private var previousPresentationOptions: NSApplication.PresentationOptions = []

    var onMenuVisibilityChanged: ((Bool) -> Void)?
    var onSelectStyle: ((VisualStyle) -> Void)?
    var onToggleEnabled: (() -> Void)?

    var isMenuOpen: Bool { state.isMenuOpen }
    /// Click-only preview: hovering style pills gives subtle button feedback without switching the background preview.
    var activePreviewStyle: VisualStyle? { nil }

    init(settings: SettingsStore) {
        self.settings = settings
        state.selectedStyle = settings.selectedStyle
        state.isPoweredOn = settings.isPoweredOn
        state.opacity = settings.opacity
        state.pianoMode = settings.pianoMode
        state.pianoVocalCut = settings.pianoVocalCut

        let dockLevel = Int(CGWindowLevelForKey(.dockWindow))
        let overlayLevel = NSWindow.Level(rawValue: dockLevel + 1)

        // Settings and power share one window and hover region.
        bubbleWindow = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: Self.controlsWidth, height: 68),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        bubbleWindow.level = overlayLevel
        bubbleWindow.isOpaque = false
        bubbleWindow.backgroundColor = .clear
        bubbleWindow.hasShadow = false
        bubbleWindow.ignoresMouseEvents = true
        bubbleWindow.isReleasedWhenClosed = false
        bubbleWindow.hidesOnDeactivate = false
        bubbleWindow.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]

        // 2. Game-style bottom settings menu replacing the Dock visually with live preview inside
        menuWindow = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 68),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        menuWindow.level = NSWindow.Level(rawValue: dockLevel + 2)
        menuWindow.isOpaque = false
        menuWindow.backgroundColor = .clear
        menuWindow.hasShadow = true
        menuWindow.ignoresMouseEvents = true
        menuWindow.isReleasedWhenClosed = false
        menuWindow.hidesOnDeactivate = false
        menuWindow.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        menuWindow.autorecalculatesKeyViewLoop = false

        let root = NSView(frame: NSRect(x: 0, y: 0, width: 720, height: 68))
        root.wantsLayer = true
        root.layer?.masksToBounds = true

        menuBackdropView = NSVisualEffectView(frame: root.bounds)
        menuBackdropView.autoresizingMask = [.width, .height]
        menuBackdropView.material = .hudWindow
        menuBackdropView.blendingMode = .behindWindow
        menuBackdropView.state = .active

        previewWaterView = DockWaterView(frame: root.bounds)
        previewWaterView.autoresizingMask = [.width, .height]
        previewWaterView.wantsLayer = true
        previewWaterView.trimTopOverhang = false

        let controlsView = DockSettingsMenuControlsView(
            state: state,
            onSelectStyle: { [weak settings] _ in _ = settings },
            onSelectPianoMode: { _ in },
            onToggleVocalCut: {},
            onToggleEnabled: {},
            onChangeOpacity: { _ in },
            onClose: {}
        )
        menuControlsHost = FirstMouseHostingView(rootView: controlsView)
        menuControlsHost.autoresizingMask = [.width, .height]
        menuControlsHost.frame = root.bounds

        root.addSubview(menuBackdropView)
        root.addSubview(previewWaterView)
        root.addSubview(menuControlsHost)
        menuWindow.contentView = root

        // Wire closures cleanly now that self is initialized.
        bubbleWindow.contentView = FirstMouseHostingView(rootView: DockQuickControls(
            state: state,
            onOpen: { [weak self] in self?.openMenu() },
            onToggleEnabled: { [weak self] in self?.togglePower() }
        ))
        menuControlsHost.rootView = DockSettingsMenuControlsView(
            state: state,
            onSelectStyle: { [weak self] style in
                guard let self else { return }
                self.state.selectedStyle = style
                self.settings.selectedStyle = style
                if !self.settings.effectsSuspended && !self.settings.wantsDockEffects {
                    self.settings.wantsDockEffects = true
                    self.state.isPoweredOn = true
                }
                self.previewWaterView.style = style
                self.previewWaterView.needsDisplay = true
                self.onSelectStyle?(style)
            },
            onSelectPianoMode: { [weak self] mode in
                guard let self else { return }
                self.state.pianoMode = mode
                self.settings.pianoMode = mode
            },
            onToggleVocalCut: { [weak self] in
                guard let self else { return }
                self.settings.pianoVocalCut.toggle()
                self.state.pianoVocalCut = self.settings.pianoVocalCut
            },
            onToggleEnabled: { [weak self] in self?.togglePower() },
            onChangeOpacity: { [weak self] val in
                guard let self else { return }
                self.state.opacity = val
                self.settings.opacity = val
            },
            onClose: { [weak self] in
                self?.closeMenu()
            }
        )
    }

    deinit {
        removeMonitors()
    }

    func hideAll() {
        removeMonitors()
        restorePresentationIfNeeded()
        leaveZoneSince = nil
        state.isBubbleVisible = false
        state.isBubbleHovered = false
        state.isMenuOpen = false
        state.hoverStyle = nil
        bubbleWindow.ignoresMouseEvents = true
        bubbleWindow.orderOut(nil)
        menuWindow.ignoresMouseEvents = true
        menuWindow.orderOut(nil)
    }

    private func restorePresentationIfNeeded() {
        guard didOverridePresentation else { return }
        didOverridePresentation = false
        NSApp.presentationOptions = previousPresentationOptions
    }

    private func togglePower() {
        settings.isPoweredOn.toggle()
        state.isPoweredOn = settings.isPoweredOn
        onToggleEnabled?()
    }

    private func syncSettings() {
        if state.selectedStyle != settings.selectedStyle { state.selectedStyle = settings.selectedStyle }
        if state.isPoweredOn != settings.isPoweredOn { state.isPoweredOn = settings.isPoweredOn }
        if state.opacity != settings.opacity { state.opacity = settings.opacity }
        if state.pianoMode != settings.pianoMode { state.pianoMode = settings.pianoMode }
        if state.pianoVocalCut != settings.pianoVocalCut { state.pianoVocalCut = settings.pianoVocalCut }
    }

    private func syncTheme() {
        let dark = (NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua)
        guard state.isDark != dark || menuBackdropView.appearance == nil else { return }
        state.isDark = dark
        let app = NSAppearance(named: dark ? .darkAqua : .aqua)
        menuBackdropView.appearance = app
        previewWaterView.appearance = app
        menuControlsHost.appearance = app
    }

    private func visibleDockRect(rawFrame: NSRect, cornerRadius: CGFloat) -> (rect: NSRect, radius: CGFloat, screen: NSRect) {
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(rawFrame) }) ?? NSScreen.main
        let vis = screen?.visibleFrame ?? rawFrame
        let overhang = min(12.0, max(0.0, rawFrame.maxY - vis.minY))
        let h = max(48.0, rawFrame.height - overhang)
        let r = min(cornerRadius, h * 0.5)
        return (NSRect(x: rawFrame.minX, y: rawFrame.minY, width: rawFrame.width, height: h), r, screen?.frame ?? rawFrame)
    }

    static func controlsFrame(dock: NSRect, screen: NSRect) -> NSRect {
        // Keep both targets together above the last icon if the Dock fills the display.
        if dock.maxX + controlsWidth > screen.maxX {
            return NSRect(x: min(screen.maxX, dock.maxX) - controlsWidth, y: dock.maxY,
                          width: controlsWidth, height: 62)
        }
        return NSRect(x: dock.maxX, y: dock.minY, width: controlsWidth, height: dock.height)
    }

    func tick(now: TimeInterval, dockFrame: NSRect, cornerRadius: CGFloat, isDockHidden: Bool, unlocked: Bool) {
        guard unlocked else {
            if state.isBubbleVisible || state.isMenuOpen {
                hideAll()
            }
            return
        }

        // Keep the open menu anchored even if an auto-hidden Dock temporarily retracts underneath it.
        if state.isMenuOpen {
            syncTheme()
            syncSettings()
            return
        }

        guard !isDockHidden && dockFrame.width > 40 else {
            if state.isBubbleVisible {
                hideAll()
            }
            return
        }

        // Avoid screen lookups and SwiftUI changes while far from either placement.
        let mouse = NSEvent.mouseLocation
        let reach = Self.controlsWidth + 4
        guard state.isBubbleVisible || (abs(mouse.x - dockFrame.maxX) <= reach
            && mouse.y >= dockFrame.minY - 8 && mouse.y <= dockFrame.maxY + 68)
        else { return }
        lastDockFrame = dockFrame

        let (visDock, bodyRadius, screen) = visibleDockRect(rawFrame: dockFrame, cornerRadius: cornerRadius)
        let bubbleRect = Self.controlsFrame(dock: visDock, screen: screen)
        let inRightDockEdge = mouse.x >= visDock.maxX - 64 && mouse.x <= visDock.maxX + 4 &&
            mouse.y >= visDock.minY - 8 && mouse.y <= visDock.maxY + 8
        let inBubble = bubbleRect.insetBy(dx: -4, dy: -4).contains(mouse)

        if inRightDockEdge || inBubble {
            syncTheme()
            if state.isPoweredOn != settings.isPoweredOn { state.isPoweredOn = settings.isPoweredOn }
            if state.cornerRadius != bodyRadius { state.cornerRadius = bodyRadius }
            if bubbleWindow.frame != bubbleRect {
                bubbleWindow.setFrame(bubbleRect, display: true, animate: false)
            }
            leaveZoneSince = nil
            if !state.isBubbleVisible {
                bubbleWindow.orderFrontRegardless()
                bubbleWindow.ignoresMouseEvents = false
                withAnimation(.spring(response: 0.30, dampingFraction: 0.76)) {
                    state.isBubbleVisible = true
                }
            }
        } else if state.isBubbleVisible {
            if leaveZoneSince == nil {
                leaveZoneSince = now
            } else if (now - (leaveZoneSince ?? now)) >= 0.28 {
                leaveZoneSince = nil
                state.isBubbleHovered = false
                withAnimation(.easeIn(duration: 0.18)) {
                    state.isBubbleVisible = false
                }
                bubbleWindow.ignoresMouseEvents = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { [weak self] in
                    guard let self, !self.state.isBubbleVisible else { return }
                    self.bubbleWindow.orderOut(nil)
                }
            }
        }
    }

    func updatePreviewFrame(
        frontHeights: [Float],
        backHeights: [Float],
        foam: [Float],
        particles: [WaterParticle],
        sandGrains: [SandGrain],
        pianoKeys: [Float],
        pour: PourSnapshot,
        visualConfig: VisualConfig,
        style: VisualStyle,
        opacity: CGFloat,
        visibility: CGFloat
    ) {
        guard state.isMenuOpen && !isAnimatingClose else { return }
        previewWaterView.cornerRadius = state.cornerRadius
        previewWaterView.frontHeights = frontHeights
        previewWaterView.backHeights = backHeights
        previewWaterView.foam = foam
        previewWaterView.particles = particles
        previewWaterView.sandGrains = sandGrains
        previewWaterView.pianoKeys = pianoKeys
        previewWaterView.pour = pour
        previewWaterView.visualConfig = visualConfig
        previewWaterView.style = style
        previewWaterView.opacityScale = opacity
        previewWaterView.visibility = visibility
        previewWaterView.needsDisplay = true
        previewWaterView.layer?.setNeedsDisplay()
    }

    func openMenu() {
        guard !state.isMenuOpen, lastDockFrame.width > 40 else { return }
        isAnimatingClose = false
        syncTheme()
        let (visDock, bodyRadius, _) = visibleDockRect(rawFrame: lastDockFrame, cornerRadius: state.cornerRadius)
        let screen = NSScreen.screens.first(where: { $0.frame.intersects(visDock) }) ?? NSScreen.main
        let scrVis = screen?.visibleFrame ?? visDock
        let menuW = min(max(200, scrVis.width - 24), max(visDock.width, 860))
        let menuH = max(56.0, visDock.height)
        let centeredX = max(scrVis.minX + 12, min(scrVis.maxX - 12 - menuW, visDock.midX - menuW * 0.5))
        let targetMenuRect = NSRect(x: centeredX, y: visDock.minY, width: menuW, height: menuH)

        state.isBubbleVisible = false
        state.isBubbleHovered = false
        bubbleWindow.ignoresMouseEvents = true
        bubbleWindow.orderOut(nil)

        syncSettings()
        state.hoverStyle = nil
        state.isMenuOpen = true

        menuWindow.setFrame(targetMenuRect, display: true, animate: false)
        menuWindow.contentView?.layer?.cornerRadius = bodyRadius
        menuBackdropView.wantsLayer = true
        menuBackdropView.layer?.cornerRadius = bodyRadius
        menuBackdropView.layer?.masksToBounds = true
        menuWindow.alphaValue = 0.0
        menuWindow.ignoresMouseEvents = false
        menuWindow.makeKeyAndOrderFront(nil)
        menuWindow.makeFirstResponder(nil)
        NSApp.activate(ignoringOtherApps: true)
        if !didOverridePresentation {
            previousPresentationOptions = NSApp.presentationOptions
            didOverridePresentation = true
        }
        // Retract the native macOS Dock cleanly while the menu is open so Dock icon-name tooltips disappear.
        NSApp.presentationOptions = [.autoHideDock]

        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            menuWindow.animator().alphaValue = 1.0
        }

        installMonitors()
        onMenuVisibilityChanged?(true)
    }

    func closeMenu() {
        guard state.isMenuOpen, !isAnimatingClose else { return }
        isAnimatingClose = true
        removeMonitors()
        restorePresentationIfNeeded()
        state.hoverStyle = nil
        menuWindow.ignoresMouseEvents = true

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            menuWindow.animator().alphaValue = 0.0
        }, completionHandler: { [weak self] in
            guard let self else { return }
            self.isAnimatingClose = false
            self.state.isMenuOpen = false
            self.menuWindow.orderOut(nil)
            self.onMenuVisibilityChanged?(false)
        })
    }

    private func installMonitors() {
        removeMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.state.isMenuOpen else { return }
            let mouse = NSEvent.mouseLocation
            if !self.menuWindow.frame.contains(mouse) {
                self.closeMenu()
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53, self?.state.isMenuOpen == true { // Esc
                self?.closeMenu()
                return nil
            }
            return event
        }
    }

    private func removeMonitors() {
        if let m = globalClickMonitor {
            NSEvent.removeMonitor(m)
            globalClickMonitor = nil
        }
        if let m = localKeyMonitor {
            NSEvent.removeMonitor(m)
            localKeyMonitor = nil
        }
    }
}
