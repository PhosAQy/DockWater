import AppKit
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let settings = SettingsStore.shared
    private let visualConfigLoader = VisualConfigLoader()
    private let state = AppStatusModel()
    private let updater = UpdaterController()
    private let audioEngine = AudioTapEngine()
    private lazy var dockTracker = DockTracker(settings: settings)
    private let simulation = WaterSimulation()
    private let windowController = DockWaterWindowController()
    private let gateModel = PermissionGateModel()
    private var gateController: PermissionGateWindowController?
    private var statusBarController: StatusBarController?

    private var renderTimer: Timer?
    private var gateTimer: Timer?
    private var lastFrameTime: TimeInterval = ProcessInfo.processInfo.systemUptime
    private var lastLoggedGeometry: DockGeometry?
    private var lastGeometryLogTime: TimeInterval = 0
    private var isUnlocked = false
    private var audioTapRequested = false

    private static let audioConfirmedKey = "audioPermissionConfirmed"
    private static let launchAtLoginConfiguredKey = "hasConfiguredLaunchAtLogin"

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        registerDefaultLaunchAtLoginIfNeeded()

        audioEngine.onStatusChange = { [weak self] status in
            guard let self else { return }
            self.state.audioStatus = status
            self.gateModel.audioStatusText = status.label
            self.gateModel.audioTapStarted = (status == .active)
            NSLog("DockWater audio status: %@", status.label)
        }

        dockTracker.onStateChange = { [weak self] st in
            self?.state.trackingState = st
        }

        dockTracker.onUpdate = { [weak self] geom in
            guard let self else { return }
            self.state.dockSizeText = String(format: "%.0f × %.0f pt  (x: %.0f, y: %.0f)", geom.frame.width, geom.frame.height, geom.frame.origin.x, geom.frame.origin.y)
            guard self.isUnlocked else { return }
            self.windowController.applyGeometry(geom)
            let now = ProcessInfo.processInfo.systemUptime
            if self.lastLoggedGeometry?.isExactAX != geom.isExactAX || (now - self.lastGeometryLogTime) > 0.5 {
                self.lastLoggedGeometry = geom
                self.lastGeometryLogTime = now
                NSLog("DockWater dock geometry: %@ radius=%.1f exactAX=%d hidden=%d", NSStringFromRect(geom.frame), geom.cornerRadius, geom.isExactAX ? 1 : 0, geom.isHidden ? 1 : 0)
            }
        }

        gateController = PermissionGateWindowController(
            model: gateModel,
            onGrantAX: { [weak self] in
                self?.dockTracker.requestAccessibilityPermission()
            },
            onRequestAudio: { [weak self] in
                guard let self else { return }
                self.audioTapRequested = true
                self.audioEngine.start()
            },
            onOpenAudioSettings: {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                    NSWorkspace.shared.open(url)
                }
            },
            onOpenAppearanceSettings: {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Appearance-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            },
            onOpenDisplaySettings: {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?Display") {
                    NSWorkspace.shared.open(url)
                }
            },
            onRestartApp: { [weak self] in
                self?.restartApp()
            },
            onEnterApp: { [weak self] in
                self?.completeOnboardingAndUnlock()
            },
            onQuit: {
                NSApp.terminate(nil)
            }
        )

        statusBarController = StatusBarController(
            settings: settings,
            state: state,
            updater: updater,
            isLocked: { [weak self] in
                !(self?.isUnlocked ?? false)
            },
            onShowGate: { [weak self] in
                self?.gateController?.show()
            },
            onRequestAX: { [weak self] in
                self?.dockTracker.requestAccessibilityPermission()
            },
            onRetryAX: { [weak self] in
                self?.dockTracker.refresh(force: true)
            },
            onCalibrationChange: { [weak self] in
                self?.dockTracker.refresh(force: true)
            },
            onEditVisuals: { [weak self] in
                self?.visualConfigLoader.openInEditor()
            },
            onCheckUpdates: { [weak self] in
                self?.updater.checkForUpdates()
            },
            onRestart: { [weak self] in
                self?.restartApp()
            },
            onQuit: {
                NSApp.terminate(nil)
            }
        )

        // Strict permission gate: do NOT run the overlay until Accessibility, Audio, and glass transparency check are complete.
        let axOK = AXIsProcessTrusted()
        let audioOK = UserDefaults.standard.bool(forKey: Self.audioConfirmedKey)
        let reduceTrans = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if axOK && audioOK && !reduceTrans {
            unlockAndStartEngine()
        } else {
            showPermissionGate(autoProbeAudioIfAXGranted: axOK)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        renderTimer?.invalidate()
        gateTimer?.invalidate()
        dockTracker.stop()
        audioEngine.stop()
    }

    private func showPermissionGate(autoProbeAudioIfAXGranted: Bool) {
        isUnlocked = false
        renderTimer?.invalidate()
        renderTimer = nil
        windowController.hide()
        statusBarController?.closePopover()

        gateModel.axGranted = AXIsProcessTrusted()
        gateModel.audioUserConfirmed = UserDefaults.standard.bool(forKey: Self.audioConfirmedKey)
        gateModel.audioTapStarted = (audioEngine.status == .active)
        gateModel.audioStatusText = audioEngine.status.label
        refreshGlassStatus()

        if autoProbeAudioIfAXGranted && !audioTapRequested {
            audioTapRequested = true
            audioEngine.start()
        }

        gateController?.show()

        gateTimer?.invalidate()
        gateTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            self?.tickGate()
        }
    }

    private func refreshGlassStatus() {
        gateModel.reduceTransparencyEnabled = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let raw = CFPreferencesCopyAppValue("NSGlassTintAmount" as CFString, kCFPreferencesAnyApplication)
        if let num = raw as? NSNumber {
            gateModel.glassTintAmount = num.doubleValue
        } else {
            gateModel.glassTintAmount = nil
        }
    }

    private func tickGate() {
        let trusted = AXIsProcessTrusted()
        gateModel.axGranted = trusted
        refreshGlassStatus()
        if trusted && !audioTapRequested {
            // Once Accessibility is granted, automatically kick off the native Audio Tap prompt.
            audioTapRequested = true
            audioEngine.start()
        }
        if audioEngine.status == .active {
            gateModel.audioTapStarted = true
            let snap = audioEngine.snapshot(dt: 0.15, demoMode: false)
            gateModel.audioLevel = snap.peak
            if audioEngine.hasDetectedNonZeroAudio {
                gateModel.audioSignalDetected = true
            }
        }
    }

    private func completeOnboardingAndUnlock() {
        guard AXIsProcessTrusted(), gateModel.canEnterApp else { return }
        UserDefaults.standard.set(true, forKey: Self.audioConfirmedKey)
        unlockAndStartEngine()
    }

    private func unlockAndStartEngine() {
        gateTimer?.invalidate()
        gateTimer = nil
        gateController?.close()

        isUnlocked = true
        dockTracker.start()
        windowController.show()
        if audioEngine.status != .active {
            audioTapRequested = true
            audioEngine.start()
        }

        lastFrameTime = ProcessInfo.processInfo.systemUptime
        renderTimer?.invalidate()
        renderTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        renderTimer?.tolerance = 0.002
    }

    private func registerDefaultLaunchAtLoginIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.launchAtLoginConfiguredKey) else { return }
        defaults.set(true, forKey: Self.launchAtLoginConfiguredKey)
        if SMAppService.mainApp.status != .enabled {
            do {
                try SMAppService.mainApp.register()
                NSLog("DockWater default launch at login enabled.")
            } catch {
                NSLog("DockWater failed to enable launch at login: %@", error.localizedDescription)
            }
        }
    }

    private func restartApp() {
        let appPath = Bundle.main.bundleURL.path.replacingOccurrences(of: "'", with: "'\\''")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.35 && open '\(appPath)'"]
        try? task.run()
        NSApp.terminate(nil)
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let dt = Float(min(0.05, max(0.001, now - lastFrameTime)))
        lastFrameTime = now

        // Enforce runtime revocation: immediately lock back behind the Permission Gate if AX is revoked.
        if !AXIsProcessTrusted() {
            showPermissionGate(autoProbeAudioIfAXGranted: false)
            return
        }

        dockTracker.tick(now: now)
        visualConfigLoader.tick(now: now)

        guard settings.isEnabled else {
            windowController.updateFrame(
                frontHeights: simulation.frontHeights,
                backHeights: simulation.backHeights,
                foam: simulation.foam,
                particles: simulation.particles,
                visualConfig: visualConfigLoader.current,
                opacity: CGFloat(settings.opacity),
                visibility: 0,
                enabled: false
            )
            return
        }

        let snap = audioEngine.snapshot(dt: dt, demoMode: settings.demoMode)
        simulation.step(audio: snap, settings: settings, config: visualConfigLoader.current, dt: dt)

        windowController.updateFrame(
            frontHeights: simulation.frontHeights,
            backHeights: simulation.backHeights,
            foam: simulation.foam,
            particles: simulation.particles,
            visualConfig: visualConfigLoader.current,
            opacity: CGFloat(settings.opacity),
            visibility: CGFloat(simulation.visibility),
            enabled: true
        )
    }
}
