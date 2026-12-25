import AppKit
import SwiftUI
import ServiceManagement

struct ControlPopoverView: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var state: AppStatusModel
    @ObservedObject var updater: UpdaterController
    var onCheckUpdates: () -> Void
    var onQuit: () -> Void

    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    private var appVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.6"
        return "v\(short)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("DockWater")
                            .font(.system(size: 13, weight: .semibold))
                        Text(appVersion)
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    Text(state.audioStatus.label)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("", isOn: $settings.isEnabled)
                    .labelsHidden()
                    .toggleStyle(.switch)
                    .controlSize(.small)
            }

            Divider()

            // Style selector (extensible; currently Ocean Wave only)
            VStack(alignment: .leading, spacing: 7) {
                Text("样式")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)

                ForEach(VisualStyle.allCases) { style in
                    Button {
                        settings.selectedStyle = style
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "water.waves")
                                .font(.system(size: 12))
                                .foregroundStyle(settings.selectedStyle == style ? Color.accentColor : Color.secondary)
                            Text(style.displayName)
                                .font(.system(size: 12, weight: settings.selectedStyle == style ? .medium : .regular))
                                .foregroundStyle(.primary)
                            Spacer()
                            if settings.selectedStyle == style {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(settings.selectedStyle == style ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(settings.selectedStyle == style ? Color.accentColor.opacity(0.35) : Color.clear, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            // Check for updates
            Button {
                onCheckUpdates()
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11))
                    Text("检查更新")
                        .font(.system(size: 12))
                    Spacer()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.secondary.opacity(0.08))
                )
            }
            .buttonStyle(.plain)
            .disabled(!updater.canCheckForUpdates)

            Divider()

            // Minimal footer
            HStack {
                Toggle("开机启动", isOn: $launchAtLogin)
                    .font(.system(size: 11))
                    .onChange(of: launchAtLogin) { _, newValue in
                        do {
                            if newValue {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                Spacer()
                Button("退出") {
                    onQuit()
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 240)
        .onAppear {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }
}

final class AppStatusModel: ObservableObject {
    @Published var audioStatus: AudioTapStatus = .idle
    @Published var trackingState: DockTrackingState = .needsPermission
    @Published var dockSizeText: String = "—"
}

final class StatusBarController: NSObject, NSWindowDelegate {
    private let statusItem: NSStatusItem
    private let panel: NSPanel
    private let hostingController: NSHostingController<AnyView>
    private let isLocked: () -> Bool
    private let onShowGate: () -> Void
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var anchorTopY: CGFloat = 0
    private var anchorMidX: CGFloat = 0
    private var activeScreenFrame: NSRect = .zero

    init(
        settings: SettingsStore,
        state: AppStatusModel,
        updater: UpdaterController,
        isLocked: @escaping () -> Bool,
        onShowGate: @escaping () -> Void,
        onCheckUpdates: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.isLocked = isLocked
        self.onShowGate = onShowGate
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        let view = ControlPopoverView(
            settings: settings,
            state: state,
            updater: updater,
            onCheckUpdates: onCheckUpdates,
            onQuit: onQuit
        )

        hostingController = NSHostingController(rootView: AnyView(view))
        if #available(macOS 13.0, *) {
            hostingController.sizingOptions = .preferredContentSize
        }

        // Anchored frameless floating panel positioned directly beneath the menu bar icon.
        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 220),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle, .fullScreenAuxiliary]

        let bgView = NSVisualEffectView()
        bgView.material = .popover
        bgView.blendingMode = .behindWindow
        bgView.state = .active
        bgView.wantsLayer = true
        bgView.layer?.cornerRadius = 14
        bgView.layer?.cornerCurve = .continuous
        bgView.layer?.masksToBounds = true
        bgView.layer?.borderWidth = 0.5
        bgView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor

        let contentView = hostingController.view
        contentView.translatesAutoresizingMaskIntoConstraints = false
        bgView.addSubview(contentView)
        NSLayoutConstraint.activate([
            contentView.leadingAnchor.constraint(equalTo: bgView.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: bgView.trailingAnchor),
            contentView.topAnchor.constraint(equalTo: bgView.topAnchor),
            contentView.bottomAnchor.constraint(equalTo: bgView.bottomAnchor)
        ])

        panel.contentView = bgView
        super.init()
        panel.delegate = self

        if let button = statusItem.button {
            let icon = NSImage(systemSymbolName: "water.waves", accessibilityDescription: "DockWater")
                ?? NSImage(systemSymbolName: "waveform", accessibilityDescription: "DockWater")
            icon?.isTemplate = true
            button.image = icon
            button.target = self
            button.action = #selector(togglePopover)
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelContentDidResize),
            name: NSView.frameDidChangeNotification,
            object: contentView
        )
        contentView.postsFrameChangedNotifications = true
    }

    deinit {
        removeMonitors()
        NotificationCenter.default.removeObserver(self)
    }

    func closePopover() {
        panel.orderOut(nil)
        removeMonitors()
    }

    func windowDidResignKey(_ notification: Notification) {
        closePopover()
    }

    @objc private func panelContentDidResize() {
        guard panel.isVisible else { return }
        repositionPanelKeepingTopPinned()
    }

    @objc private func togglePopover() {
        if isLocked() {
            onShowGate()
            return
        }
        if panel.isVisible {
            closePopover()
            return
        }
        showPanel()
    }

    private func showPanel() {
        guard let button = statusItem.button, let buttonWin = button.window else { return }
        let rectInWin = button.convert(button.bounds, to: nil)
        let anchorRect = buttonWin.convertToScreen(rectInWin)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: anchorRect.midX, y: anchorRect.midY)) }) ?? NSScreen.main

        activeScreenFrame = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let menuBottom = min(anchorRect.minY, activeScreenFrame.maxY)
        anchorTopY = menuBottom - 6
        anchorMidX = anchorRect.midX

        hostingController.view.layoutSubtreeIfNeeded()
        let fit = hostingController.view.fittingSize
        let targetSize = NSSize(width: max(240, fit.width), height: max(160, fit.height))
        applyFrame(size: targetSize)

        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        installMonitors()
    }

    private func repositionPanelKeepingTopPinned() {
        let fit = hostingController.view.fittingSize
        let targetSize = NSSize(width: max(240, fit.width), height: max(160, fit.height))
        if abs(panel.frame.width - targetSize.width) > 0.5 || abs(panel.frame.height - targetSize.height) > 0.5 {
            applyFrame(size: targetSize)
        }
    }

    private func applyFrame(size: NSSize) {
        let margin: CGFloat = 8
        let minX = activeScreenFrame.minX + margin
        let maxX = activeScreenFrame.maxX - size.width - margin
        let x = min(maxX, max(minX, anchorMidX - size.width * 0.5))
        let y = max(activeScreenFrame.minY + margin, anchorTopY - size.height)
        panel.setFrame(NSRect(x: round(x), y: round(y), width: round(size.width), height: round(size.height)), display: true)
    }

    private func installMonitors() {
        removeMonitors()
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.panel.isVisible else { return }
            let pt = NSEvent.mouseLocation
            if !self.panel.frame.contains(pt) {
                self.closePopover()
            }
        }
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 { // Escape
                self?.closePopover()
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
