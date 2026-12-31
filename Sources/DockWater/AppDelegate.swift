import AppKit
import QuartzCore
import ServiceManagement

final class AppDelegate: NSObject, NSApplicationDelegate {
    private enum FrameRateTier: Equatable {
        case active(lowPower: Bool)
        case idle
        case sleepingOrHidden
    }
    private let settings = SettingsStore.shared
    private let visualConfigLoader = VisualConfigLoader()
    private let turntable = TurntableController()
    private let state = AppStatusModel()
    private lazy var lyrics = NotchLyricsController { [weak self] status in
        guard let self, self.state.lyricStatus != status else { return }
        self.state.lyricStatus = status
        NSLog("DockWater lyric status: %@", status)
    }
    private let updater = UpdaterController()
    private let audioEngine = AudioTapEngine()
    private lazy var dockTracker = DockTracker(settings: settings)
    private let simulation = WaterSimulation()
    private let windowController = DockWaterWindowController()
    private lazy var menuOverlay = DockMenuOverlayController(settings: settings)
    private let gateModel = PermissionGateModel()
    private var gateController: PermissionGateWindowController?
    private var statusBarController: StatusBarController?

    private var displayLink: CADisplayLink?
    private var currentFrameRateTier: FrameRateTier?
    private var isScreenAsleep = false
    private var idleFramesRemaining = 0
    private var lastIdleFrame: NSRect = .zero
    private var lastIdleStyle: VisualStyle?
    private var lastIdleOpacity: Float = -1
    private var lastIdleWasVisible = false
    private var workspacePowerObservers: [NSObjectProtocol] = []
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
        installPowerAndSleepObservers()

        audioEngine.onOutputChange = { [weak self] uid, name in
            self?.settings.selectLyricOutput(uid: uid, name: name)
        }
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

        lyrics.onPlaybackChange = { [weak self] in
            self?.applyFrameRateTier(.active(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled))
        }

        menuOverlay.onMenuVisibilityChanged = { [weak self] open in
            guard let self else { return }
            self.idleFramesRemaining = 6
            if open {
                self.pendingPourStyle = nil
                self.applyFrameRateTier(.active(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled))
            } else {
                self.displayedStyle = self.settings.selectedStyle
                self.pendingPourStyle = nil
            }
        }
        menuOverlay.onSelectStyle = { [weak self] style in
            guard let self else { return }
            self.displayedStyle = style
            self.pendingPourStyle = nil
            self.idleFramesRemaining = 6
            self.wasEnabled = true
        }
        menuOverlay.onToggleEnabled = { [weak self] in
            self?.idleFramesRemaining = 6
            self?.applyFrameRateTier(.active(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled))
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
        lyrics.stop()
        stopRenderLoop()
        gateTimer?.invalidate()
        menuOverlay.hideAll()
        turntable.hide()
        dockTracker.stop()
        audioEngine.stop()
        let dc = DistributedNotificationCenter.default()
        for token in distributedObservers {
            dc.removeObserver(token)
        }
        distributedObservers.removeAll()
        let ws = NSWorkspace.shared.notificationCenter
        for token in workspacePowerObservers {
            ws.removeObserver(token)
        }
        workspacePowerObservers.removeAll()
        NotificationCenter.default.removeObserver(self, name: .NSProcessInfoPowerStateDidChange, object: nil)
    }

    private func installPowerAndSleepObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        let pauseEvents: [Notification.Name] = [
            NSWorkspace.screensDidSleepNotification,
            NSWorkspace.sessionDidResignActiveNotification
        ]
        let resumeEvents: [Notification.Name] = [
            NSWorkspace.screensDidWakeNotification,
            NSWorkspace.sessionDidBecomeActiveNotification
        ]
        for name in pauseEvents {
            let token = ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                self?.isScreenAsleep = true
                self?.lyrics.stop()
                self?.turntable.hide()
                self?.displayLink?.isPaused = true
            }
            workspacePowerObservers.append(token)
        }
        for name in resumeEvents {
            let token = ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                self.isScreenAsleep = false
                self.lastFrameTime = ProcessInfo.processInfo.systemUptime
                self.idleFramesRemaining = 4
                self.displayLink?.isPaused = false
                self.applyFrameRateTier(.active(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled))
            }
            workspacePowerObservers.append(token)
        }
        NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self, let current = self.currentFrameRateTier else { return }
            if case .active = current {
                self.applyFrameRateTier(.active(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled))
            }
        }
    }

    private func startRenderLoop() {
        stopRenderLoop()
        lastFrameTime = ProcessInfo.processInfo.systemUptime
        currentFrameRateTier = nil
        let link: CADisplayLink
        if let screen = windowController.window.screen ?? NSScreen.main {
            link = screen.displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        } else {
            link = windowController.window.displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        }
        link.isPaused = isScreenAsleep
        link.add(to: .main, forMode: .common)
        displayLink = link
        applyFrameRateTier(.active(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled))
    }

    private func stopRenderLoop() {
        displayLink?.invalidate()
        displayLink = nil
        currentFrameRateTier = nil
    }

    private func applyFrameRateTier(_ tier: FrameRateTier) {
        guard let link = displayLink, tier != currentFrameRateTier else { return }
        currentFrameRateTier = tier
        switch tier {
        case .active(let lowPower):
            if lowPower {
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
            } else {
                // Uses native 120Hz ProMotion when available, smoothly 60Hz on standard displays.
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120)
            }
        case .idle:
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 6, maximum: 12, preferred: 10)
        case .sleepingOrHidden:
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 4, maximum: 10, preferred: 6)
        }
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        guard !isScreenAsleep else { return }
        tick()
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
                guard let self, self.isUnlocked, self.settings.dockActive else { return }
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
        lyrics.stop()
        isUnlocked = false
        wasEnabled = false
        pendingPourStyle = nil
        stopRenderLoop()
        menuOverlay.hideAll()
        windowController.hide()
        turntable.hide()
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

        startRenderLoop()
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

        let albumMode = settings.selectedStyle == .albumWave && settings.isPoweredOn
        lyrics.tick(now: now, enabled: settings.lyricsActive, albumMode: albumMode, offsetMS: settings.lyricOffsetMS)
        dockTracker.tick(now: now)
        visualConfigLoader.tick(now: now)

        let dockFrameNow = windowController.window.frame
        let isDockHiddenNow = windowController.window.alphaValue <= 0.01
        menuOverlay.tick(
            now: now,
            dockFrame: dockFrameNow,
            cornerRadius: windowController.waterView.cornerRadius,
            isDockHidden: isDockHiddenNow,
            unlocked: isUnlocked
        )

        let isMenuOpen = menuOverlay.isMenuOpen
        let turntableMoving = turntable.update(
            dock: dockFrameNow, visible: settings.dockActive && displayedStyle == .albumWave
                && settings.selectedStyle == .albumWave && !isDockHiddenNow && !isMenuOpen,
            track: lyrics.albumTrack, cover: lyrics.albumArtwork.cover, direction: lyrics.navigation.direction,
            preparingPlay: lyrics.preparingPlay, now: now)
        if lyrics.preparingPlay { lyrics.releasePlayIfReady(now: now, ready: turntable.readyForPlayback) }
        // Continue tracking playback and the Dock, but skip colour sampling,
        // FFT and drawing entirely until the Dock reappears.
        if isDockHiddenNow && settings.dockActive && !isMenuOpen {
            applyFrameRateTier(.sleepingOrHidden)
            lastIdleWasVisible = false
            return
        }
        simulation.albumDrive = albumMode && displayedStyle == .albumWave ? lyrics.albumDrive : nil
        if turntable.landed { simulation.triggerNeedleDrop() }
        let water = windowController.waterView
        let changingColor = settings.dockActive && albumMode && !turntable.awaitingDrop && lyrics.albumArtwork.cover != nil
            && water.updateAlbum(lyrics.albumArtwork.gradient, landed: turntable.landed, now: now)
        if isMenuOpen { menuOverlay.previewWaterView.albumGradient = water.albumGradient }
        let effectiveTargetStyle = menuOverlay.activePreviewStyle ?? settings.selectedStyle
        audioEngine.enablePianoAnalysis = (displayedStyle == .piano || effectiveTargetStyle == .piano)
        audioEngine.pianoMode = settings.pianoMode
        audioEngine.pianoVocalCut = settings.pianoVocalCut
        // The existing water simulation still finishes its residual motion
        // on pause. No need to run the audio analysis to feed it zeroes.
        let paused = simulation.albumDrive == 0 && !settings.demoMode
        let skipAudio = !settings.dockActive || (!isMenuOpen && paused)
        let snap: AudioSnapshot = skipAudio ? .silence : audioEngine.snapshot(dt: dt, demoMode: settings.demoMode)

        if !settings.dockActive {
            wasEnabled = false
            pendingPourStyle = nil
            // Keep original smooth fade-out when turned off, then idle at ultra-low heartbeat.
            if simulation.visibility > 0.005 || isMenuOpen {
                applyFrameRateTier(.active(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled))
                simulation.step(audio: snap, settings: settings, config: visualConfigLoader.current, style: displayedStyle, forceFadeOut: true, dt: dt)
                windowController.updateFrame(
                    frontHeights: simulation.frontHeights,
                    backHeights: simulation.backHeights,
                    foam: simulation.foam,
                    particles: simulation.particles,
                    sandGrains: simulation.sandGrains,
                    pianoKeys: simulation.pianoKeys,
                    pour: simulation.pourSnapshot,
                    visualConfig: visualConfigLoader.current,
                    style: displayedStyle,
                    opacity: CGFloat(settings.opacity),
                    visibility: CGFloat(simulation.visibility),
                    enabled: true
                )
                if isMenuOpen {
                    menuOverlay.updatePreviewFrame(
                        frontHeights: simulation.frontHeights,
                        backHeights: simulation.backHeights,
                        foam: simulation.foam,
                        particles: simulation.particles,
                        sandGrains: simulation.sandGrains,
                        pianoKeys: simulation.pianoKeys,
                        pour: simulation.pourSnapshot,
                        visualConfig: visualConfigLoader.current,
                        style: displayedStyle,
                        opacity: CGFloat(settings.opacity),
                        visibility: CGFloat(simulation.visibility)
                    )
                }
            } else {
                applyFrameRateTier(.sleepingOrHidden)
                if lastIdleWasVisible {
                    lastIdleWasVisible = false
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
            }
            return
        }

        var forceFadeOut = false
        if isMenuOpen {
            // Game-menu preview mode: switch instantaneously on hover/click with zero fade delay.
            wasEnabled = true
            pendingPourStyle = nil
            if displayedStyle != effectiveTargetStyle {
                displayedStyle = effectiveTargetStyle
                if simulation.visibility < 0.9 {
                    simulation.triggerPourIn(style: displayedStyle)
                }
            }
        } else {
            // Turning ON from off/initial launch: wait out any residual fade-out, then pour/reveal in.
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
                // Style switched: fade out the current style first, then reveal the new one.
                pendingPourStyle = settings.selectedStyle
            } else if pendingPourStyle != nil && settings.selectedStyle == displayedStyle && simulation.visibility > 0.02 {
                pendingPourStyle = nil
            }

            if let target = pendingPourStyle {
                if simulation.visibility <= 0.02 {
                    displayedStyle = target
                    pendingPourStyle = nil
                    simulation.triggerPourIn(style: displayedStyle)
                } else {
                    forceFadeOut = true
                }
            }
        }

        let pointer = isMenuOpen ? PointerInteraction() : currentPointerInteraction(dt: dt)
        let isActivelyDriven = isMenuOpen || changingColor || !snap.isSilent || forceFadeOut || pointer.active || pendingPourStyle != nil || simulation.visibility < 0.995 || simulation.hasActiveMotion
        let dockFrame = dockFrameNow
        let needsStaticRedraw = !lastIdleWasVisible
            || lastIdleFrame != dockFrame
            || lastIdleStyle != displayedStyle
            || abs(lastIdleOpacity - Float(settings.opacity)) > 0.001

        if isActivelyDriven || needsStaticRedraw {
            idleFramesRemaining = isActivelyDriven ? 4 : max(0, idleFramesRemaining - 1)
            applyFrameRateTier(.active(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled))
            simulation.step(audio: snap, settings: settings, config: visualConfigLoader.current, style: displayedStyle, forceFadeOut: forceFadeOut, pointer: pointer, dt: dt)
            water.advanceAlbumRipple(to: simulation.albumDrive != nil ? simulation.rippleFront : nil)
            windowController.updateFrame(
                frontHeights: simulation.frontHeights,
                backHeights: simulation.backHeights,
                foam: simulation.foam,
                particles: simulation.particles,
                sandGrains: simulation.sandGrains,
                pianoKeys: simulation.pianoKeys,
                pour: simulation.pourSnapshot,
                visualConfig: visualConfigLoader.current,
                style: displayedStyle,
                opacity: CGFloat(settings.opacity),
                visibility: CGFloat(simulation.visibility),
                enabled: true
            )
            if isMenuOpen {
                menuOverlay.updatePreviewFrame(
                    frontHeights: simulation.frontHeights,
                    backHeights: simulation.backHeights,
                    foam: simulation.foam,
                    particles: simulation.particles,
                    sandGrains: simulation.sandGrains,
                    pianoKeys: simulation.pianoKeys,
                    pour: simulation.pourSnapshot,
                    visualConfig: visualConfigLoader.current,
                    style: displayedStyle,
                    opacity: CGFloat(settings.opacity),
                    visibility: CGFloat(simulation.visibility)
                )
            }
            lastIdleWasVisible = true
            lastIdleFrame = dockFrame
            lastIdleStyle = displayedStyle
            lastIdleOpacity = Float(settings.opacity)
        } else if idleFramesRemaining > 0 {
            idleFramesRemaining -= 1
            simulation.step(audio: snap, settings: settings, config: visualConfigLoader.current, style: displayedStyle, forceFadeOut: false, pointer: pointer, dt: dt)
            windowController.updateFrame(
                frontHeights: simulation.frontHeights,
                backHeights: simulation.backHeights,
                foam: simulation.foam,
                particles: simulation.particles,
                sandGrains: simulation.sandGrains,
                pianoKeys: simulation.pianoKeys,
                pour: simulation.pourSnapshot,
                visualConfig: visualConfigLoader.current,
                style: displayedStyle,
                opacity: CGFloat(settings.opacity),
                visibility: CGFloat(simulation.visibility),
                enabled: true
            )
        } else {
            // The record can move while the water remains completely still.
            applyFrameRateTier(turntableMoving ? .active(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled) : .idle)
        }
    }
}
