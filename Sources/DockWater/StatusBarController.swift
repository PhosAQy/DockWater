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
                    Text("DockWater")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Text(appVersion)
                        .font(.system(size: 10).monospacedDigit())
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Toggle("总开关", isOn: $settings.isPoweredOn)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .font(.system(size: 11))
                    .help("一起关闭 Dock 动效和歌词，再次开启时恢复原来的选择")
            }

            Divider()

            // Water styles share the first row.
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text("样式")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Toggle("Dock 动效", isOn: $settings.wantsDockEffects)
                        .font(.system(size: 11))
                }

                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 8) {
                    ForEach(VisualStyle.allCases) { style in
                        let isSelected = (settings.selectedStyle == style)
                        let tint: Color = {
                            switch style {
                            case .clearWater: return Color(red: 0.56, green: 0.66, blue: 0.78)
                            case .albumWave: return Color(red: 0.60, green: 0.36, blue: 0.95)
                            case .ocean: return Color(red: 0.08, green: 0.52, blue: 0.96)
                            case .honey: return Color(red: 0.90, green: 0.66, blue: 0.12)
                            case .dune: return Color(red: 0.74, green: 0.58, blue: 0.40)
                            case .piano: return Color(red: 0.88, green: 0.64, blue: 0.22)
                            }
                        }()
                        Button {
                            settings.selectedStyle = style
                        } label: {
                            VStack(spacing: 6) {
                                if style == .piano {
                                    MiniPianoSwatch(selected: isSelected, accent: tint)
                                } else {
                                    Image(systemName: style.symbolName)
                                        .font(.system(size: 15, weight: .medium))
                                        .foregroundStyle(isSelected ? tint : .secondary)
                                        .frame(height: 18)
                                }
                                Text(style.displayName)
                                    .font(.system(size: 12, weight: isSelected ? .semibold : .regular))
                                    .foregroundStyle(isSelected ? .primary : .secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(isSelected ? tint.opacity(0.16) : Color.secondary.opacity(0.06))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(isSelected ? tint.opacity(0.58) : Color.secondary.opacity(0.14), lineWidth: isSelected ? 1.2 : 0.7)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                if settings.selectedStyle == .albumWave {
                    Text("唱片默认半露 · 悬停展开，暂停抬针")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }

                if settings.selectedStyle == .piano {
                    HStack(spacing: 8) {
                        Picker("", selection: $settings.pianoMode) {
                            ForEach(PianoMode.allCases) { m in
                                Text(m.displayName).tag(m)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .controlSize(.small)

                        Toggle("去人声", isOn: $settings.pianoVocalCut)
                            .toggleStyle(.switch)
                            .controlSize(.mini)
                            .font(.system(size: 10.5))
                            .help("自适应 Mid/Side 立体声去人声（单声道或纯钢琴自动保留原信号）")
                    }
                    .padding(.horizontal, 2)
                }
            }
            .disabled(settings.effectsSuspended)

            Divider()

            LyricSettingsView(settings: settings, state: state)
                .disabled(settings.effectsSuspended)

            // Utility action row: visually distinct from the style cards above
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
            }

            Divider()

            // Footer: Check for updates (compact native button) + Quit
            HStack(spacing: 8) {
                Button {
                    onCheckUpdates()
                } label: {
                    Label("检查更新", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 11))
                }
                .controlSize(.small)
                .disabled(!updater.canCheckForUpdates)

                Spacer()

                Button("退出") {
                    onQuit()
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 248)
        .onAppear {
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }
}

struct LyricSettingsView: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var state: AppStatusModel
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Toggle("刘海左侧歌词", isOn: $settings.wantsLyrics)
                    .help("悬停歌词可控制网易云音乐。仅向网易云发送歌曲编号。")
                Spacer()
                Button {
                    expanded.toggle()
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 22, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(expanded ? "收起歌词设置" : "展开歌词设置")
                .help("歌词设置")
            }
            if expanded {
                if settings.lyricsActive {
                    Text(state.lyricStatus)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Label(settings.lyricOutputName ?? "等待输出设备", systemImage: "speaker.wave.2")
                    .lineLimit(1)
                    .truncationMode(.middle)
                HStack(spacing: 4) {
                    Button("提前 50 ms") { settings.setLyricOffset(offset + 50) }
                        .disabled(offset >= SettingsStore.lyricOffsetLimit)
                    Text(offset > 0 ? "+\(offset) ms" : "\(offset) ms")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .frame(maxWidth: .infinity)
                        .lineLimit(1)
                    Button("延后 50 ms") { settings.setLyricOffset(offset - 50) }
                        .disabled(offset <= -SettingsStore.lyricOffsetLimit)
                }
                .controlSize(.mini)
                .disabled(settings.lyricOutputName == nil)
                HStack {
                    Text("按输出设备自动保存")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("重置") { settings.setLyricOffset(0) }
                        .buttonStyle(.link)
                        .disabled(offset == 0)
                        .help("恢复此设备的默认同步")
                }
                .font(.system(size: 10))
            }
        }
        .font(.system(size: 11))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var offset: Int { settings.lyricOffsetMS }
}

final class AppStatusModel: ObservableObject {
    @Published var lyricStatus = "等待网易云音乐播放"
    @Published var audioStatus: AudioTapStatus = .idle
    @Published var trackingState: DockTrackingState = .needsPermission
    @Published var dockSizeText: String = "—"
}

private struct MiniPianoSwatch: View {
    let selected: Bool
    let accent: Color

    var body: some View {
        ZStack(alignment: .topLeading) {
            HStack(spacing: 1) {
                ForEach(0..<5, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                        .fill(i == 2 && selected ? accent.opacity(0.85) : Color.primary.opacity(selected ? 0.78 : 0.42))
                        .frame(width: 6, height: 18)
                }
            }
            HStack(spacing: 3.2) {
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Color.black.opacity(0.85))
                    .frame(width: 3.8, height: 10.5)
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Color.black.opacity(0.85))
                    .frame(width: 3.8, height: 10.5)
                Spacer().frame(width: 3.8)
                RoundedRectangle(cornerRadius: 1, style: .continuous)
                    .fill(Color.black.opacity(0.85))
                    .frame(width: 3.8, height: 10.5)
            }
            .padding(.leading, 4.2)
        }
        .frame(width: 34, height: 18)
        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
    }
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
