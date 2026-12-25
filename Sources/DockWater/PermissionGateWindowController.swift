import AppKit
import SwiftUI

final class PermissionGateModel: ObservableObject {
    @Published var axGranted: Bool = false
    @Published var axDidDropIntoSettings: Bool = false
    @Published var ignoredMoveWarning: Bool = false

    @Published var audioTapStarted: Bool = false
    @Published var audioSignalDetected: Bool = false
    @Published var audioLevel: Float = 0
    @Published var audioStatusText: String = "尚未请求"
    @Published var audioErrorText: String? = nil
    @Published var audioUserConfirmed: Bool = false
    @Published var audioOpenedSettings: Bool = false

    // Step 3: Liquid Glass transparency check (macOS 26/27 NSGlassTintAmount + Reduce Transparency)
    @Published var reduceTransparencyEnabled: Bool = false
    @Published var glassTintAmount: Double? = nil // 0.0 = most transparent (Clear), 1.0 = most tinted
    @Published var glassSkipConfirmed: Bool = false

    // Live System Settings window tracking
    @Published var isSettingsWindowVisible: Bool = false
    @Published var compactArrowPointsUp: Bool = false

    var bundleURL: URL = Bundle.main.bundleURL

    var isTranslocated: Bool {
        bundleURL.path.contains("/AppTranslocation/")
    }

    var isInApplications: Bool {
        let path = bundleURL.path
        return path.hasPrefix("/Applications/") || path.hasPrefix(NSHomeDirectory() + "/Applications/")
    }

    var needsMoveToApplications: Bool {
        (isTranslocated || !isInApplications) && !ignoredMoveWarning
    }

    var audioReady: Bool {
        audioTapStarted && (audioSignalDetected || audioUserConfirmed)
    }

    var glassIsClear: Bool {
        if reduceTransparencyEnabled { return false }
        guard let tint = glassTintAmount else { return true }
        return tint <= 0.05
    }

    var glassReady: Bool {
        !reduceTransparencyEnabled && (glassIsClear || glassSkipConfirmed)
    }

    var canEnterApp: Bool {
        axGranted && audioReady && glassReady
    }
}

/// Queries the live bounds of macOS System Settings without requiring Accessibility permission.
private enum SystemSettingsWindowTracker {
    struct WindowInfo {
        let frame: NSRect
        let visibleFrame: NSRect
    }

    static func currentWindow() -> WindowInfo? {
        guard let settingsApp = NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.apple.systempreferences"
        ).first else {
            return nil
        }
        let pid = settingsApp.processIdentifier
        let opts: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(opts, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        guard let primaryHeight = NSScreen.screens.first?.frame.height else {
            return nil
        }

        var bestFrame: NSRect?
        var bestArea: CGFloat = 0

        for win in list {
            guard (win[kCGWindowOwnerPID as String] as? Int32) == pid else { continue }
            let layer = (win[kCGWindowLayer as String] as? Int) ?? -1
            guard layer == 0 else { continue }
            guard let boundsDict = win[kCGWindowBounds as String] as? NSDictionary,
                  let qRect = CGRect(dictionaryRepresentation: boundsDict) else {
                continue
            }
            guard qRect.width >= 420 && qRect.height >= 300 else { continue }
            let area = qRect.width * qRect.height
            if area > bestArea {
                bestArea = area
                let appKitY = primaryHeight - qRect.origin.y - qRect.height
                bestFrame = NSRect(x: qRect.origin.x, y: appKitY, width: qRect.width, height: qRect.height)
            }
        }

        guard let frame = bestFrame else { return nil }
        let center = NSPoint(x: frame.midX, y: frame.midY)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(center) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let visibleFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return WindowInfo(frame: frame, visibleFrame: visibleFrame)
    }
}

/// Native AppKit drag source exposing the exact `DockWater.app` file URL
/// so users can drag the app icon straight into System Settings → Accessibility.
private struct DraggableAppChip: NSViewRepresentable {
    let appURL: URL
    var waitingForToggle: Bool
    var onDragFinished: (NSPoint, NSDragOperation) -> Void

    func makeNSView(context: Context) -> DraggableAppNSView {
        DraggableAppNSView(
            appURL: appURL,
            waitingForToggle: waitingForToggle,
            onDragFinished: onDragFinished
        )
    }

    func updateNSView(_ nsView: DraggableAppNSView, context: Context) {
        if nsView.appURL != appURL {
            nsView.appURL = appURL
        }
        if nsView.waitingForToggle != waitingForToggle {
            nsView.waitingForToggle = waitingForToggle
        }
        nsView.onDragFinished = onDragFinished
    }
}

private final class DraggableAppNSView: NSView, NSDraggingSource {
    var appURL: URL {
        didSet {
            cachedIcon = nil
            needsDisplay = true
        }
    }
    var waitingForToggle: Bool {
        didSet { needsDisplay = true }
    }
    var onDragFinished: (NSPoint, NSDragOperation) -> Void

    private var cachedIcon: NSImage?
    private var dragStartPoint: NSPoint?
    private var isCursorPushed = false

    init(
        appURL: URL,
        waitingForToggle: Bool,
        onDragFinished: @escaping (NSPoint, NSDragOperation) -> Void
    ) {
        self.appURL = appURL
        self.waitingForToggle = waitingForToggle
        self.onDragFinished = onDragFinished
        super.init(frame: .zero)
        toolTip = "按住拖进系统设置「辅助功能」列表"
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // Keep dragging the chip as a file drag rather than moving the floating strip.
    override var mouseDownCanMoveWindow: Bool { false }

    private func iconImage() -> NSImage {
        if let cachedIcon { return cachedIcon }
        let icon = (NSApp.applicationIconImage?.copy() as? NSImage)
            ?? (NSWorkspace.shared.icon(forFile: appURL.path).copy() as? NSImage)
            ?? NSImage()
        cachedIcon = icon
        return icon
    }

    private func pushClosedHandIfNeeded() {
        guard !isCursorPushed else { return }
        NSCursor.closedHand.push()
        isCursorPushed = true
    }

    private func popCursorIfNeeded() {
        guard isCursorPushed else { return }
        NSCursor.pop()
        isCursorPushed = false
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            popCursorIfNeeded()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }

    override func draw(_ dirtyRect: NSRect) {
        let accent: NSColor = waitingForToggle ? .systemOrange : .controlAccentColor
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
        accent.withAlphaComponent(waitingForToggle ? 0.14 : 0.12).setFill()
        path.fill()
        accent.withAlphaComponent(waitingForToggle ? 0.65 : 0.58).setStroke()
        path.lineWidth = 1.25
        path.setLineDash([4, 3], count: 2, phase: 0)
        path.stroke()

        let icon = iconImage()
        let iconSize: CGFloat = 28
        let iconRect = NSRect(x: 9, y: (bounds.height - iconSize) * 0.5, width: iconSize, height: iconSize)
        icon.draw(in: iconRect)

        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.labelColor
        ]
        let subAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10),
            .foregroundColor: NSColor.secondaryLabelColor
        ]
        let textX: CGFloat = 9 + iconSize + 7
        ("DockWater.app" as NSString).draw(at: NSPoint(x: textX, y: bounds.height * 0.5), withAttributes: titleAttrs)
        let subText = waitingForToggle ? "可再次拖入" : "按住拖入列表"
        (subText as NSString).draw(at: NSPoint(x: textX, y: bounds.height * 0.5 - 14.5), withAttributes: subAttrs)
    }

    override func mouseDown(with event: NSEvent) {
        dragStartPoint = convert(event.locationInWindow, from: nil)
        pushClosedHandIfNeeded()
    }

    override func mouseUp(with event: NSEvent) {
        dragStartPoint = nil
        popCursorIfNeeded()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStartPoint else { return }
        let cur = convert(event.locationInWindow, from: nil)
        guard hypot(cur.x - start.x, cur.y - start.y) > 3 else { return }
        dragStartPoint = nil

        let draggingItem = NSDraggingItem(pasteboardWriter: appURL as NSURL)
        let previewIcon = (iconImage().copy() as? NSImage) ?? iconImage()
        previewIcon.size = NSSize(width: 48, height: 48)
        let previewFrame = NSRect(x: cur.x - 24, y: cur.y - 24, width: 48, height: 48)
        draggingItem.setDraggingFrame(previewFrame, contents: previewIcon)

        beginDraggingSession(with: [draggingItem], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        popCursorIfNeeded()
        onDragFinished(screenPoint, operation)
    }
}

/// Single-row Grok-Bot-style floating onboarding strip driving all steps automatically:
/// Move-to-Applications (if needed) → Accessibility drag & toggle watch → Audio Tap → Liquid Glass check.
struct OnboardingStripView: View {
    @ObservedObject var model: PermissionGateModel
    var onOpenAXSettings: () -> Void
    var onRevealApp: () -> Void
    var onOpenApplications: () -> Void
    var onIgnoreMoveWarning: () -> Void
    var onRequestAudio: () -> Void
    var onOpenAudioSettings: () -> Void
    var onOpenAppearanceSettings: () -> Void
    var onOpenDisplaySettings: () -> Void
    var onRestartApp: () -> Void
    var onQuit: () -> Void

    @State private var bounce = false

    static let barWidth: CGFloat = 620
    static let barHeight: CGFloat = 70

    var body: some View {
        Group {
            if !model.axGranted {
                if model.needsMoveToApplications {
                    moveToApplicationsContent
                } else {
                    accessibilityContent
                }
            } else if !model.audioReady {
                audioContent
            } else {
                glassContent
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(width: Self.barWidth, height: Self.barHeight)
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(borderTint, lineWidth: 1)
        )
        .onAppear { bounce = true }
    }

    private var borderTint: Color {
        if !model.axGranted && (model.needsMoveToApplications || model.axDidDropIntoSettings) {
            return Color.orange.opacity(0.42)
        }
        if model.axGranted && model.audioReady && model.reduceTransparencyEnabled {
            return Color.red.opacity(0.45)
        }
        return Color.primary.opacity(0.14)
    }

    private var moveToApplicationsContent: some View {
        HStack(spacing: 11) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 20))
                .foregroundStyle(.orange)
                .frame(width: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(model.isTranslocated
                     ? "请先拖入「应用程序」再打开授权"
                     : "建议先移入「应用程序」目录")
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                Text("未在应用程序中运行，辅助功能列表可能找不到它")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                Button("打开应用程序", action: onOpenApplications)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.regular)

                Button(action: onRevealApp) {
                    Image(systemName: "folder")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 18, height: 18)
                }
                .controlSize(.regular)
                .help("在访达中显示 DockWater.app")

                Button("继续", action: onIgnoreMoveWarning)
                    .controlSize(.regular)

                closeButton
            }
        }
    }

    private var accessibilityContent: some View {
        let waiting = model.axDidDropIntoSettings
        let settingsOpen = model.isSettingsWindowVisible

        return HStack(spacing: 11) {
            DraggableAppChip(
                appURL: model.bundleURL,
                waitingForToggle: waiting,
                onDragFinished: { screenPoint, operation in
                    if operation != [] {
                        model.axDidDropIntoSettings = true
                        return
                    }
                    if let info = SystemSettingsWindowTracker.currentWindow(),
                       info.frame.insetBy(dx: -16, dy: -16).contains(screenPoint) {
                        model.axDidDropIntoSettings = true
                    }
                }
            )
            .frame(width: 150, height: 46)

            Image(systemName: settingsOpen
                  ? (model.compactArrowPointsUp ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                  : "gearshape.circle.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(waiting ? Color.orange : Color.accentColor)
                .offset(y: settingsOpen
                        ? (bounce ? (model.compactArrowPointsUp ? -3 : 3) : (model.compactArrowPointsUp ? 2 : -2))
                        : 0)
                .animation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true), value: bounce)

            VStack(alignment: .leading, spacing: 2) {
                Text(accessibilityTitle(waiting: waiting, settingsOpen: settingsOpen))
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(waiting ? Color.orange : Color.primary)
                    .lineLimit(1)
                Text(accessibilitySubtitle(waiting: waiting, settingsOpen: settingsOpen))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                if !settingsOpen {
                    Button("打开设置", action: onOpenAXSettings)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                } else if waiting {
                    Button(action: onRestartApp) {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 12, weight: .medium))
                            .frame(width: 18, height: 18)
                    }
                    .controlSize(.regular)
                    .help("若已打开开关仍未识别，点击重启 DockWater")
                }

                Button(action: onRevealApp) {
                    Image(systemName: "folder")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 18, height: 18)
                }
                .controlSize(.regular)
                .help("在访达中显示 DockWater.app")

                closeButton
            }
        }
    }

    private func accessibilityTitle(waiting: Bool, settingsOpen: Bool) -> String {
        if !settingsOpen {
            return "辅助功能设置已关闭，点右侧重新打开"
        }
        let dir = model.compactArrowPointsUp ? "上方" : "下方"
        if waiting {
            return "已拖入，请在\(dir)打开 DockWater 开关"
        }
        return "拖入\(dir)「辅助功能」列表"
    }

    private func accessibilitySubtitle(waiting: Bool, settingsOpen: Bool) -> String {
        if !settingsOpen {
            return "打开后把 DockWater.app 拖入列表并开启开关即可"
        }
        if waiting {
            return "未看到开关可再次拖入；开启后自动进入下一步"
        }
        return "无需点 + 搜索，松手后打开开关自动继续"
    }

    var audioContent: some View {
        let totalSteps = (model.glassIsClear && !model.reduceTransparencyEnabled) ? 2 : 3
        let hasError = (model.audioErrorText != nil)
        let dockedToAudioSettings = model.audioOpenedSettings && model.isSettingsWindowVisible

        return HStack(spacing: 11) {
            if hasError {
                stepBadge("2/\(totalSteps)", color: .orange)
            } else if dockedToAudioSettings {
                Image(systemName: model.compactArrowPointsUp ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Color.teal)
                    .offset(y: bounce ? (model.compactArrowPointsUp ? -3 : 3) : (model.compactArrowPointsUp ? 2 : -2))
                    .animation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true), value: bounce)
                    .frame(width: 42)
            } else {
                audioAllowMockPill
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(audioTitle(hasError: hasError, dockedToSettings: dockedToAudioSettings))
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(hasError ? Color.orange : Color.primary)
                        .lineLimit(1)
                    if !hasError {
                        miniEQIndicator
                    }
                }
                Text(audioSubtitle(hasError: hasError, dockedToSettings: dockedToAudioSettings))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                if hasError {
                    Button("重试", action: onRequestAudio)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                    Button("打开设置") {
                        model.audioOpenedSettings = true
                        onOpenAudioSettings()
                    }
                    .controlSize(.regular)
                } else {
                    if !dockedToAudioSettings {
                        Button("打开设置") {
                            model.audioOpenedSettings = true
                            onOpenAudioSettings()
                        }
                        .controlSize(.regular)
                        .help("若没看到系统弹窗或误点了拒绝，点此打开设置")
                    }
                    Button("我已允许") {
                        model.audioUserConfirmed = true
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.teal)
                    .controlSize(.regular)
                    .help("点完系统弹窗的「允许」后若当前没放歌，点此直接完成")
                }

                closeButton
            }
        }
    }

    private func audioTitle(hasError: Bool, dockedToSettings: Bool) -> String {
        if let err = model.audioErrorText {
            return err
        }
        if dockedToSettings {
            let dir = model.compactArrowPointsUp ? "上方" : "下方"
            return "在\(dir)「系统音频录制」中开启 DockWater"
        }
        return "在系统弹窗中点击「允许」"
    }

    private func audioSubtitle(hasError: Bool, dockedToSettings: Bool) -> String {
        if hasError {
            return "请检查音频输出设备，或打开设置开启权限后重试"
        }
        if dockedToSettings {
            return "开启后放歌自动完成；没放歌可点右侧「我已允许」"
        }
        return "放歌自动进入；没弹窗或误点拒绝请点「打开设置」"
    }

    private var audioAllowMockPill: some View {
        VStack(spacing: 2) {
            Text("系统弹窗")
                .font(.system(size: 8.5, weight: .medium))
                .foregroundStyle(.secondary)
            Text("允许")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 3)
                .background(Capsule().fill(Color.accentColor))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.secondary.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).stroke(Color.secondary.opacity(0.20), lineWidth: 0.8))
    }

    private var miniEQIndicator: some View {
        let lvl = CGFloat(min(1, max(0, model.audioLevel * 1.8)))
        return HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<3, id: \.self) { i in
                let scale: CGFloat = i == 1 ? 1.0 : (i == 0 ? 0.65 : 0.8)
                let baseH: CGFloat = i == 1 ? 7.5 : (i == 0 ? 4.0 : 5.5)
                let h = max(baseH, 3.0 + lvl * 10.0 * scale)
                Capsule()
                    .fill(lvl > 0.04 ? Color.green : Color.teal.opacity(0.45))
                    .frame(width: 2.5, height: min(12, h))
            }
        }
        .frame(height: 12, alignment: .bottom)
    }

    private var glassContent: some View {
        let tintPct = model.glassTintAmount.map { Int(round(max(0, min(1, $0)) * 100)) }
        return HStack(spacing: 11) {
            stepBadge("3/3", color: model.reduceTransparencyEnabled ? .red : .accentColor)

            VStack(alignment: .leading, spacing: 2) {
                Text(model.reduceTransparencyEnabled
                     ? "请关闭「降低透明度」"
                     : "把液态玻璃调至最透明（清透）")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(model.reduceTransparencyEnabled ? Color.red : Color.primary)
                    .lineLimit(1)
                Text(model.reduceTransparencyEnabled
                     ? "开启降低透明度时 Dock 为实心底色，无法透出水面"
                     : (tintPct.map { "当前着色度 \($0)%，拉至 0%（清透）后自动启动" } ?? "调至最透明后效果最清晰"))
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                if model.reduceTransparencyEnabled {
                    Button("打开显示设置", action: onOpenDisplaySettings)
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                } else {
                    Button("打开外观", action: onOpenAppearanceSettings)
                        .controlSize(.regular)
                    Button("跳过") {
                        model.glassSkipConfirmed = true
                    }
                    .controlSize(.regular)
                }

                closeButton
            }
        }
    }

    private func stepBadge(_ label: String, color: Color) -> some View {
        Text(label)
            .font(.system(size: 11, weight: .bold).monospacedDigit())
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Capsule().fill(color.opacity(0.15)))
            .frame(minWidth: 42)
    }

    private var closeButton: some View {
        Button(action: onQuit) {
            Image(systemName: "xmark")
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
        }
        .buttonStyle(.plain)
        .help("退出 DockWater")
    }
}

final class PermissionGateWindowController {
    private let panel: NSPanel
    let model: PermissionGateModel

    private var dockTimer: Timer?
    private var lastSettingsFrame: NSRect?
    private var didAutoOpenAX = false
    private var didAutoOpenGlass = false

    private let onGrantAX: () -> Void
    private let onOpenAppearanceSettings: () -> Void
    private let onOpenDisplaySettings: () -> Void

    init(
        model: PermissionGateModel,
        onGrantAX: @escaping () -> Void,
        onRevealApp: @escaping () -> Void,
        onOpenApplications: @escaping () -> Void,
        onRequestAudio: @escaping () -> Void,
        onOpenAudioSettings: @escaping () -> Void,
        onOpenAppearanceSettings: @escaping () -> Void,
        onOpenDisplaySettings: @escaping () -> Void,
        onRestartApp: @escaping () -> Void,
        onEnterApp: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.model = model
        self.onGrantAX = onGrantAX
        self.onOpenAppearanceSettings = onOpenAppearanceSettings
        self.onOpenDisplaySettings = onOpenDisplaySettings
        _ = onEnterApp

        let barSize = NSSize(
            width: OnboardingStripView.barWidth,
            height: OnboardingStripView.barHeight
        )
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: barSize),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        self.panel = panel

        let effect = NSVisualEffectView(frame: NSRect(origin: .zero, size: barSize))
        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.wantsLayer = true
        effect.layer?.cornerRadius = 16
        effect.layer?.masksToBounds = true
        effect.autoresizingMask = [.width, .height]

        let strip = OnboardingStripView(
            model: model,
            onOpenAXSettings: { [weak self] in
                self?.lastSettingsFrame = nil
                self?.onGrantAX()
            },
            onRevealApp: onRevealApp,
            onOpenApplications: onOpenApplications,
            onIgnoreMoveWarning: { [weak self] in
                guard let self else { return }
                self.model.ignoredMoveWarning = true
                self.lastSettingsFrame = nil
                self.didAutoOpenAX = true
                self.onGrantAX()
            },
            onRequestAudio: onRequestAudio,
            onOpenAudioSettings: onOpenAudioSettings,
            onOpenAppearanceSettings: onOpenAppearanceSettings,
            onOpenDisplaySettings: onOpenDisplaySettings,
            onRestartApp: onRestartApp,
            onQuit: onQuit
        )
        let hosting = NSHostingView(rootView: strip)
        hosting.frame = effect.bounds
        hosting.autoresizingMask = [.width, .height]
        effect.addSubview(hosting)
        panel.contentView = effect
    }

    deinit {
        dockTimer?.invalidate()
    }

    func show() {
        lastSettingsFrame = nil
        positionAtTopCenter()
        panel.orderFrontRegardless()
        startDockTimer()

        // Directly open System Settings → Accessibility when ready (no separate big onboarding window).
        if !model.axGranted && !model.needsMoveToApplications && !didAutoOpenAX {
            didAutoOpenAX = true
            onGrantAX()
        }
        tickDockToSettings()
    }

    func close() {
        stopDockTimer()
        panel.orderOut(nil)
    }

    var isVisible: Bool {
        panel.isVisible
    }

    private func startDockTimer() {
        guard dockTimer == nil else { return }
        dockTimer = Timer.scheduledTimer(withTimeInterval: 0.2, repeats: true) { [weak self] _ in
            self?.tickDockToSettings()
        }
    }

    private func stopDockTimer() {
        dockTimer?.invalidate()
        dockTimer = nil
    }

    private func positionAtTopCenter() {
        let screen = NSScreen.main?.visibleFrame ?? NSScreen.screens.first?.visibleFrame
        guard let visible = screen else { return }
        let barSize = panel.frame.size
        let x = visible.midX - barSize.width * 0.5
        let y = visible.maxY - barSize.height - 28
        panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }

    private func tickDockToSettings() {
        // When entering Step 3 (glass transparency), automatically open the relevant Settings pane once.
        if model.axGranted && model.audioReady && !model.glassReady && !didAutoOpenGlass {
            didAutoOpenGlass = true
            lastSettingsFrame = nil
            if model.reduceTransparencyEnabled {
                onOpenDisplaySettings()
            } else {
                onOpenAppearanceSettings()
            }
        }

        // Dock directly above (or below) System Settings whenever it is visible for Step 1, Step 2 (after clicking Open Settings), or Step 3.
        let wantsSettingsDock = (!model.axGranted && !model.needsMoveToApplications)
            || (model.axGranted && !model.audioReady && model.audioOpenedSettings)
            || (model.axGranted && model.audioReady && !model.glassReady)

        guard wantsSettingsDock, let info = SystemSettingsWindowTracker.currentWindow() else {
            if model.isSettingsWindowVisible {
                model.isSettingsWindowVisible = false
                model.compactArrowPointsUp = false
                lastSettingsFrame = nil
                positionAtTopCenter()
            }
            return
        }

        if !model.isSettingsWindowVisible {
            model.isSettingsWindowVisible = true
        }
        positionRelativeToSettings(info, force: false)
    }

    private func positionRelativeToSettings(_ info: SystemSettingsWindowTracker.WindowInfo, force: Bool) {
        if !force, let last = lastSettingsFrame, last == info.frame {
            return
        }
        lastSettingsFrame = info.frame

        let barSize = panel.frame.size
        let gap: CGFloat = 10
        let settings = info.frame
        let visible = info.visibleFrame

        // Align slightly toward System Settings' detail pane (past the ~220pt sidebar).
        let preferredCenterX = settings.minX + min(settings.width * 0.56, settings.width - barSize.width * 0.45)
        let x = min(
            max(preferredCenterX - barSize.width * 0.5, visible.minX + 12),
            visible.maxX - barSize.width - 12
        )

        let aboveY = settings.maxY + gap
        let belowY = settings.minY - gap - barSize.height
        let y: CGFloat
        let pointsUp: Bool

        if aboveY + barSize.height <= visible.maxY - 4 {
            y = aboveY
            pointsUp = false
        } else if belowY >= visible.minY + 4 {
            y = belowY
            pointsUp = true
        } else {
            y = visible.maxY - barSize.height - 8
            pointsUp = false
        }

        if model.compactArrowPointsUp != pointsUp {
            model.compactArrowPointsUp = pointsUp
        }
        panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }
}
