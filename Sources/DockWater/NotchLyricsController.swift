import AppKit
import CoreText
import IOKit.hidsystem
import QuartzCore

enum TrackDirection { case previous, next }

// Now Playing identifies the song, but NetEase doesn't publish a queue index.
// Consume a button or media-key hint only on a confirmed change of track.
struct TrackNavigation {
    private var pending: (direction: TrackDirection, time: TimeInterval)?
    private var history = [NowPlaying]()
    private(set) var direction = TrackDirection.next

    mutating func request(_ command: PlaybackCommand, at time: TimeInterval) {
        guard command != .toggle else { return }
        pending = (command == .previous ? .previous : .next, time)
    }

    mutating func cancel(at time: TimeInterval) {
        if pending?.time == time { pending = nil }
    }

    mutating func mediaKey(_ data: Int, at time: TimeInterval) {
        // Only the first down event of an auxiliary media button.
        guard data & 0xffff == 0x0a00 else { return }
        switch Int32(data >> 16) {
        case NX_KEYTYPE_PREVIOUS, NX_KEYTYPE_REWIND: request(.previous, at: time)
        case NX_KEYTYPE_NEXT, NX_KEYTYPE_FAST: request(.next, at: time)
        default: break
        }
    }

    mutating func observe(from old: NowPlaying?, to new: NowPlaying, at time: TimeInterval) {
        guard let old, old.bundleIdentifier == new.bundleIdentifier else {
            self = TrackNavigation()
            return
        }
        guard !new.sameTrack(as: old) else { return }
        let back = new.sameTrack(as: history.last)
        let finished = old.position(at: new.timestampEpochMicros / 1_000_000) >= old.duration - 1.5
        if let pending, time - pending.time <= 2 {
            direction = pending.direction
        } else {
            direction = back && !finished ? .previous : .next
        }
        pending = nil
        if direction == .previous {
            if back { history.removeLast() } else { history.removeAll() }
        } else {
            if history.count == 32 { history.removeFirst() }
            history.append(old)
        }
    }
}

private final class LyricsPanel: NSPanel {
    // AppKit normally pushes a floating panel below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class PlaybackButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

extension NSView {
    func fadeForHover(visible: Bool, animated: Bool) {
        let opacity: CGFloat = visible ? 1 : 0
        if !animated { layer?.removeAnimation(forKey: "hover") }
        guard alphaValue != opacity else { return }
        let current = layer?.presentation()?.opacity ?? Float(alphaValue)
        alphaValue = opacity
        guard animated else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = current
        fade.toValue = opacity
        // Both views start in the same transaction. Matching curves keep
        // their combined opacity constant even if the pointer reverses.
        fade.duration = 0.135
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer?.add(fade, forKey: "hover")
    }
}

final class LyricPlaybackBar: NSView {
    private let buttons = PlaybackCommand.allCases.map { _ in PlaybackButton() }
    private var enteredAt: TimeInterval?
    private var hoverArea: CGRect?
    private var playing: Bool?
    var active: Bool { hoverArea != nil }
    var onCommand: ((PlaybackCommand) -> Void)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        for (button, command) in zip(buttons, PlaybackCommand.allCases) {
            button.isBordered = false
            button.imagePosition = .imageOnly
            button.contentTintColor = .white
            button.focusRingType = .none
            button.wantsLayer = true
            (button.cell as? NSButtonCell)?.highlightsBy = []
            button.setAccessibilityIdentifier("DockWater.Lyrics." + command.rawValue)
            button.target = self
            button.action = #selector(press(_:))
            addSubview(button)
        }
        configure(buttons[0], "backward.end.fill", "上一首")
        configure(buttons[2], "forward.end.fill", "下一首")
        alphaValue = 0
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func configure(_ button: NSButton, _ symbol: String, _ title: String) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)?
            .withSymbolConfiguration(.init(pointSize: 13, weight: .semibold))
        button.setAccessibilityLabel(title)
    }

    @objc private func press(_ sender: PlaybackButton) {
        guard active, let index = buttons.firstIndex(of: sender) else { return }
        onCommand?(PlaybackCommand.allCases[index])
    }

    func dismiss(animated: Bool = false) {
        enteredAt = nil
        hoverArea = nil
        fadeForHover(visible: false, animated: animated)
    }

    // Anchor the controls to the line under the pointer, even as the song advances.
    func update(pointer: CGPoint, lyric: CGRect, isPlaying: Bool, now: TimeInterval,
                animated: Bool) {
        let width = min(96, floor(lyric.maxX / 3) * 3)
        guard width >= 72, (hoverArea ?? lyric).contains(pointer),
              hoverArea == nil || hoverArea?.maxX == lyric.maxX else {
            dismiss(animated: animated)
            return
        }
        if !active {
            guard let enteredAt else { self.enteredAt = now; return }
            guard now >= enteredAt + 0.15 else { return }
            let x = min(lyric.maxX - width, round(lyric.midX - width / 2))
            frame = CGRect(x: x, y: 0, width: width, height: lyric.height)
            for (index, button) in buttons.enumerated() {
                button.frame = CGRect(x: CGFloat(index) * width / 3, y: 0, width: width / 3, height: lyric.height)
            }
            hoverArea = lyric.union(frame)
        }
        if playing != isPlaying {
            playing = isPlaying
            configure(buttons[1], isPlaying ? "pause.fill" : "play.fill", isPlaying ? "暂停" : "播放")
        }
        let local = CGPoint(x: pointer.x - frame.minX, y: pointer.y - frame.minY)
        for button in buttons {
            button.alphaValue = button.frame.contains(local) ? 1 : 0.85
        }
        fadeForHover(visible: true, animated: animated)
    }
}

// A single mask travels over the original text, including during scrolling.
// Core Text supplies the actual glyph advances for proportional fonts.
struct LyricSweep {
    struct Point {
        let time: Double
        let x: CGFloat
    }
    let points: [Point]

    init?(_ cue: LyricLine, font: NSFont, width: CGFloat) {
        guard width > 0, !cue.text.isEmpty, cue.end > cue.start else { return nil }
        let words = cue.words.isEmpty ? cue.estimatedWords : cue.words
        let string = NSAttributedString(string: cue.text, attributes: [.font: font])
        let line = CTLineCreateWithAttributedString(string)
        let inset = max(0, (width - CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))) / 2)
        var path: [Point] = []
        var x: CGFloat = 0
        for (i, word) in words.enumerated() {
            let next = i + 1 < words.count ? words[i + 1].start : cue.end
            let end = min(word.end, next, cue.end)
            guard end > word.start else { continue }
            // Two points at the same x keep the edge still during a vocal rest.
            if path.isEmpty || word.start > path.last!.time {
                path.append(Point(time: word.start, x: x))
            }
            let offset = CTLineGetOffsetForStringIndex(line, word.utf16End, nil)
            x = i == words.count - 1 || end == cue.end ? width : max(x, min(width, inset + offset))
            path.append(Point(time: end, x: x))
        }
        guard path.count >= 2 else { return nil }
        points = path
    }

    func edge(at time: Double) -> CGFloat {
        guard time > points[0].time else { return 0 }
        for (a, b) in zip(points, points.dropFirst()) where time <= b.time {
            return a.x + (b.x - a.x) * ((time - a.time) / (b.time - a.time))
        }
        return points.last!.x
    }

    // Hold the opening still. Follow the sung syllable at 60% of the
    // available width, then decelerate to leave the last words stationary.
    func scrollOffset(for edge: CGFloat, overflow: CGFloat) -> CGFloat {
        let visible = points.last!.x - overflow
        guard overflow > 0, visible > 0 else { return 0 }
        let x = edge - visible * 0.60
        let ramp = min(36, visible * 0.18, overflow / 2)
        if x < ramp {
            let t = max(0, x + ramp)
            return t * t / (4 * ramp)
        }
        if x > overflow - ramp {
            let t = max(0, overflow - x + ramp)
            return overflow - t * t / (4 * ramp)
        }
        return x
    }

    func install(on layer: CALayer, position: Double, rate: Double, overflow: CGFloat = 0) {
        let first = points[0].time
        let last = points.last!.time
        let mask = CAGradientLayer()
        let span = layer.bounds.width * 2 + 12
        mask.bounds = CGRect(x: 0, y: 0, width: span, height: layer.bounds.height + 8)
        mask.startPoint = CGPoint(x: 0, y: 0.5)
        mask.endPoint = CGPoint(x: 1, y: 0.5)
        mask.colors = [NSColor.white.cgColor, NSColor.white.withAlphaComponent(0.55).cgColor]
        mask.locations = [NSNumber(value: 0.5 - 1.5 / span), NSNumber(value: 0.5 + 1.5 / span)]
        mask.position = CGPoint(x: rate > 0 ? points.last!.x : edge(at: position), y: layer.bounds.midY)
        layer.mask = mask
        guard rate > 0, position < last else { return }
        let sweep = CAKeyframeAnimation(keyPath: "position.x")
        sweep.values = points.map { NSNumber(value: $0.x) }
        sweep.keyTimes = points.map { NSNumber(value: ($0.time - first) / (last - first)) }
        sweep.calculationMode = .linear
        sweep.duration = (last - first) / rate
        sweep.beginTime = mask.convertTime(CACurrentMediaTime(), from: nil) + (first - position) / rate
        sweep.fillMode = .backwards
        mask.add(sweep, forKey: "sweep")
        if overflow > 0 {
            // A line may only have two timestamps. Sample the curved pan
            // between them, retaining every word boundary and vocal rest.
            var offsets = [NSNumber(value: overflow)]
            var times = [NSNumber(value: 0)]
            for (a, b) in zip(points, points.dropFirst()) {
                let count = max(1, Int(ceil((b.x - a.x) / 3)))
                for index in 1...count {
                    let f = Double(index) / Double(count)
                    let x = a.x + (b.x - a.x) * f
                    let time = a.time + (b.time - a.time) * f
                    offsets.append(NSNumber(value: overflow - scrollOffset(for: x, overflow: overflow)))
                    times.append(NSNumber(value: (time - first) / (last - first)))
                }
            }
            let scroll = sweep.copy() as! CAKeyframeAnimation
            scroll.keyPath = "transform.translation.x"
            scroll.keyTimes = times
            scroll.values = offsets
            layer.add(scroll, forKey: "scroll")
        }
    }
}

// The outer clip spans the whole path between the app menu and the notch.
// Only the inner clip, which moves with the text, handles long lyrics.
final class LyricStrip: NSView {
    let line = NSView()
    private let dots = (0..<3).map { _ in CALayer() }
    static let countdownWidth: CGFloat = 24

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        line.wantsLayer = true
        line.layer?.masksToBounds = true
        addSubview(line)
        for (i, dot) in dots.enumerated() {
            dot.frame = CGRect(x: 3 + i * 7, y: 9, width: 4, height: 4)
            dot.cornerRadius = 2
            dot.opacity = 0
            line.layer?.addSublayer(dot)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func countdown(_ count: Int, color: NSColor, animated: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        for (index, dot) in dots.enumerated() {
            let opacity: Float = index >= 3 - count ? 1 : 0
            guard opacity != dot.opacity else { continue }
            dot.backgroundColor = color.cgColor
            if animated && count > 0 {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = dot.opacity
                fade.toValue = opacity
                fade.duration = 0.14
                dot.add(fade, forKey: "count")
            } else {
                dot.removeAnimation(forKey: "count")
            }
            dot.opacity = opacity
        }
    }

    // Animate only the text layer. The countdown, pan and karaoke mask keep
    // their own clocks, and no frame starts with an invisible lyric.
    func revealLine(_ text: CALayer, animated: Bool) {
        text.removeAnimation(forKey: "lineChange")
        guard animated else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.42
        fade.toValue = 1
        fade.duration = 0.10
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        text.add(fade, forKey: "lineChange")
    }

    func place(_ target: CGRect, animated: Bool, restoring: Bool = false) {
        let oldRight = line.frame.maxX
        // A reversal can arrive before the previous animation has finished.
        // Measure the edge currently on screen, not its previous destination.
        let currentRight = oldRight + (line.layer?.presentation()?.transform.m41 ?? 0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if let bounds = superview?.bounds, frame != bounds { frame = bounds }
        line.frame = target
        guard animated else {
            line.layer?.removeAnimation(forKey: "slide")
            line.layer?.removeAnimation(forKey: "restore")
            return
        }
        if restoring {
            // After a full collision the line may occupy the entire available
            // width. Fade back in without crossing the application menu.
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = 0.16
            line.layer?.add(fade, forKey: "restore")
        }
        guard restoring || oldRight != target.maxX else { return }
        let distance = restoring ? -min(48, target.minX) : currentRight - target.maxX
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = distance
        slide.toValue = 0
        slide.duration = distance > 0 ? 0.14 : 0.25
        slide.timingFunction = distance > 0
            ? CAMediaTimingFunction(controlPoints: 0.18, 0.55, 0.25, 1)
            : CAMediaTimingFunction(controlPoints: 0.23, 0.40, 0.28, 1)
        line.layer?.add(slide, forKey: "slide")
    }
}

enum NotchLayout {
    // During an overflow transition AX can briefly return the menu bar itself
    // or the transparent lyric window, neither of which is a status item.
    static func isIcon(role: String, subrole: String?, ownProcess: Bool, menuOwner: Bool) -> Bool {
        if role == kAXMenuBarRole || role == kAXWindowRole || role == kAXApplicationRole { return false }
        if subrole == "AXMenuExtra" { return true }
        if ownProcess { return role == kAXButtonRole }
        return !menuOwner || role != kAXMenuBarItemRole
    }

    static func track(leftArea: CGRect, menuWidth: CGFloat) -> CGRect {
        let left = ceil(leftArea.minX + menuWidth + 12)
        return CGRect(x: left, y: round(leftArea.midY - 11), width: floor(leftArea.maxX - 12) - left, height: 22)
    }

    static func frame(leftArea: CGRect, menuWidth: CGFloat, textWidth: CGFloat, iconEdge: CGFloat? = nil,
                      controlsActive: Bool = false) -> CGRect? {
        let edge = min(leftArea.maxX, iconEdge ?? leftArea.maxX)
        let right = floor(edge - 12)
        let track = track(leftArea: leftArea, menuWidth: menuWidth)
        let available = right - track.origin.x
        guard menuWidth > 0, available >= 32, leftArea.height >= 22 else { return nil }
        let fullWidth = ceil(textWidth) + 6
        guard edge == leftArea.maxX || fullWidth <= available || (controlsActive && available >= 72) else { return nil }
        let width = min(available, fullWidth)
        return CGRect(x: right - width, y: track.minY, width: width, height: 22)
    }

    private static func value(_ node: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(node, key as CFString, &result) == .success else { return nil }
        return result
    }

    // AX frames use top-left coordinates. Read only menu geometry, not titles.
    static func menuWidth(pid: pid_t, screens: [CGRect]) -> CGFloat? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.12)
        guard let menu = value(app, kAXMenuBarAttribute),
              let items = value(menu as! AXUIElement, kAXChildrenAttribute) as? [AXUIElement],
              !items.isEmpty else { return nil }
        var edge: CGFloat = 0
        for item in items {
            guard let pos = value(item, kAXPositionAttribute), let size = value(item, kAXSizeAttribute) else { return nil }
            var point = CGPoint.zero, dimensions = CGSize.zero
            guard AXValueGetValue(pos as! AXValue, .cgPoint, &point),
                  AXValueGetValue(size as! AXValue, .cgSize, &dimensions) else { return nil }
            guard dimensions.width > 0, let display = screens.first(where: {
                abs($0.minY - point.y) < 5 && point.x >= $0.minX && point.x < $0.maxX
            }) else { continue }
            edge = max(edge, point.x + dimensions.width - display.minX)
        }
        return edge > 0 ? edge : nil
    }

    // The system composites status items into one menu-bar window. Hit-test
    // only the strip next to the notch, skipping whole icons as we find them.
    static func iconEdge(area: CGRect, menuWidth: CGFloat) -> CGFloat? {
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.05)
        func element(at x: CGFloat) -> AXUIElement? {
            var element: AXUIElement?
            AXUIElementCopyElementAtPosition(system, Float(x), Float(area.midY), &element)
            return element
        }
        // The menu owner on a second display can differ from the frontmost app.
        guard let menu = element(at: area.minX + 24) else { return nil }
        var owner: pid_t = 0
        AXUIElementGetPid(menu, &owner)
        var edge = area.maxX
        var x = edge - 12
        while x > area.minX + menuWidth && edge - x <= 48 {
            defer { x -= 12 }
            guard let item = element(at: x) else { continue }
            var pid: pid_t = 0
            AXUIElementGetPid(item, &pid)
            if pid == getpid(), let id = value(item, kAXIdentifierAttribute) as? String,
               id.hasPrefix("DockWater.Lyrics.") { continue }
            guard let role = value(item, kAXRoleAttribute) as? String,
                  isIcon(role: role, subrole: role == kAXMenuBarItemRole ? value(item, kAXSubroleAttribute) as? String : nil,
                         ownProcess: pid == getpid(), menuOwner: pid == owner) else { continue }
            var point = CGPoint.zero
            if let pos = value(item, kAXPositionAttribute),
               AXValueGetValue(pos as! AXValue, .cgPoint, &point),
               point.y >= area.minY - 1, point.y < area.maxY, point.x > area.minX + menuWidth {
                x = min(x, point.x)
            }
            edge = x
        }
        return edge < area.maxX ? edge : nil
    }
}

// AX can temporarily report no space while macOS replaces its overflow items.
// Keep the last complete frame until the obstruction persists.
struct MenuObstruction {
    private var since: TimeInterval?

    mutating func shouldHide(at now: TimeInterval) -> Bool {
        if let since { return now - since >= 0.15 }
        since = now
        return false
    }

    mutating func clear() { since = nil }
}

final class NotchLyricsController {
    private let onStatus: (String) -> Void
    private let panel: LyricsPanel
    private let strip = LyricStrip()
    private let controls = LyricPlaybackBar()
    private let label = NSTextField(labelWithString: "")
    private var process: Process?
    private var reader: Task<Void, Never>?
    private var loading: Task<Void, Never>?
    private var albumMode = false
    private var wantsLyrics = false
    var onPlaybackChange: (() -> Void)?
    private var playRequest: (time: TimeInterval, sent: Bool)?
    var preparingPlay: Bool { playRequest != nil }
    private var missingSince: TimeInterval?
    private(set) var albumArtwork = AlbumArtwork.empty
    private(set) var albumTrack: NowPlaying?
    var albumDrive: Float? {
        albumTrack?.albumDrive(at: Date().timeIntervalSince1970, lyrics: lyrics)
    }
    private(set) var navigation = TrackNavigation()
    private var mediaKeys: Any?
    private var song: NowPlaying?
    private var lyrics: TimedLyrics?
    private var lastLine: LyricLine?
    private var needsRetiming = false
    private var offsetMS = 0
    private var nextUpdate: TimeInterval = 0
    private var nextStart: TimeInterval = 0
    private var nextMenuCheck: TimeInterval = 0
    private var nextIconCheck: TimeInterval = 0
    private var trackingUntil: TimeInterval = 0
    private var trackingTimer: Timer?
    private var menuPID: pid_t?
    private var menuWidth: CGFloat?
    private var iconEdge: CGFloat?
    private var confirmingCollapse = false
    private var hiddenByIcons = false
    private var obstruction = MenuObstruction()
    private var measuring = false

    init(onStatus: @escaping (String) -> Void) {
        self.onStatus = onStatus
        panel = LyricsPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
        panel.title = "DockWater 网易云歌词"
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.animationBehavior = .none
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.contentView?.wantsLayer = true
        panel.contentView?.addSubview(strip)
        panel.contentView?.addSubview(controls)
        controls.onCommand = { [weak self] command in
            guard let self, let song = self.song, song.bundleIdentifier == NowPlaying.netEaseID else { return }
            let time = ProcessInfo.processInfo.systemUptime
            if command == .toggle, self.albumMode, !song.isPlaying {
                // A second click during the approach cancels before dispatch.
                if self.playRequest?.sent == true { return }
                self.playRequest = self.playRequest == nil ? (time, false) : nil
                self.onPlaybackChange?()
                return
            }
            self.playRequest = nil
            self.send(command, for: song, at: time)
        }
        label.wantsLayer = true
        label.font = NSFont.systemFont(ofSize: 14, weight: .medium)
        label.lineBreakMode = .byClipping
        label.maximumNumberOfLines = 1
        label.usesSingleLineMode = true
        label.alignment = .right
        label.textColor = .white
        label.shadow = {
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.85)
            shadow.shadowOffset = NSSize(width: 0, height: -0.5)
            shadow.shadowBlurRadius = 2
            return shadow
        }()
        strip.line.addSubview(label)
    }

    func releasePlayIfReady(now: TimeInterval, ready: Bool) {
        guard let request = playRequest else { return }
        guard let song, !song.isPlaying, now - request.time < 1 else {
            playRequest = nil
            return
        }
        guard !request.sent, ready || now - request.time >= 0.24 else { return }
        playRequest?.sent = true
        send(.toggle, for: song, at: request.time)
    }

    private func send(_ command: PlaybackCommand, for song: NowPlaying, at time: TimeInterval) {
        guard let url = process?.executableURL else {
            playRequest = nil
            return
        }
        if albumMode { navigation.request(command, at: time) }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            do { try command.send(using: url, for: song) }
            catch {
                DispatchQueue.main.async { [weak self] in
                    if self?.playRequest?.time == time { self?.playRequest = nil }
                    self?.navigation.cancel(at: time)
                    self?.onStatus("暂时无法控制网易云音乐")
                }
            }
        }
    }

    private func hide() {
        controls.dismiss()
        strip.fadeForHover(visible: true, animated: false)
        panel.ignoresMouseEvents = true
        if panel.isVisible { panel.orderOut(nil) }
        hiddenByIcons = false
        obstruction.clear()
        lastLine = nil
    }

    private func unavailable(icons: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        if panel.isVisible {
            guard obstruction.shouldHide(at: now) else {
                trackingUntil = now + 0.45
                if menuWidth == nil { nextMenuCheck = 0 }
                return
            }
            hide()
        }
        hiddenByIcons = icons
        onStatus("左侧菜单空间不足")
    }

    private func stopTracking() {
        menuWidth = nil
        trackingTimer?.invalidate()
        trackingTimer = nil
        trackingUntil = 0
        menuPID = nil
        iconEdge = nil
        confirmingCollapse = false
        receive(nil)
    }

    private func closeStream() {
        playRequest = nil
        if let mediaKeys { NSEvent.removeMonitor(mediaKeys) }
        mediaKeys = nil
        reader?.cancel()
        reader = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        nextStart = 0
        missingSince = nil
    }

    func stop() {
        closeStream()
        stopTracking()
    }

    // Keep one metadata stream rather than launching a process per line or per frame.
    private func startStream() {
        guard let path = ["/opt/homebrew/bin/media-control", "/usr/local/bin/media-control"].first(where: {
            FileManager.default.isExecutableFile(atPath: $0)
        }) else {
            onStatus("需要安装 media-control")
            return
        }
        let child = Process()
        let pipe = Pipe()
        child.executableURL = URL(fileURLWithPath: path)
        let withArtwork = albumMode
        child.arguments = ["stream", "--no-diff", "--micros"] + (withArtwork ? [] : ["--no-artwork"])
        child.standardOutput = pipe
        child.standardError = FileHandle.nullDevice
        do { try child.run() } catch { onStatus("无法读取系统播放进度"); return }
        process = child
        if withArtwork && mediaKeys == nil {
            mediaKeys = NSEvent.addGlobalMonitorForEvents(matching: .systemDefined) { [weak self] event in
                guard event.subtype.rawValue == NX_SUBTYPE_AUX_CONTROL_BUTTONS else { return }
                self?.navigation.mediaKey(event.data1, at: ProcessInfo.processInfo.systemUptime)
            }
        }
        reader = Task.detached(priority: .utility) { [weak self] in
            var previousArt: Data?
            var artwork = AlbumArtwork.empty
            do {
                for try await line in pipe.fileHandleForReading.bytes.lines {
                    guard !Task.isCancelled else { return }
                    guard let event = try? JSONDecoder().decode(PlaybackUpdate.self, from: Data(line.utf8)) else { continue }
                    var update = event.payload
                    let data = withArtwork ? update?.artworkData : nil
                    if let data, data != previousArt {
                        previousArt = data
                        artwork = AlbumArtwork.decode(data)
                    }
                    update?.artworkData = nil
                    await self?.accept(update, artwork: data == nil ? .empty : artwork, from: child)
                }
            } catch { /* A closed stream is restarted by the next tick. */ }
            await self?.streamEnded(child)
        }
    }

    @MainActor private func streamEnded(_ child: Process) {
        guard process === child else { return }
        if child.isRunning { child.terminate() }
        process = nil
        missingSince = ProcessInfo.processInfo.systemUptime
    }

    @MainActor private func accept(_ update: NowPlaying?, artwork: AlbumArtwork, from child: Process) {
        guard process === child else { return }
        let now = ProcessInfo.processInfo.systemUptime
        // The stream can begin with an empty payload just before its real snapshot.
        guard let update else {
            if missingSince == nil { missingSince = now }
            return
        }
        missingSince = nil
        if albumMode {
            if update.isPlaying != albumTrack?.isPlaying || !update.sameTrack(as: albumTrack)
                || update.bundleIdentifier != albumTrack?.bundleIdentifier {
                playRequest = nil
                onPlaybackChange?()
            }
            navigation.observe(from: albumTrack, to: update, at: now)
            albumArtwork = albumArtwork.updating(with: artwork, changingTrack: !update.sameTrack(as: albumTrack))
            albumTrack = update
        }
        if wantsLyrics { receive(update) }
    }

    private func receive(_ update: NowPlaying?) {
        guard let update, update.bundleIdentifier == NowPlaying.netEaseID else {
            loading?.cancel()
            loading = nil
            song = nil
            lyrics = nil
            hide()
            onStatus("等待网易云音乐播放")
            return
        }
        let changed = !update.sameTrack(as: song)
        song = update
        needsRetiming = true
        guard changed else { return }
        lastLine = nil
        loading?.cancel()
        lyrics = nil
        onStatus("正在同步网易云歌词")
        loading = Task { @MainActor [weak self] in
            for attempt in 0...1 {
                do {
                    let result = try await NetEaseLyrics.load(update)
                    guard !Task.isCancelled, update.sameTrack(as: self?.song) else { return }
                    self?.lyrics = result
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    if case NetEaseLyrics.Failure.instrumental = error {
                        self?.onStatus("没有定时歌词 · 显示歌名")
                        return
                    }
                    if attempt == 0 {
                        try? await Task.sleep(for: .seconds(2))
                        if Task.isCancelled { return }
                    } else {
                        if case NetEaseLyrics.Failure.unmatched = error {
                            self?.onStatus("未匹配到歌曲 · 显示歌名")
                        } else {
                            self?.onStatus("歌词加载失败 · 显示歌名")
                        }
                    }
                }
            }
        }
    }

    func tick(now: TimeInterval, enabled: Bool, albumMode: Bool, offsetMS: Int) {
        if self.offsetMS != offsetMS {
            self.offsetMS = offsetMS
            needsRetiming = true
            nextUpdate = 0
        }
        let show = enabled && NSScreen.screens.contains { $0.auxiliaryTopLeftArea != nil }
        if self.albumMode != albumMode || wantsLyrics != show {
            // A fresh snapshot also supplies the current song when lyrics are
            // switched back on without waiting for the next playback change.
            closeStream()
            if !show { stopTracking() }
            self.albumMode = albumMode
            wantsLyrics = show
            if !albumMode {
                albumArtwork = .empty
                albumTrack = nil
                navigation = TrackNavigation()
            }
        }
        if enabled && !show { onStatus("等待带刘海的屏幕") }
        guard show || albumMode else { return }
        if process == nil, now >= nextStart {
            nextStart = now + 3
            startStream()
        }
        if let missingSince, now - missingSince > 0.4 {
            self.missingSince = nil
            if albumMode {
                albumArtwork = .empty
                albumTrack = nil
                navigation = TrackNavigation()
            }
            if show { receive(nil) }
        }
        guard show, trackingTimer == nil, now >= nextUpdate else { return }
        nextUpdate = now + (song?.playing == true ? 1.0 / 30 : 0.08)
        update(now: now)
    }

    // DockWater's render loop can drop to 6 Hz while idle. Sample the menu
    // independently during interaction, leaving interpolation to Core Animation.
    private func update(now: TimeInterval) {
        guard let screen = NSScreen.screens.first(where: { $0.auxiliaryTopLeftArea != nil }),
              let area = screen.auxiliaryTopLeftArea else {
            if trackingTimer != nil || panel.isVisible { stopTracking() }
            onStatus("等待带刘海的屏幕")
            return
        }
        let pointer = NSEvent.mouseLocation
        if song != nil && screen.frame.contains(pointer) && pointer.y >= area.minY - 10 {
            trackingUntil = now + 0.45
        }
        if song == nil || now >= trackingUntil {
            trackingTimer?.invalidate()
            trackingTimer = nil
        } else if trackingTimer == nil {
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                self.update(now: ProcessInfo.processInfo.systemUptime)
            }
            RunLoop.main.add(timer, forMode: .common)
            trackingTimer = timer
        }
        guard song != nil else { return }
        guard screen.visibleFrame.maxY <= area.minY + 1,
              let owner = NSWorkspace.shared.menuBarOwningApplication ?? NSWorkspace.shared.frontmostApplication
        else { menuPID = nil; menuWidth = nil; unavailable(); return }
        let pid = owner.processIdentifier
        if menuPID != pid {
            menuPID = pid
            menuWidth = nil
            nextMenuCheck = 0
        }
        if !measuring && (now >= nextMenuCheck || now >= nextIconCheck || trackingTimer != nil) {
            measuring = true
            let refreshMenu = now >= nextMenuCheck
            if refreshMenu { nextMenuCheck = now + 1 }
            nextIconCheck = now + 0.4
            let previousWidth = menuWidth
            let primaryHeight = NSScreen.screens.first?.frame.maxY ?? 0
            let axArea = CGRect(x: area.minX, y: primaryHeight - area.maxY, width: area.width, height: area.height)
            let frames = NSScreen.screens.map { screen in
                CGRect(x: screen.frame.minX, y: primaryHeight - screen.frame.maxY,
                       width: screen.frame.width, height: screen.frame.height)
            }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                let width = refreshMenu ? NotchLayout.menuWidth(pid: pid, screens: frames) : previousWidth
                let icons = width.flatMap { NotchLayout.iconEdge(area: axArea, menuWidth: $0) }
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    self.measuring = false
                    guard self.menuPID == pid else { return }
                    guard let width else { self.menuWidth = nil; self.unavailable(); return }
                    let missing = self.iconEdge != nil && icons == nil && width == self.menuWidth
                    if missing && !self.confirmingCollapse {
                        self.confirmingCollapse = true
                        self.nextIconCheck = 0
                        return
                    }
                    self.confirmingCollapse = false
                    guard width != self.menuWidth || icons != self.iconEdge else { return }
                    if icons != self.iconEdge {
                        self.trackingUntil = ProcessInfo.processInfo.systemUptime + 0.45
                    }
                    self.menuWidth = width
                    self.iconEdge = icons
                    self.display(in: area, menuWidth: width)
                }
            }
        }
        // Keep the previous frame until the new application's menu bounds arrive.
        guard let menuWidth else { return }
        display(in: area, menuWidth: menuWidth)
    }

    private func display(in area: CGRect, menuWidth: CGFloat) {
        guard let song else { return }
        let position = song.position(at: Date().timeIntervalSince1970) + (lyrics?.lead ?? 0) + Double(offsetMS) / 1000
        let presentation = lyrics?.presentation(at: position)
        let cue = presentation?.line
        let text = cue?.text ?? (song.title.isEmpty ? song.artist : song.title)
        let replacingLine = lastLine != nil && cue != nil && label.stringValue != text
        let changed = needsRetiming || lastLine != cue || label.stringValue != text
        let previous = changed ? label.stringValue : nil
        if changed { label.stringValue = text }
        let fit = label.intrinsicContentSize
        guard let frame = NotchLayout.frame(leftArea: area, menuWidth: menuWidth, textWidth: fit.width,
                                            iconEdge: iconEdge, controlsActive: controls.active) else {
            if let previous { label.stringValue = previous }
            unavailable(icons: iconEdge != nil)
            return
        }
        obstruction.clear()
        let track = NotchLayout.track(leftArea: area, menuWidth: menuWidth)
        var base = frame.offsetBy(dx: -track.minX, dy: -track.minY)
        // Add the countdown to the left only when it fits. The lyric and
        // buttons keep the same right edge as the dots appear and disappear.
        let spareWidth = base.minX
        let dots = albumMode && spareWidth >= LyricStrip.countdownWidth ? presentation?.dots ?? 0 : 0
        let prefix = dots > 0 ? LyricStrip.countdownWidth : 0
        base.origin.x -= prefix
        base.size.width += prefix
        let sameTrack = panel.frame == track && panel.isVisible
        let playing = song.isPlaying
        let pointer = NSEvent.mouseLocation
        let local = CGPoint(x: pointer.x - track.minX, y: pointer.y - track.minY)
        let animate = (sameTrack || hiddenByIcons) && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let canEnter = strip.line.layer?.animation(forKey: "slide") == nil && NSEvent.pressedMouseButtons == 0
        if sameTrack && (controls.active || canEnter) {
            controls.update(pointer: local, lyric: base, isPlaying: playing,
                            now: ProcessInfo.processInfo.systemUptime, animated: animate)
        } else {
            controls.dismiss(animated: animate)
        }
        let wasReplaced = strip.alphaValue == 0
        strip.fadeForHover(visible: !controls.active, animated: animate)
        panel.ignoresMouseEvents = !controls.active || !controls.frame.contains(local)
        // Finish fading the short line before laying a new, longer line under the buttons.
        if controls.active, let previous, strip.layer?.animation(forKey: "hover") != nil {
            label.stringValue = previous
            return
        }
        strip.countdown(dots, color: .white, animated: animate)
        if !changed && sameTrack && base == strip.line.frame { return }
        let sameSize = base.size == strip.line.frame.size
        if panel.frame != track { panel.setFrame(track, display: false) }
        strip.place(base, animated: animate && !wasReplaced, restoring: hiddenByIcons)
        hiddenByIcons = false
        if sameTrack && !changed && sameSize { return }
        lastLine = cue
        needsRetiming = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let overflow = max(0, ceil(fit.width) + 6 - frame.width)
        label.layer?.removeAnimation(forKey: "scroll")
        label.frame = CGRect(x: 3 + prefix, y: round((frame.height - fit.height) * 0.5),
                             width: ceil(fit.width), height: fit.height)
        label.layer?.mask = nil
        if let cue, let layer = label.layer, let font = label.font,
           let sweep = LyricSweep(cue, font: font, width: label.frame.width) {
            let offset = playing ? overflow : sweep.scrollOffset(for: sweep.edge(at: position), overflow: overflow)
            label.frame.origin.x = 3 + prefix - offset
            sweep.install(on: layer, position: position, rate: playing ? song.playbackRate : 0, overflow: overflow)
        }
        if replacingLine, let layer = label.layer {
            strip.revealLine(layer, animated: animate && sameTrack && !wasReplaced && !controls.active)
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
        if let cue {
            let timing = cue.words.isEmpty ? "按行估算高亮" : "逐字同步"
            onStatus(playing ? "网易云音乐 · \(timing)" : "已暂停 · 保留歌词")
        }
    }
}
