import AppKit
import SwiftUI

final class PermissionGateModel: ObservableObject {
    @Published var axGranted: Bool = false
    @Published var audioTapStarted: Bool = false
    @Published var audioSignalDetected: Bool = false
    @Published var audioLevel: Float = 0
    @Published var audioStatusText: String = "尚未请求"
    @Published var audioUserConfirmed: Bool = false

    // Step 3: Liquid Glass transparency check (macOS 26/27 NSGlassTintAmount + Reduce Transparency)
    @Published var reduceTransparencyEnabled: Bool = false
    @Published var glassTintAmount: Double? = nil // 0.0 = most transparent (Clear), 1.0 = most tinted
    @Published var glassSkipConfirmed: Bool = false

    var glassIsClear: Bool {
        if reduceTransparencyEnabled { return false }
        guard let tint = glassTintAmount else { return true }
        return tint <= 0.05
    }

    var glassReady: Bool {
        !reduceTransparencyEnabled && (glassIsClear || glassSkipConfirmed)
    }

    var canEnterApp: Bool {
        axGranted && audioTapStarted && (audioSignalDetected || audioUserConfirmed) && glassReady
    }
}

struct PermissionGateView: View {
    @ObservedObject var model: PermissionGateModel
    var onGrantAX: () -> Void
    var onRequestAudio: () -> Void
    var onOpenAudioSettings: () -> Void
    var onOpenAppearanceSettings: () -> Void
    var onOpenDisplaySettings: () -> Void
    var onRestartApp: () -> Void
    var onEnterApp: () -> Void
    var onQuit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // App header
            HStack(spacing: 12) {
                if let icon = NSApp.applicationIconImage {
                    Image(nsImage: icon)
                        .resizable()
                        .frame(width: 46, height: 46)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text("欢迎使用 DockWater")
                        .font(.system(size: 17, weight: .semibold))
                    Text("完成以下 3 步设置后即可启用；未完成授权前程序不会运行。")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }

            // Step 1: Accessibility (strictly verified via AXIsProcessTrusted)
            StepCard(
                step: 1,
                title: "辅助功能权限",
                subtitle: "用于实时读取原生 Dock 胶囊的位置、宽度与自动隐藏状态。",
                granted: model.axGranted
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Button(model.axGranted ? "已授权" : "去授权辅助功能") {
                            onGrantAX()
                        }
                        .disabled(model.axGranted)
                        .controlSize(.regular)

                        if !model.axGranted {
                            Button("我已开启，重启检测") {
                                onRestartApp()
                            }
                            .controlSize(.regular)
                        }
                    }
                    if !model.axGranted {
                        Text("在「系统设置 → 隐私与安全性 → 辅助功能」打开 DockWater 开关；如果打开后仍未识别，点「我已开启，重启检测」即可（若列表有旧条目，先点 - 移除再重新添加）。")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }

            // Step 2: System Audio Recording (live Core Audio Process Tap probe)
            StepCard(
                step: 2,
                title: "系统音频录制权限",
                subtitle: "通过原生 Core Audio Tap 在本地读取立体声音频（不录制或上传）。",
                granted: model.audioTapStarted && (model.audioSignalDetected || model.audioUserConfirmed)
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Button(model.audioTapStarted ? "重新请求授权" : "请求系统音频权限") {
                            onRequestAudio()
                        }
                        .controlSize(.regular)

                        Button("打开系统设置") {
                            onOpenAudioSettings()
                        }
                        .controlSize(.regular)
                    }

                    // Live audio signal meter to let the user verify real access immediately
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("采集状态：\(model.audioStatusText)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            Spacer()
                            if model.audioSignalDetected {
                                Text("已检测到实时声音")
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundStyle(.green)
                            }
                        }
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule()
                                    .fill(Color.secondary.opacity(0.18))
                                Capsule()
                                    .fill(model.audioSignalDetected ? Color.teal : Color.secondary.opacity(0.4))
                                    .frame(width: max(2, geo.size.width * CGFloat(min(1, model.audioLevel * 1.4))))
                            }
                        }
                        .frame(height: 6)
                    }

                    if model.audioTapStarted && !model.audioSignalDetected {
                        Toggle("我已点击允许系统音频录制（当前无声音播放时可先勾选继续）", isOn: $model.audioUserConfirmed)
                            .font(.system(size: 11))
                            .toggleStyle(.checkbox)
                    }
                }
            }

            // Step 3: Liquid Glass transparency (max transparency for best refraction)
            StepCard(
                step: 3,
                title: "液态玻璃调至最透明",
                subtitle: "把液态玻璃透明度拉到最透明（清透），Dock 背后的海浪和泡沫才能清晰透出。",
                granted: model.glassReady
            ) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Button("打开外观设置") {
                            onOpenAppearanceSettings()
                        }
                        .controlSize(.regular)

                        if model.reduceTransparencyEnabled {
                            Button("关闭「降低透明度」") {
                                onOpenDisplaySettings()
                            }
                            .controlSize(.regular)
                        }
                    }

                    Text(glassStatusText)
                        .font(.system(size: 11))
                        .foregroundStyle(model.reduceTransparencyEnabled ? Color.red : (model.glassIsClear ? Color.green : Color.orange))
                        .fixedSize(horizontal: false, vertical: true)

                    if !model.reduceTransparencyEnabled && !model.glassIsClear {
                        Toggle("我了解偏着色玻璃会变淡，暂时保持当前外观", isOn: $model.glassSkipConfirmed)
                            .font(.system(size: 11))
                            .toggleStyle(.checkbox)
                    }
                }
            }

            Divider()

            HStack {
                Button("退出") {
                    onQuit()
                }
                .controlSize(.regular)

                Spacer()

                Button("开始使用") {
                    onEnterApp()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!model.canEnterApp)
                .controlSize(.regular)
            }
        }
        .padding(22)
        .frame(width: 468)
    }

    private var glassStatusText: String {
        if model.reduceTransparencyEnabled {
            return "当前已开启「降低透明度」，Dock 玻璃为实心底色，请前往「辅助功能 → 显示」关闭。"
        }
        if let tint = model.glassTintAmount {
            let pct = Int(round(max(0, min(1, tint)) * 100))
            if tint <= 0.05 {
                return "当前液态玻璃已处于最透明（着色度 \(pct)%）。"
            }
            return "当前液态玻璃着色度为 \(pct)% — 请在「外观 → 液态玻璃」中把透明度拉到最透明（清透 / 0%）。"
        }
        return "未开启「降低透明度」；若系统支持液态玻璃外观，请设为「清透 / 最透明」。"
    }
}

private struct StepCard<Content: View>: View {
    let step: Int
    let title: String
    let subtitle: String
    let granted: Bool
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                ZStack {
                    Circle()
                        .fill(granted ? Color.green.opacity(0.18) : Color.secondary.opacity(0.16))
                        .frame(width: 24, height: 24)
                    if granted {
                        Image(systemName: "checkmark")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.green)
                    } else {
                        Text("\(step)")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                    }
                }
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                    Text(subtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text(granted ? "已完成" : "待授权")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(granted ? .green : .orange)
            }
            content()
                .padding(.leading, 32)
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(NSColor.controlBackgroundColor).opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(granted ? Color.green.opacity(0.35) : Color.secondary.opacity(0.18), lineWidth: 1)
        )
    }
}

final class PermissionGateWindowController {
    private let window: NSWindow
    let model: PermissionGateModel

    init(
        model: PermissionGateModel,
        onGrantAX: @escaping () -> Void,
        onRequestAudio: @escaping () -> Void,
        onOpenAudioSettings: @escaping () -> Void,
        onOpenAppearanceSettings: @escaping () -> Void,
        onOpenDisplaySettings: @escaping () -> Void,
        onRestartApp: @escaping () -> Void,
        onEnterApp: @escaping () -> Void,
        onQuit: @escaping () -> Void
    ) {
        self.model = model
        let view = PermissionGateView(
            model: model,
            onGrantAX: onGrantAX,
            onRequestAudio: onRequestAudio,
            onOpenAudioSettings: onOpenAudioSettings,
            onOpenAppearanceSettings: onOpenAppearanceSettings,
            onOpenDisplaySettings: onOpenDisplaySettings,
            onRestartApp: onRestartApp,
            onEnterApp: onEnterApp,
            onQuit: onQuit
        )
        let hosting = NSHostingController(rootView: view)
        window = NSWindow(contentViewController: hosting)
        window.title = "DockWater 权限设置"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.center()
    }

    func show() {
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        window.orderOut(nil)
    }

    var isVisible: Bool {
        window.isVisible
    }
}
