import AppKit
import ApplicationServices

struct DockGeometry: Equatable {
    let frame: NSRect
    let cornerRadius: CGFloat
    let isHidden: Bool
    let isExactAX: Bool
}

enum DockTrackingState: Equatable {
    case needsPermission
    case axNodeUnavailable(String)
    case exactAX
}

final class DockTracker {
    private let settings: SettingsStore
    private var lastGeometry: DockGeometry?
    private var smoothedFallbackFrame: NSRect?
    private var restingCapsuleHeight: CGFloat?
    private var restingCapsuleMinY: CGFloat?
    private var workspaceObservers: [NSObjectProtocol] = []
    private var cachedExtraRunningCount: Int = 0
    private var lastDiagSignature: String = ""

    // Accessibility observer state
    private var axObserver: AXObserver?
    private var observedDockPID: pid_t = 0
    private var observedListElement: AXUIElement?
    private var lastNonHoverPoll: TimeInterval = 0
    private var lastAXRetry: TimeInterval = 0

    var onUpdate: ((DockGeometry) -> Void)?
    var onStateChange: ((DockTrackingState) -> Void)?

    private(set) var hasAccessibilityPermission: Bool = AXIsProcessTrusted()
    private(set) var trackingState: DockTrackingState = AXIsProcessTrusted() ? .axNodeUnavailable("初始化中") : .needsPermission

    init(settings: SettingsStore) {
        self.settings = settings
        recomputeRunningExtraCount()
    }

    deinit {
        stop()
    }

    func start() {
        stop()
        recomputeRunningExtraCount()
        installWorkspaceObservers()
        refresh(force: true)
    }

    func stop() {
        teardownAXObserver()
        for token in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        workspaceObservers.removeAll()
        NotificationCenter.default.removeObserver(self)
    }

    private static let axPromptedPathKey = "hasPromptedAccessibilityBundlePath"

    func requestAccessibilityPermission() {
        let defaults = UserDefaults.standard
        let currentPath = Bundle.main.bundleURL.path
        let lastPromptedPath = defaults.string(forKey: Self.axPromptedPathKey)
        if lastPromptedPath != currentPath {
            // First click for this bundle location: show macOS's native prompt so it registers DockWater
            // in the Accessibility list automatically (moving from Downloads/DMG to /Applications re-registers once).
            defaults.set(currentPath, forKey: Self.axPromptedPathKey)
            let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(options)
        } else {
            // Subsequent clicks for the same path: open Accessibility Settings directly.
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
        }
        refresh(force: true)
    }

    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    private func setTrackingState(_ newState: DockTrackingState) {
        if newState != trackingState {
            trackingState = newState
            onStateChange?(newState)
        }
    }

    /// Called from the 60 Hz display loop. Uses AXObserver for instant events,
    /// polls at 60 Hz while cursor is near the Dock (captures live magnification),
    /// and throttles to ~8 Hz when cursor is away.
    func tick(now: TimeInterval) {
        let trusted = AXIsProcessTrusted()
        if trusted != hasAccessibilityPermission {
            hasAccessibilityPermission = trusted
            if trusted {
                attachAXObserverIfNeeded()
            } else {
                teardownAXObserver()
            }
            refresh(force: true)
            return
        }

        if trusted && axObserver == nil && (now - lastAXRetry) > 1.0 {
            lastAXRetry = now
            attachAXObserverIfNeeded()
        }

        let nearDock = isMouseNearDockEdge()
        let interval: TimeInterval = nearDock ? 0.0 : (trusted ? 0.12 : 0.25)
        if interval == 0.0 || (now - lastNonHoverPoll) >= interval {
            lastNonHoverPoll = now
            refresh(force: false)
        }
    }

    func refresh(force: Bool = false) {
        let trusted = AXIsProcessTrusted()
        if trusted != hasAccessibilityPermission {
            hasAccessibilityPermission = trusted
        }
        guard let geom = computeGeometry(trusted: trusted) else { return }
        if force || geom != lastGeometry {
            lastGeometry = geom
            onUpdate?(geom)
        }
    }

    private func isMouseNearDockEdge() -> Bool {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else {
            return false
        }
        let sf = screen.frame
        let dockDefaults = UserDefaults(suiteName: "com.apple.dock")
        let orientation = dockDefaults?.string(forKey: "orientation") ?? "bottom"
        switch orientation {
        case "left":
            return (mouse.x - sf.minX) < 150
        case "right":
            return (sf.maxX - mouse.x) < 150
        default:
            return (mouse.y - sf.minY) < 150
        }
    }

    private func installWorkspaceObservers() {
        let ws = NSWorkspace.shared.notificationCenter
        let names: [Notification.Name] = [
            NSWorkspace.didLaunchApplicationNotification,
            NSWorkspace.didTerminateApplicationNotification,
            NSWorkspace.didHideApplicationNotification,
            NSWorkspace.didUnhideApplicationNotification,
            NSWorkspace.didActivateApplicationNotification
        ]
        for name in names {
            let token = ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] notif in
                if let app = notif.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                   app.bundleIdentifier == "com.apple.dock" {
                    self?.teardownAXObserver()
                    self?.attachAXObserverIfNeeded()
                }
                self?.recomputeRunningExtraCount()
                self?.refresh(force: false)
            }
            workspaceObservers.append(token)
        }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    @objc private func screenParametersChanged() {
        refresh(force: true)
    }

    private func attachAXObserverIfNeeded() {
        guard AXIsProcessTrusted() else { return }
        guard let dockApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return
        }
        let pid = dockApp.processIdentifier
        if axObserver != nil && observedDockPID == pid {
            return
        }
        teardownAXObserver()

        var obs: AXObserver?
        let callback: AXObserverCallback = { _, _, _, refcon in
            guard let refcon else { return }
            let tracker = Unmanaged<DockTracker>.fromOpaque(refcon).takeUnretainedValue()
            DispatchQueue.main.async {
                tracker.refresh(force: false)
            }
        }

        let err = AXObserverCreate(pid, callback, &obs)
        guard err == .success, let validObserver = obs else { return }

        axObserver = validObserver
        observedDockPID = pid
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        let appElem = AXUIElementCreateApplication(pid)

        let notifications: [String] = [
            kAXMovedNotification,
            kAXResizedNotification,
            kAXLayoutChangedNotification,
            kAXCreatedNotification,
            kAXUIElementDestroyedNotification
        ]
        for n in notifications {
            AXObserverAddNotification(validObserver, appElem, n as CFString, selfPtr)
        }

        if let listElem = findDockListElement(root: appElem) {
            observedListElement = listElem
            for n in [kAXMovedNotification, kAXResizedNotification, kAXLayoutChangedNotification] {
                AXObserverAddNotification(validObserver, listElem, n as CFString, selfPtr)
            }
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(validObserver), .commonModes)
    }

    private func teardownAXObserver() {
        if let obs = axObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
        }
        axObserver = nil
        observedListElement = nil
        observedDockPID = 0
    }

    private func primaryScreenHeight() -> CGFloat {
        if let primary = NSScreen.screens.first(where: { $0.frame.origin == .zero }) {
            return primary.frame.height
        }
        return NSScreen.main?.frame.height ?? 1080
    }

    private func writeDiag(_ text: String, signature: String) {
        guard signature != lastDiagSignature else { return }
        lastDiagSignature = signature
        let logDir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs")
        let logFile = logDir.appendingPathComponent("DockWater-ax.log")
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] \(text)\n"
        try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        try? line.write(to: logFile, atomically: true, encoding: .utf8)
    }

    private func computeGeometry(trusted: Bool) -> DockGeometry? {
        if trusted {
            let (axRect, reason) = queryDockAXFrameDetailed()
            if let rawAXRect = axRect {
                setTrackingState(.exactAX)
                let screen = screenContaining(rect: rawAXRect) ?? NSScreen.main ?? NSScreen.screens.first
                let hidden = isRectMostlyOffScreen(rawAXRect, screen: screen)
                // Keep width/x 1:1 live during magnification hover, while preventing magnified icons
                // from stretching the water capsule taller than the resting glass Dock height.
                var clampedRect = rawAXRect
                if !isMouseNearDockEdge() && !hidden {
                    restingCapsuleHeight = rawAXRect.height
                    restingCapsuleMinY = rawAXRect.minY
                } else if let maxH = restingCapsuleHeight, clampedRect.height > maxH {
                    clampedRect.size.height = maxH
                    if let baseY = restingCapsuleMinY {
                        clampedRect.origin.y = baseY
                    }
                }
                writeDiag("trusted=true state=exactAX rect=\(NSStringFromRect(clampedRect)) raw=\(NSStringFromRect(rawAXRect))", signature: "exact:\(Int(clampedRect.width))x\(Int(clampedRect.height)):\(Int(clampedRect.minX))")
                smoothedFallbackFrame = clampedRect
                let adjusted = applyCalibration(to: clampedRect)
                let baseRadius = min(26, max(12, adjusted.height * 0.33))
                let radius = settings.cornerRadius > 0 ? CGFloat(settings.cornerRadius) : baseRadius
                return DockGeometry(
                    frame: adjusted,
                    cornerRadius: min(radius, adjusted.height * 0.5),
                    isHidden: hidden,
                    isExactAX: true
                )
            } else {
                setTrackingState(.axNodeUnavailable(reason))
                let tree = dumpDockAXTree()
                writeDiag("trusted=true state=unavailable reason=\(reason)\n\(tree)", signature: "unavail:\(reason)")
            }
        } else {
            setTrackingState(.needsPermission)
            writeDiag("trusted=false bundlePath=\(Bundle.main.bundlePath)", signature: "untrusted:\(Bundle.main.bundlePath)")
        }

        guard let estRect = estimateDockFrame() else { return nil }
        // Smooth fallback transitions when apps launch or quit.
        let target: NSRect
        if let prev = smoothedFallbackFrame {
            let k: CGFloat = 0.25
            let lerpRect = NSRect(
                x: prev.origin.x + (estRect.origin.x - prev.origin.x) * k,
                y: prev.origin.y + (estRect.origin.y - prev.origin.y) * k,
                width: prev.width + (estRect.width - prev.width) * k,
                height: prev.height + (estRect.height - prev.height) * k
            )
            if abs(lerpRect.width - estRect.width) < 0.5 && abs(lerpRect.origin.x - estRect.origin.x) < 0.5 {
                target = estRect
            } else {
                target = lerpRect
            }
        } else {
            target = estRect
        }
        smoothedFallbackFrame = target

        let adjusted = applyCalibration(to: target)
        let radius = min(CGFloat(settings.cornerRadius), adjusted.height * 0.5)
        return DockGeometry(
            frame: adjusted,
            cornerRadius: radius,
            isHidden: false,
            isExactAX: false
        )
    }

    private func applyCalibration(to rect: NSRect) -> NSRect {
        let dw = CGFloat(settings.widthAdjust)
        let dh = CGFloat(settings.heightAdjust)
        let dy = CGFloat(settings.yOffsetAdjust)
        let newW = max(120, rect.width + dw)
        let newH = max(24, rect.height + dh)
        let newX = rect.midX - newW * 0.5
        let newY = rect.minY + dy
        return NSRect(x: newX, y: newY, width: newW, height: newH)
    }

    private func screenContaining(rect: NSRect) -> NSScreen? {
        let mid = NSPoint(x: rect.midX, y: rect.midY)
        return NSScreen.screens.first(where: { $0.frame.insetBy(dx: -80, dy: -80).contains(mid) })
    }

    private func isRectMostlyOffScreen(_ rect: NSRect, screen: NSScreen?) -> Bool {
        guard let screen else { return false }
        let intersection = rect.intersection(screen.frame)
        if intersection.isNull || intersection.isEmpty { return true }
        let ratio = (intersection.width * intersection.height) / max(1, rect.width * rect.height)
        return ratio < 0.25
    }

    private func queryDockAXFrameDetailed() -> (NSRect?, String) {
        guard let dockApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return (nil, "未找到 Dock 进程")
        }
        let appElem = AXUIElementCreateApplication(dockApp.processIdentifier)

        let listElem: AXUIElement
        if let cached = observedListElement, copyElementFrame(cached) != nil {
            listElem = cached
        } else if let found = findDockListElement(root: appElem) {
            observedListElement = found
            listElem = found
        } else {
            return (nil, "未找到 Dock AXList 节点")
        }

        // First try the AXList container frame directly.
        if let listFrame = copyElementFrame(listElem) {
            let screen = screenContaining(rect: listFrame) ?? NSScreen.main
            let maxW = (screen?.frame.width ?? 2000) - 2
            let maxH = (screen?.frame.height ?? 1200) - 2
            let isHorizontalCapsule = listFrame.width > 80 && listFrame.width < maxW && listFrame.height > 24 && listFrame.height < 220
            let isVerticalCapsule = listFrame.height > 80 && listFrame.height < maxH && listFrame.width > 24 && listFrame.width < 220
            if isHorizontalCapsule || isVerticalCapsule {
                return (listFrame, "ok")
            }
        }

        // Fallback: compute the union of visible AXDockItem children inside AXList.
        if let unionFrame = unionOfChildFrames(of: listElem) {
            return (unionFrame, "ok")
        }
        return (nil, "AXList 尺寸异常且无有效子节点")
    }

    private func dumpDockAXTree() -> String {
        guard let dockApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first else {
            return "no dock app"
        }
        let appElem = AXUIElementCreateApplication(dockApp.processIdentifier)
        var lines: [String] = []
        dumpNode(appElem, depth: 0, lines: &lines)
        return lines.joined(separator: "\n")
    }

    private func dumpNode(_ node: AXUIElement, depth: Int, lines: inout [String]) {
        if depth > 3 || lines.count > 40 { return }
        let indent = String(repeating: "  ", count: depth)
        var roleVal: CFTypeRef?
        var subroleVal: CFTypeRef?
        let rErr = AXUIElementCopyAttributeValue(node, kAXRoleAttribute as CFString, &roleVal)
        AXUIElementCopyAttributeValue(node, kAXSubroleAttribute as CFString, &subroleVal)
        let role = (roleVal as? String) ?? "err:\(rErr.rawValue)"
        let subrole = (subroleVal as? String) ?? ""
        let frameStr = copyElementFrame(node).map { NSStringFromRect($0) } ?? "no-frame"
        lines.append("\(indent)\(role) [\(subrole)] \(frameStr)")

        var childrenVal: CFTypeRef?
        if AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenVal) == .success,
           let children = childrenVal as? [AXUIElement] {
            for child in children.prefix(8) {
                dumpNode(child, depth: depth + 1, lines: &lines)
            }
        }
    }

    private func copyElementFrame(_ elem: AXUIElement) -> NSRect? {
        var posVal: CFTypeRef?
        var sizeVal: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(elem, kAXPositionAttribute as CFString, &posVal) == .success,
            AXUIElementCopyAttributeValue(elem, kAXSizeAttribute as CFString, &sizeVal) == .success,
            let posAX = posVal, let sizeAX = sizeVal
        else {
            return nil
        }

        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard
            AXValueGetValue(posAX as! AXValue, .cgPoint, &pt),
            AXValueGetValue(sizeAX as! AXValue, .cgSize, &sz),
            sz.width > 10, sz.height > 10
        else {
            return nil
        }

        let pHeight = primaryScreenHeight()
        let appKitY = pHeight - pt.y - sz.height
        return NSRect(x: pt.x, y: appKitY, width: sz.width, height: sz.height)
    }

    private func unionOfChildFrames(of listElem: AXUIElement) -> NSRect? {
        var childrenVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(listElem, kAXChildrenAttribute as CFString, &childrenVal) == .success,
              let children = childrenVal as? [AXUIElement],
              !children.isEmpty
        else {
            return nil
        }
        var unionRect = NSRect.null
        for child in children {
            if let f = copyElementFrame(child) {
                unionRect = unionRect.isNull ? f : unionRect.union(f)
            }
        }
        guard !unionRect.isNull, unionRect.width > 80, unionRect.height > 20 else {
            return nil
        }
        // Small symmetric glass bezel padding around the outer Dock items.
        return unionRect.insetBy(dx: -8, dy: -6)
    }

    private func findDockListElement(root: AXUIElement) -> AXUIElement? {
        var candidates: [(AXUIElement, NSRect)] = []
        collectListElements(node: root, depth: 0, into: &candidates)
        // Prefer the capsule-shaped list (not a full-screen wrapper or tiny menu).
        if let best = candidates.first(where: { (_, f) in
            (f.width > 120 && f.height > 24 && f.height < 220) ||
            (f.height > 120 && f.width > 24 && f.width < 220)
        }) {
            return best.0
        }
        return candidates.first?.0
    }

    private func collectListElements(node: AXUIElement, depth: Int, into results: inout [(AXUIElement, NSRect)]) {
        if depth > 4 { return }
        var roleVal: CFTypeRef?
        if AXUIElementCopyAttributeValue(node, kAXRoleAttribute as CFString, &roleVal) == .success,
           let role = roleVal as? String,
           role == (kAXListRole as String) {
            let f = copyElementFrame(node) ?? .zero
            results.append((node, f))
        }

        var childrenVal: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, kAXChildrenAttribute as CFString, &childrenVal) == .success,
              let children = childrenVal as? [AXUIElement]
        else {
            return
        }
        for child in children {
            collectListElements(node: child, depth: depth + 1, into: &results)
        }
    }

    private func recomputeRunningExtraCount() {
        let dockDefaults = UserDefaults(suiteName: "com.apple.dock")
        let persistentApps = dockDefaults?.array(forKey: "persistent-apps") as? [[String: Any]] ?? []
        let showRecents = dockDefaults?.object(forKey: "show-recents") as? Bool ?? true
        let recentApps = showRecents ? (dockDefaults?.array(forKey: "recent-apps") as? [[String: Any]] ?? []) : []

        var pinnedBundleIDs = Set<String>()
        for entry in persistentApps {
            if let tileData = entry["tile-data"] as? [String: Any],
               let bid = tileData["bundle-identifier"] as? String {
                pinnedBundleIDs.insert(bid)
            }
        }
        for entry in recentApps {
            if let tileData = entry["tile-data"] as? [String: Any],
               let bid = tileData["bundle-identifier"] as? String {
                pinnedBundleIDs.insert(bid)
            }
        }

        cachedExtraRunningCount = NSWorkspace.shared.runningApplications.filter { app in
            guard app.activationPolicy == .regular, let bid = app.bundleIdentifier else { return false }
            return bid != "com.apple.finder" && !pinnedBundleIDs.contains(bid)
        }.count
    }

    /// Zero-permission fallback estimating the native bottom Dock capsule geometry.
    private func estimateDockFrame() -> NSRect? {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return nil }
        let sf = screen.frame
        let vf = screen.visibleFrame
        let dockDefaults = UserDefaults(suiteName: "com.apple.dock")

        let orientation = dockDefaults?.string(forKey: "orientation") ?? "bottom"
        if orientation != "bottom" {
            let margin = orientation == "left" ? max(60, vf.minX - sf.minX) : max(60, sf.maxX - vf.maxX)
            let h = min(sf.height * 0.65, 640)
            let x = orientation == "left" ? sf.minX + 6 : sf.maxX - margin + 6
            return NSRect(x: x, y: sf.midY - h * 0.5, width: max(48, margin - 12), height: h)
        }

        let bottomReserve = vf.minY - sf.minY
        let tileSize = CGFloat(dockDefaults?.double(forKey: "tilesize") ?? 52.0)
        let effectiveTile = max(32.0, min(96.0, tileSize))

        let persistentApps = dockDefaults?.array(forKey: "persistent-apps") as? [[String: Any]] ?? []
        let persistentOthers = dockDefaults?.array(forKey: "persistent-others") as? [[String: Any]] ?? []
        let showRecents = dockDefaults?.object(forKey: "show-recents") as? Bool ?? true
        let recentApps = showRecents ? (dockDefaults?.array(forKey: "recent-apps") as? [[String: Any]] ?? []) : []

        let runningExtra = cachedExtraRunningCount

        // Finder + persistent apps + recent apps + extra running apps + others + Trash
        let iconCount = 1 + persistentApps.count + recentApps.count + runningExtra + persistentOthers.count + 1
        let itemStep = effectiveTile + 11.0
        let separatorExtra: CGFloat = ((runningExtra > 0 || !recentApps.isEmpty) ? 18.0 : 0.0) + 18.0
        let estWidth = min(sf.width - 24.0, CGFloat(iconCount) * itemStep + separatorExtra + 22.0)

        let capsuleHeight: CGFloat
        let bottomPad: CGFloat
        if bottomReserve > 20 {
            bottomPad = max(5.0, min(10.0, bottomReserve * 0.09))
            capsuleHeight = max(44.0, min(bottomReserve - bottomPad * 1.6, effectiveTile + 20.0))
        } else {
            bottomPad = 6.0
            capsuleHeight = effectiveTile + 18.0
        }

        let x = sf.midX - estWidth * 0.5
        let y = sf.minY + bottomPad
        return NSRect(x: x, y: y, width: estWidth, height: capsuleHeight)
    }
}
