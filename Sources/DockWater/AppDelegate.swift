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
    private var wasEnabled = false
    private lazy var displayedStyle: VisualStyle = settings.selectedStyle
    private var pendingPourStyle: VisualStyle?
    private var audioTapRequested = false
    private var prevPointerU: Float?
    private var smoothPointerSpeedU: Float = 0
    private var lastTrackKey: String?
    private var distributedObservers: [NSObjectProtocol] = []

    private static let audioConfirmedKey = "audioPermissionConfirmed"
    private static let launchAtLoginConfiguredKey = "hasConfiguredLaunchAtLogin"

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        registerDefaultLaunchAtLoginIfNeeded()
        installTrackChangeObservers()

        audioEngine.onStatusChange = { [weak self] status in
            guard let self else { return }
            self.state.audioStatus = status
            self.gateModel.audioStatusText = status.label
            self.gateModel.audioTapStarted = (status == .active)
            if case .error(let msg) = status {
                self.gateModel.audioErrorText = msg
            } else {
                self.gateModel.audioErrorText = nil
            }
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
            onGrantAX: {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
            },
            onRevealApp: { [weak self] in
                self?.dockTracker.revealAppInFinder()
            },
            onOpenApplications: {
                NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications"))
            },
            onRequestAudio: { [weak self] in
                guard let self else { return }
                self.audioTapRequested = true
                NSApp.activate(ignoringOtherApps: true)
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
            onCheckUpdates: { [weak self] in
                self?.statusBarController?.closePopover()
                self?.updater.checkForUpdates()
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
        let dc = DistributedNotificationCenter.default()
        for token in distributedObservers {
            dc.removeObserver(token)
        }
        distributedObservers.removeAll()
    }

    private func installTrackChangeObservers() {
        let dc = DistributedNotificationCenter.default()
        let names: [String] = [
            "com.apple.Music.playerInfo",
            "com.spotify.client.PlaybackStateChanged",
            "com.netease.163music.playbackStateChanged",
            "com.tencent.QQMusicMac.playerInfo"
        ]
        for rawName in names {
            let token = dc.addObserver(forName: NSNotification.Name(rawName), object: nil, queue: .main) { [weak self] note in
                guard let self, self.isUnlocked, self.settings.isEnabled else { return }
                let info = note.userInfo ?? [:]
                let state = (info["Player State"] as? String ?? info["state"] as? String ?? "").lowercased()
                if !state.isEmpty && !state.contains("play") {
                    return
                }
                let name = (info["Name"] as? String ?? info["name"] as? String ?? "")
                let artist = (info["Artist"] as? String ?? info["artist"] as? String ?? "")
                guard !name.isEmpty else { return }
                let key = "\(rawName)|\(name)|\(artist)"
                if let last = self.lastTrackKey, last != key {
                    self.simulation.triggerTrackChangeSwell()
                }
                self.lastTrackKey = key
            }
            distributedObservers.append(token)
        }
    }

    private func currentPointerInteraction(dt: Float) -> PointerInteraction {
        let dockRect = windowController.window.frame
        guard dockRect.width > 12, windowController.window.alphaValue > 0.05 else {
            prevPointerU = nil
            smoothPointerSpeedU *= 0.8
            return PointerInteraction()
        }
        let mouse = NSEvent.mouseLocation
        // Trigger strictly once the cursor is inside the Dock capsule itself.
        guard dockRect.contains(mouse) else {
            prevPointerU = nil
            smoothPointerSpeedU *= 0.8
            return PointerInteraction()
        }
        let u = Float(max(0, min(1, (mouse.x - dockRect.minX) / dockRect.width)))
        var rawSpeed: Float = 0
        if let prev = prevPointerU {
            rawSpeed = max(-4.0, min(4.0, (u - prev) / max(0.005, dt)))
        }
        prevPointerU = u
        smoothPointerSpeedU += (rawSpeed - smoothPointerSpeedU) * 0.35
        // ~1.5 Dock icons wide regardless of total icon count (each icon pitch ~ 0.95 * dockHeight).
        let halfWidthU = Float(min(0.16, max(0.030, (dockRect.height * 0.72) / dockRect.width)))
        return PointerInteraction(active: true, u: u, speedU: smoothPointerSpeedU, proximity: 1.0, halfWidthU: halfWidthU)
    }

    private func showPermissionGate(autoProbeAudioIfAXGranted: Bool) {
        isUnlocked = false
        wasEnabled = false
        pendingPourStyle = nil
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
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                self?.audioEngine.start()
            }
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
            // Once Accessibility is granted, bring DockWater forward before starting the tap
            // so macOS presents the native System Audio consent dialog above System Settings.
            audioTapRequested = true
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
                self?.audioEngine.start()
            }
        }
        if audioEngine.status == .active {
            gateModel.audioTapStarted = true
            let snap = audioEngine.snapshot(dt: 0.15, demoMode: false)
            gateModel.audioLevel = snap.peak
            if audioEngine.hasDetectedNonZeroAudio {
                gateModel.audioSignalDetected = true
            }
        }
        if gateModel.canEnterApp {
            completeOnboardingAndUnlock()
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

        let snap = audioEngine.snapshot(dt: dt, demoMode: settings.demoMode)

        if !settings.isEnabled {
            wasEnabled = false
            pendingPourStyle = nil
            // Keep original smooth fade-out when turned off, then idle completely at visibility == 0.
            if simulation.visibility > 0.005 {
                simulation.step(audio: snap, settings: settings, config: visualConfigLoader.current, style: displayedStyle, forceFadeOut: true, dt: dt)
                windowController.updateFrame(
                    frontHeights: simulation.frontHeights,
                    backHeights: simulation.backHeights,
                    foam: simulation.foam,
                    particles: simulation.particles,
                    sandGrains: simulation.sandGrains,
                    pour: simulation.pourSnapshot,
                    visualConfig: visualConfigLoader.current,
                    style: displayedStyle,
                    opacity: CGFloat(settings.opacity),
                    visibility: CGFloat(simulation.visibility),
                    enabled: true
                )
            } else {
                windowController.updateFrame(
                    frontHeights: simulation.frontHeights,
                    backHeights: simulation.backHeights,
                    foam: simulation.foam,
                    particles: simulation.particles,
                    sandGrains: simulation.sandGrains,
                    pour: PourSnapshot(),
                    visualConfig: visualConfigLoader.current,
                    style: displayedStyle,
                    opacity: CGFloat(settings.opacity),
                    visibility: 0,
                    enabled: false
                )
            }
            return
        }

        // Turning ON from off/initial launch: wait out any residual fade-out, then pour in from top-left.
        if !wasEnabled {
            wasEnabled = true
            if simulation.visibility <= 0.02 {
                displayedStyle = settings.selectedStyle
                pendingPourStyle = nil
                simulation.triggerPourIn(style: displayedStyle)
            } else {
                pendingPourStyle = settings.selectedStyle
            }
        } else if settings.selectedStyle != displayedStyle {
            // Style switched: fade out the current liquid first, then pour in the newly selected one.
            pendingPourStyle = settings.selectedStyle
        } else if pendingPourStyle != nil && settings.selectedStyle == displayedStyle && simulation.visibility > 0.02 {
            // User switched back to current style before fade finished.
            pendingPourStyle = nil
        }

        var forceFadeOut = false
        if let target = pendingPourStyle {
            if simulation.visibility <= 0.02 {
                displayedStyle = target
                pendingPourStyle = nil
                simulation.triggerPourIn(style: displayedStyle)
            } else {
                forceFadeOut = true
            }
        }

        let pointer = currentPointerInteraction(dt: dt)
        simulation.step(audio: snap, settings: settings, config: visualConfigLoader.current, style: displayedStyle, forceFadeOut: forceFadeOut, pointer: pointer, dt: dt)

        windowController.updateFrame(
            frontHeights: simulation.frontHeights,
            backHeights: simulation.backHeights,
            foam: simulation.foam,
            particles: simulation.particles,
            sandGrains: simulation.sandGrains,
            pour: simulation.pourSnapshot,
            visualConfig: visualConfigLoader.current,
            style: displayedStyle,
            opacity: CGFloat(settings.opacity),
            visibility: CGFloat(simulation.visibility),
            enabled: true
        )
    }
}
