import AppKit
import SwiftUI
import ServiceManagement

struct ControlPopoverView: View {
    @ObservedObject var settings: SettingsStore
    @ObservedObject var state: AppStatusModel
    @ObservedObject var updater: UpdaterController
    var onRequestAX: () -> Void
    var onRetryAX: () -> Void
    var onCalibrationChange: () -> Void
    var onEditVisuals: () -> Void
    var onCheckUpdates: () -> Void
    var onRestart: () -> Void
    var onQuit: () -> Void

    @State private var showCalibration = false
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    private var appVersion: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.1.0"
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
                    Text(settings.demoMode ? "试音波形预览中" : state.audioStatus.label)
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

            // Quick mode toggles
            VStack(alignment: .leading, spacing: 6) {
                Toggle("试音预览（无音乐时调效果）", isOn: $settings.demoMode)
                    .font(.system(size: 12))
                Toggle("无声时自动隐退", isOn: $settings.autoFadeWhenSilent)
                    .font(.system(size: 12))
            }

            Divider()

            // Essential aesthetic sliders
            VStack(alignment: .leading, spacing: 8) {
                SliderRow(title: "浓度", value: $settings.opacity, range: 0.18...1.0, format: "%.2f")
                SliderRow(title: "立体声倾斜", value: $settings.stereoWeight, range: 0.0...1.5, format: "%.2f")
                SliderRow(title: "频段起伏", value: $settings.freqWeight, range: 0.0...1.5, format: "%.2f")
                SliderRow(title: "阻尼柔度", value: $settings.smoothness, range: 0.0...1.0, format: "%.2f")
            }

            Divider()

            // Dock alignment status + quick style config editor
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(dockStatusTitle)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Text(state.dockSizeText)
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    Spacer()
                    switch state.trackingState {
                    case .needsPermission:
                        Button("打开设置") {
                            onRequestAX()
                        }
                        .controlSize(.small)
                    case .axNodeUnavailable:
                        Button("重试") {
                            onRetryAX()
                        }
                        .controlSize(.small)
                    case .exactAX:
                        EmptyView()
                    }
                }

                HStack(spacing: 8) {
                    Button("编辑样式配置") {
                        onEditVisuals()
                    }
                    .controlSize(.small)

                    Button("检查更新") {
                        onCheckUpdates()
                    }
                    .disabled(!updater.canCheckForUpdates)
                    .controlSize(.small)
                }

                DisclosureGroup("位置微调", isExpanded: $showCalibration) {
                    VStack(alignment: .leading, spacing: 6) {
                        SliderRow(title: "宽度", value: $settings.widthAdjust, range: -300...300, format: "%.0f pt")
                            .onChange(of: settings.widthAdjust) { onCalibrationChange() }
                        SliderRow(title: "高度", value: $settings.heightAdjust, range: -30...30, format: "%.0f pt")
                            .onChange(of: settings.heightAdjust) { onCalibrationChange() }
                        SliderRow(title: "垂直", value: $settings.yOffsetAdjust, range: -20...20, format: "%.0f pt")
                            .onChange(of: settings.yOffsetAdjust) { onCalibrationChange() }
                        SliderRow(title: "圆角", value: $settings.cornerRadius, range: 8...34, format: "%.0f pt")
                            .onChange(of: settings.cornerRadius) { onCalibrationChange() }
                        HStack {
                            Spacer()
                            Button("重置微调") {
                                settings.resetCalibration()
                                onCalibrationChange()
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.system(size: 12))
            }

            Divider()

            // Footer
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
                Button("重启") {
                    onRestart()
                }
                .controlSize(.small)
                Button("退出") {
                    onQuit()
                }
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(width: 288)
    }

    private var dockStatusTitle: String {
        switch state.trackingState {
        case .exactAX:
            return "Dock 定位：实时精准追踪 (AX)"
        case .needsPermission:
            return "未检测到辅助功能权限"
        case .axNodeUnavailable(let reason):
            return "已授权，但未读到节点：\(reason)"
        }
    }
}

private struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let format: String

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                    .font(.system(size: 11))
                Spacer()
                Text(String(format: format, value))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            Slider(value: $value, in: range)
                .controlSize(.small)
        }
    }
}

final class AppStatusModel: ObservableObject {
    @Published var audioStatus: AudioTapStatus = .idle
    @Published var trackingState: DockTrackingState = .needsPermission
    @Published var dockSizeText: String = "—"
}

final class StatusBarController {
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private let isLocked: () -> Bool
    private let onShowGate: () -> Void

    init(
        settings: SettingsStore,
        state: AppStatusModel,
        updater: UpdaterController,
        isLocked: @escaping () -> Bool,
        onShowGate: @escaping () -> Void,
        onRequestAX: @escaping () -> Void,
        onRetryAX: @escaping () -> Void,
        onCalibrationChange: @escaping () -> Void,
        onEditVisuals: @escaping () -> Void,
        onCheckUpdates: @escaping () -> Void,
        onRestart: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.isLocked = isLocked
        self.onShowGate = onShowGate
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        popover = NSPopover()
        popover.behavior = .transient

        let view = ControlPopoverView(
            settings: settings,
            state: state,
            updater: updater,
            onRequestAX: onRequestAX,
            onRetryAX: onRetryAX,
            onCalibrationChange: onCalibrationChange,
            onEditVisuals: onEditVisuals,
            onCheckUpdates: onCheckUpdates,
            onRestart: onRestart,
            onQuit: onQuit
        )
        popover.contentViewController = NSHostingController(rootView: view)

        if let button = statusItem.button {
            let icon = NSImage(systemSymbolName: "water.waves", accessibilityDescription: "DockWater")
                ?? NSImage(systemSymbolName: "waveform", accessibilityDescription: "DockWater")
            icon?.isTemplate = true
            button.image = icon
            button.target = self
            button.action = #selector(togglePopover)
        }
    }

    func closePopover() {
        popover.performClose(nil)
    }

    @objc private func togglePopover() {
        if isLocked() {
            onShowGate()
            return
        }
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
