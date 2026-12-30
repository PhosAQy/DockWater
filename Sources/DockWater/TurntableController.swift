import AppKit
import QuartzCore

struct TurntableLayout: Equatable {
    static let size = CGSize(width: 180, height: 200)
    static let recordRadius: CGFloat = 70
    static let coverRadius: CGFloat = 38
    static let restingRadius: CGFloat = 38

    static func radius(at pull: CGFloat) -> CGFloat {
        restingRadius + (recordRadius - restingRadius) * pull
    }

    static func recordCenter(above: Bool, pull: CGFloat = 1) -> CGPoint {
        // With the spindle exactly on the clipping edge, half the label stays visible.
        above ? CGPoint(x: 78 + 5 * pull, y: 72 * pull)
              : CGPoint(x: size.width - 83 * pull, y: 46 + 26 * pull)
    }

    // The bearing belongs to the Dock, independent of the moving record.
    static func pivot(above: Bool) -> CGPoint {
        above ? CGPoint(x: 39, y: 10) : CGPoint(x: size.width - 10, y: 78)
    }

    let frame: CGRect
    let bounds: CGRect
    let dockTop: CGFloat
    var rightFlightBounds: CGRect {
        CGRect(x: bounds.minX, y: 0, width: bounds.width + 230, height: max(bounds.height, dockTop + 152))
    }

    var rightFlightFrame: CGRect {
        CGRect(origin: frame.origin, size: CGSize(width: ceil(rightFlightBounds.width * scale),
                                                 height: ceil(rightFlightBounds.height * scale)))
    }
    let scale: CGFloat
    let above: Bool
    let entry: CGRect

    init(dock: CGRect, screen: CGRect) {
        let margin = dock.minX - screen.minX
        // With a full-width Dock, open above its left edge instead of covering
        // the first app or letting the record escape onto the next display.
        above = margin < 118
        let desired = min(1.12, max(0.82, dock.height / 73))
        scale = above ? min(0.85, desired) : min(desired, margin / Self.size.width)
        let w = ceil(Self.size.width * scale), h = ceil(Self.size.height * scale)
        let x = above ? dock.minX : dock.minX - w
        let y = above ? dock.maxY : max(screen.minY, dock.minY - 10)
        dockTop = (dock.maxY - y) / scale
        // Extend the flight path towards the screen edge. Keep the Dock-side
        // origin and the hit area fixed even when there is extra space.
        let extra = min(floor(90 * scale), max(0, x - screen.minX))
        frame = CGRect(x: x - extra, y: y, width: w + extra, height: h)
        bounds = CGRect(x: -extra / scale, y: 0, width: Self.size.width + extra / scale, height: Self.size.height)
        entry = CGRect(x: dock.minX, y: dock.minY, width: (above ? 78 : 34) * scale, height: dock.height)
    }

    func contains(_ point: CGPoint, pull: CGFloat) -> Bool {
        if entry.contains(point) { return true }
        let x = (point.x - frame.minX) / scale + bounds.minX
        let y = (point.y - frame.minY) / scale
        let pivot = Self.pivot(above: above)
        let rest = Self.recordCenter(above: above, pull: 0)
        let center = Self.recordCenter(above: above, pull: pull)
        let radius = Self.radius(at: pull)
        // Retain the original hit area as the disc slides out from under the cursor.
        return y >= -3 && x <= Self.size.width && (hypot(x - rest.x, y - rest.y) < Self.restingRadius + 5
            || hypot(x - center.x, y - center.y) < radius + 6 || hypot(x - pivot.x, y - pivot.y) < 16)
    }
}

struct TurntablePose {
    let center: CGPoint
    let scale: CGFloat
    let armTransform: CGAffineTransform
    let shadowTransform: CGAffineTransform
    static let stylus = CGPoint(x: -34.18, y: 4.80)
    static let clearance: CGFloat = 0.8

    init(pull: CGFloat, above: Bool, cue: CGFloat = 0, progress: CGFloat = 0, needleHeight: CGFloat = 0) {
        center = TurntableLayout.recordCenter(above: above, pull: pull)
        let radius = TurntableLayout.radius(at: pull)
        scale = radius / TurntableLayout.recordRadius
        let pivot = TurntableLayout.pivot(above: above)
        // Intersect the fixed-length arm with the playing groove. Even halfway
        // through a hover reversal the ruby is on that same groove.
        let dx = center.x - pivot.x, dy = center.y - pivot.y
        let distance = hypot(dx, dy)
        let length = hypot(Self.stylus.x, Self.stylus.y)
        let groove = radius * (0.90 - 0.25 * progress * (1 - cue))
        let cosine = (length * length + distance * distance - groove * groove) / (2 * distance * length)
        // Swing outwards about the bearing, leaving only a sub-point vertical
        // separation for the final contact. Keep the projected shaft rigid.
        let swing = 0.50 * needleHeight + 0.10 * cue
        let angle = atan2(dy, dx) + (above ? 1 : -1) * (acos(max(-1, min(1, cosine))) + swing)
        let rotation = atan2(Self.stylus.y, -Self.stylus.x) - angle
        var arm = CGAffineTransform(scaleX: -1, y: 1).rotated(by: rotation)
        shadowTransform = arm
        arm.b += min(1, 12 * needleHeight) * Self.clearance / Self.stylus.x
        armTransform = arm
    }
}

struct TurntableMotion {
    private enum Phase { case idle, raise, exchange, present, hold }
    private var phase = Phase.idle
    private var elapsed: CGFloat = 0
    private var track: NowPlaying?
    private(set) var direction = TrackDirection.next
    var needsRightSpace: Bool { direction == .previous && (phase == .raise || phase == .exchange) }
    private(set) var cover: CGImage?
    private(set) var outgoingCover: CGImage?
    private(set) var outgoingAngle: CGFloat = 0
    private var outgoingRPM: CGFloat = 0
    private var wasPlaying = false
    private(set) var flight: CGFloat?
    private(set) var cue: CGFloat = 0
    private(set) var progress: CGFloat = 0
    private var elevation: CGFloat = 0
    var needleHeight: CGFloat { ease(elevation) }
    // Send the command during the approach, leaving the last few degrees
    // for the system player to confirm that audio has actually started.
    var readyForPlayback: Bool { awaitingDrop || elevation <= 0.35 }
    private(set) var landed = false
    var awaitingDrop: Bool { phase == .raise || phase == .exchange || phase == .present }
    private(set) var pull: CGFloat = 0
    private(set) var angle: CGFloat = 0
    private var velocity: CGFloat = 0
    private var speed: CGFloat = 0
    static let playingRPM: CGFloat = 9
    var steadySpin: Bool {
        phase == .idle && (pull == 0 || pull == 1) && elevation == 0 && speed == Self.playingRPM
    }

    private func ease(_ progress: CGFloat) -> CGFloat {
        let t = min(1, max(0, progress))
        return t * t * (3 - 2 * t)
    }

    mutating func update(track next: NowPlaying?, cover artwork: CGImage?, direction requested: TrackDirection, hovered: Bool,
                         reduced: Bool, dt interval: CGFloat, preparingPlay: Bool = false, wallTime: TimeInterval = Date().timeIntervalSince1970) {
        // The compositor keeps turning at 9 rpm while the water is asleep.
        // Account for the whole interval, but start a new gesture with a short step.
        let dt = min(1.0 / 30, interval)
        if steadySpin && interval > dt { spin(playing: true, dt: interval - dt) }
        landed = false
        let playing = next?.isPlaying == true
        if track == nil || next == nil || reduced { elevation = playing ? 0 : 1 }
        // Finish the current arc before reversing. Keep the incoming cover
        // attached to its disc until the opposite handoff can start.
        let deferReversal = phase == .exchange && requested != direction && !reduced && next != nil
        if reduced || next == nil {
            phase = .idle
            cue = 0
            flight = nil
            outgoingCover = nil
        } else if let next, let track, !next.sameTrack(as: track), phase != .exchange {
            direction = requested
            if phase != .raise {
                wasPlaying = track.isPlaying
                phase = .raise
                elapsed = 0
            }
        }
        if !deferReversal { track = next }
        if phase != .raise && phase != .exchange {
            let fraction = next.flatMap { $0.duration > 0 ? $0.position(at: wallTime) / $0.duration : nil } ?? 0
            progress = CGFloat(fraction)
        }

        switch phase {
        case .idle:
            cover = artwork
            advance(open: hovered, playing: playing, reduced: reduced, dt: dt, preparingPlay: preparingPlay)
        case .raise:
            // Lift vertically before drawing out the record for an exchange.
            moveNeedle(up: true, dt: dt)
            if elevation == 1 { slide(open: true, dt: dt) }
            spin(playing: wasPlaying, dt: dt)
            if pull >= 0.95 && elevation == 1 {
                elapsed += dt
                cue = max(cue, ease(elapsed / 0.22))
                // Allow late artwork to arrive without showing an empty slot.
                if elapsed >= 0.22 && (artwork != nil || elapsed >= 0.54) {
                    outgoingCover = cover
                    outgoingAngle = angle
                    outgoingRPM = speed
                    cover = artwork
                    // The incoming disc is already turning before it clears the slot.
                    angle = 0
                    speed = playing ? 13 : 4
                    pull = 1
                    velocity = 0
                    flight = 0
                    phase = .exchange
                    elapsed = 0
                }
            }
        case .exchange:
            // Further skips retarget the incoming disc, never the one in flight.
            elapsed += dt
            if !deferReversal { cover = artwork }
            // Travel direction never reverses the spin. The departing disc
            // coasts freely and the new one eases into the motor's speed.
            outgoingAngle -= outgoingRPM * .pi / 30 * dt
            outgoingRPM *= exp(-dt / 2.4)
            spin(playing: playing, dt: dt, response: 0.72)
            if elapsed < 0.78 {
                flight = elapsed / 0.78
            } else {
                flight = nil
                outgoingCover = nil
                phase = .present
                elapsed = 0
            }
        case .present:
            elapsed += dt
            cover = artwork
            cue = 1 - ease(elapsed / 0.18)
            if cue == 0 {
                moveNeedle(up: !playing, dt: dt)
                if elevation == (playing ? 0 : 1) {
                    // Only a completed exchange with the stylus down makes a ripple.
                    landed = playing
                    phase = .hold
                }
            }
            spin(playing: playing, dt: dt)
        case .hold:
            elapsed += dt
            cover = artwork
            advance(open: true, playing: playing, reduced: false, dt: dt, preparingPlay: preparingPlay)
            if elapsed >= 1.18 { phase = .idle }
        }
    }

    private mutating func moveNeedle(up: Bool, dt: CGFloat) {
        elevation = up ? min(1, elevation + dt / 0.18) : max(0, elevation - dt / 0.22)
    }

    mutating func advance(open: Bool, playing: Bool, reduced: Bool, dt: CGFloat, preparingPlay: Bool = false) {
        if reduced {
            pull = open ? 1 : 0
            elevation = playing ? 0 : 1
            velocity = 0
            speed = 0
            return
        }
        slide(open: open, dt: dt)
        if playing {
            // External commands already started the audio. Finish promptly.
            elevation = elevation <= 0.16 ? 0 : max(0, elevation - dt / 0.105)
        } else if preparingPlay {
            // Wait just above the groove, without starting the motor early.
            elevation = min(elevation, max(0.16, elevation - dt / 0.20))
        } else {
            moveNeedle(up: true, dt: dt)
        }
        spin(playing: playing, dt: dt)
    }

    // The spring preserves its velocity if hover changes mid-slide.
    private mutating func slide(open: Bool, dt: CGFloat) {
        let target: CGFloat = open ? 1 : 0
        if pull == target && velocity == 0 { return }
        let k: CGFloat = open ? 12 : 14
        let decay = exp(-k * dt)
        let offset = pull - target
        let slope = velocity + k * offset
        pull = target + (offset + slope * dt) * decay
        velocity = (velocity - k * slope * dt) * decay
        if abs(target - pull) < 0.001 && abs(velocity) < 0.02 {
            pull = target
            velocity = 0
        }
    }

    private mutating func spin(playing: Bool, dt: CGFloat, response: CGFloat = 0.23) {
        let rpm: CGFloat = playing ? Self.playingRPM : 0
        speed += (rpm - speed) * (1 - exp(-dt / response))
        if abs(speed - rpm) < 0.01 { speed = rpm }
        angle = (angle - speed * .pi / 30 * dt).truncatingRemainder(dividingBy: 2 * .pi)
    }

    var moving: Bool { phase != .idle || (pull > 0 && pull < 1) || (elevation > 0 && elevation < 1) || speed != 0 }
}

// The cover and grooves spin together. A separate specular reflection slides
// across them near the fixed light source as the surface turns.
final class TurntableFace {
    let root = CALayer()
    final class Disc {
        let platter = CALayer()
        let rotating = CALayer()
        private var steadySpin = false
        let reflection = CALayer()
        private let label = CALayer()
        private(set) var cover: CGImage?

        init(vinyl: CGImage, grooves: CGImage, glint: CGImage) {
            let radius = TurntableLayout.recordRadius
            let inset = radius - TurntableLayout.coverRadius
            platter.bounds = CGRect(x: 0, y: 0, width: radius * 2, height: radius * 2)
            platter.contents = vinyl
            platter.shadowRadius = 4
            platter.shadowOffset = CGSize(width: 0, height: -2)
            platter.shadowOpacity = 0.55
            platter.shadowPath = CGPath(ellipseIn: platter.bounds, transform: nil)

            rotating.frame = platter.bounds
            rotating.contents = grooves
            platter.addSublayer(rotating)
            label.frame = platter.bounds.insetBy(dx: inset, dy: inset)
            label.contentsGravity = .resizeAspectFill
            label.cornerRadius = TurntableLayout.coverRadius
            label.masksToBounds = true
            label.backgroundColor = NSColor(white: 0.14, alpha: 1).cgColor
            label.borderColor = NSColor.white.withAlphaComponent(0.32).cgColor
            label.borderWidth = 0.65
            rotating.addSublayer(label)

            reflection.frame = platter.bounds
            reflection.contents = glint
            platter.addSublayer(reflection)
            let spindle = CALayer()
            spindle.frame = CGRect(x: radius - 1.5, y: radius - 1.5, width: 3, height: 3)
            spindle.cornerRadius = 1.5
            spindle.backgroundColor = NSColor(white: 0.10, alpha: 1).cgColor
            spindle.borderWidth = 0.75
            spindle.borderColor = NSColor(white: 0.88, alpha: 1).cgColor
            platter.addSublayer(spindle)
        }

        func setCover(_ image: CGImage?, fade: Bool) {
            guard image !== cover else { return }
            if fade {
                let transition = CATransition()
                transition.type = .fade
                transition.duration = 0.18
                label.add(transition, forKey: "artwork")
            } else {
                label.removeAnimation(forKey: "artwork")
            }
            cover = image
            label.contents = image
        }

        func place(at point: CGPoint, angle: CGFloat, tilt: CGFloat, bank: CGFloat = 0, scale: CGFloat = 1,
                   steady: Bool = false) {
            platter.position = point
            // Project the tilted vinyl and its rotating label as one rigid disc.
            platter.setAffineTransform(CGAffineTransform(rotationAngle: bank).scaledBy(x: scale, y: scale * cos(tilt)))
            rotating.setAffineTransform(CGAffineTransform(rotationAngle: angle))
            if steady != steadySpin {
                steadySpin = steady
                if steady {
                    let turn = CABasicAnimation(keyPath: "transform.rotation.z")
                    turn.fromValue = angle
                    turn.toValue = angle - 2 * CGFloat.pi
                    turn.duration = 60 / Double(TurntableMotion.playingRPM)
                    turn.repeatCount = .infinity
                    turn.timingFunction = CAMediaTimingFunction(name: .linear)
                    rotating.add(turn, forKey: "spin")
                } else {
                    rotating.removeAnimation(forKey: "spin")
                }
            }

            // Drive the light from the actual disc angle, including its coast
            // to a stop. Compensate for the bank of a disc in flight.
            let drift = 0.31 * sin(angle) + 0.065 * sin(2 * angle + 0.6)
            reflection.setAffineTransform(CGAffineTransform(rotationAngle: drift - bank + tilt * 0.34))
            reflection.opacity = Float(0.78 + 0.16 * cos(2 * angle - 0.45) + 0.06 * sin(angle))
        }
    }

    let current: Disc
    let outgoing: Disc
    private let armShadow = CALayer()
    let arm = CALayer()
    let bearing = CALayer()

    init() {
        root.anchorPoint = .zero
        root.masksToBounds = true
        let vinyl = Self.vinyl(), grooves = Self.grooves(), glint = Self.glint()
        current = Disc(vinyl: vinyl, grooves: grooves, glint: glint)
        outgoing = Disc(vinyl: vinyl, grooves: grooves, glint: glint)
        root.addSublayer(current.platter)
        root.addSublayer(outgoing.platter)
        outgoing.platter.isHidden = true

        arm.bounds = CGRect(x: 0, y: 0, width: 84, height: 84)
        let shaft = Self.tonearm()
        arm.contents = shaft
        // Cast the raised arm's shadow on the original groove, not above the hinge.
        armShadow.bounds = arm.bounds
        armShadow.contents = Self.image(size: 124) { ctx in
            let rect = CGRect(x: -62, y: -62, width: 124, height: 124)
            ctx.clip(to: rect, mask: shaft)
            ctx.setFillColor(gray: 0, alpha: 1)
            ctx.fill(rect)
        }
        armShadow.shadowOffset = .zero
        armShadow.shadowRadius = 2.5
        armShadow.shadowOpacity = 1
        root.addSublayer(armShadow)
        root.addSublayer(arm)
        bearing.bounds = CGRect(x: 0, y: 0, width: 24, height: 24)
        bearing.contents = Self.bearingCap()
        root.addSublayer(bearing)
    }

    func display(_ motion: TurntableMotion, layout: TurntableLayout) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let reverse = motion.direction == .previous
        root.bounds = reverse && motion.flight != nil ? layout.rightFlightBounds : layout.bounds
        root.setAffineTransform(CGAffineTransform(scaleX: layout.scale, y: layout.scale))
        let pose = TurntablePose(pull: motion.pull, above: layout.above, cue: motion.cue,
                                  progress: motion.progress, needleHeight: motion.needleHeight)
        current.setCover(motion.cover, fade: current.cover !== motion.cover && motion.flight != 0 && motion.cover != nil
                         && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        outgoing.platter.isHidden = motion.flight == nil
        outgoing.setCover(motion.outgoingCover, fade: false)
        if let t = motion.flight {
            // Reverse the travel and roll, never mirror the artwork or the arm.
            let seat = pose.center
            let arc = sin(.pi * t)
            let sign: CGFloat = reverse ? -1 : 1
            var departure = CGPoint(x: seat.x - sign * 268 * t * t, y: seat.y + 48 * arc)
            if reverse && !layout.above {
                // Clear the top of the Dock before crossing its left edge.
                let rise = min(1, t / 0.4)
                departure.y = seat.y + (layout.dockTop + 74 - seat.y) * rise * rise * (3 - 2 * rise)
            }
            let fade = reverse ? min(1, max(0, (t - 0.58) / 0.36)) : 0
            outgoing.platter.opacity = Float(1 - fade * fade * (3 - 2 * fade))
            outgoing.place(at: departure, angle: motion.outgoingAngle,
                           tilt: 0.44 * arc, bank: -sign * 0.12 * arc * arc, scale: reverse ? 1 - 0.5 * t * t : 1)
            let remaining = pow(min(1, (1 - t) / 0.88), 1.5)
            let clearance = TurntableLayout.recordRadius + 9
            let entry = reverse ? layout.bounds.minX - clearance : layout.bounds.maxX + clearance
            let arrival = CGPoint(x: seat.x + (entry - seat.x) * remaining, y: seat.y - 4 * arc)
            // Keep the leading edge below the Dock lip until the disc clears it.
            let tilt = (reverse ? 0.44 : 0.9) * sin(min(1, remaining / 0.48) * .pi / 2)
            current.place(at: arrival, angle: motion.angle, tilt: tilt, bank: -sign * 0.10 * arc * arc)
        } else {
            current.place(at: pose.center, angle: motion.angle, tilt: 0, scale: pose.scale, steady: motion.steadySpin)
        }
        let pivot = TurntableLayout.pivot(above: layout.above)
        if bearing.position != pivot {
            bearing.position = pivot
            bearing.setAffineTransform(CGAffineTransform(rotationAngle: layout.above ? -.pi / 2 : 0))
            arm.position = pivot
            armShadow.position = pivot
        }
        arm.setAffineTransform(pose.armTransform)
        armShadow.setAffineTransform(pose.shadowTransform)
        armShadow.opacity = Float(motion.needleHeight) * 0.46
    }

    private static func image(size: Int, draw: (CGContext) -> Void) -> CGImage {
        let px = size * 3
        let ctx = CGContext(data: nil, width: px, height: px, bitsPerComponent: 8, bytesPerRow: px * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.scaleBy(x: 3, y: 3)
        ctx.translateBy(x: CGFloat(size) / 2, y: CGFloat(size) / 2)
        draw(ctx)
        return ctx.makeImage()!
    }

    private static func circle(_ radius: CGFloat) -> CGRect {
        CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)
    }

    private static func vinyl() -> CGImage {
        image(size: 156) { ctx in
            ctx.setFillColor(red: 0.045, green: 0.046, blue: 0.060, alpha: 1)
            ctx.fillEllipse(in: circle(78))
            // Soft, opposing bands of light on the lacquer.
            let slices = 720
            for i in 0..<slices {
                let a = CGFloat(i) * 2 * .pi / CGFloat(slices)
                let d = cos(a + 0.82)
                let glint = 0.115 * pow(abs(d), 18) + 0.075 * pow(abs(cos(a - 0.62)), 9)
                ctx.setFillColor(red: 0.07 + glint, green: 0.075 + glint,
                                 blue: 0.09 + glint * 1.13, alpha: 1)
                ctx.move(to: .zero)
                ctx.addArc(center: .zero, radius: 76.5, startAngle: a, endAngle: a + 0.014, clockwise: false)
                ctx.fillPath()
            }
            ctx.setLineWidth(0.85)
            for r: CGFloat in [43.5, 45.5, 74, 77.5] {
                ctx.setStrokeColor(gray: 1, alpha: r > 77 ? 0.56 : 0.22)
                ctx.strokeEllipse(in: circle(r))
            }
        }
    }

    private static func grooves() -> CGImage {
        image(size: 156) { ctx in
            for i in 0..<20 {
                let r = 47.0 + CGFloat(i) * 1.35
                ctx.setLineWidth(i % 8 == 0 ? 0.95 : 0.48)
                ctx.setStrokeColor(gray: 0, alpha: 0.72)
                ctx.strokeEllipse(in: circle(r))
                ctx.setLineWidth(0.32)
                ctx.setStrokeColor(gray: 1, alpha: i % 8 == 0 ? 0.28 : 0.13)
                ctx.strokeEllipse(in: circle(r + 0.52))
                let a = CGFloat(i / 6) * 2.48 + CGFloat(i) * 0.012
                ctx.setStrokeColor(gray: 1, alpha: 0.15)
                ctx.addArc(center: .zero, radius: r + 0.52, startAngle: a, endAngle: a + 0.56, clockwise: false)
                ctx.strokePath()
            }
        }
    }

    // Draw both opposing highlights once. Only the raised groove edges catch
    // the narrow bright streak. Nothing is painted over the artwork or spindle.
    private static func glint() -> CGImage {
        image(size: 156) { ctx in
            let light = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                                   colors: [0, 0.10, 0.60, 0.18, 0.04, 0.13, 0].map {
                                       NSColor(srgbRed: 0.87, green: 0.94, blue: 1, alpha: $0).cgColor
                                   } as CFArray, locations: [0, 0.33, 0.48, 0.54, 0.61, 0.68, 1])!
            ctx.rotate(by: -0.82)
            for side in 0...1 {
                ctx.setAlpha(side == 0 ? 0.62 : 1)
                for i in 0..<20 {
                    let r = 47.52 + CGFloat(i) * 1.35
                    let bend = (r - 60) * 0.20 + sin(CGFloat(i) * 2.4) * 0.55
                    ctx.saveGState()
                    ctx.setLineWidth(i % 8 == 0 ? 1.05 : 0.75)
                    ctx.addArc(center: .zero, radius: r, startAngle: -0.48, endAngle: 0.48, clockwise: false)
                    ctx.replacePathWithStrokedPath()
                    ctx.clip()
                    ctx.drawLinearGradient(light, start: CGPoint(x: 0, y: bend - r * 0.36),
                                           end: CGPoint(x: 0, y: bend + r * 0.36), options: [])
                    ctx.restoreGState()
                }
                ctx.rotate(by: .pi)
            }
        }
    }

    private static func tonearm() -> CGImage {
        image(size: 124) { ctx in
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: NSColor.black.cgColor)
            let shaft = CGMutablePath()
            shaft.move(to: .zero)
            shaft.addLine(to: CGPoint(x: -28, y: 0))
            shaft.addQuadCurve(to: CGPoint(x: -38, y: 5), control: CGPoint(x: -33, y: 0))
            shaft.addLine(to: CGPoint(x: -46, y: 10))
            for (width, value): (CGFloat, CGFloat) in [(5.5, 0.10), (4, 0.60), (2.25, 0.86), (0.85, 1)] {
                ctx.addPath(shaft)
                ctx.setStrokeColor(gray: value, alpha: 1)
                ctx.setLineWidth(width)
                ctx.strokePath()
                ctx.setShadow(offset: .zero, blur: 0, color: nil)
            }
            // Angled headshell, brass cartridge and ruby stylus.
            ctx.saveGState()
            ctx.translateBy(x: -44, y: 9)
            ctx.rotate(by: -0.55)
            let box = CGRect(x: -7.5, y: -4.5, width: 15, height: 9)
            let head = CGPath(roundedRect: box, cornerWidth: 2.2, cornerHeight: 2.2, transform: nil)
            ctx.addPath(head)
            ctx.setFillColor(red: 0.12, green: 0.13, blue: 0.16, alpha: 1)
            ctx.setStrokeColor(gray: 0.9, alpha: 1)
            ctx.setLineWidth(0.85)
            ctx.drawPath(using: .fillStroke)
            ctx.setFillColor(red: 1, green: 0.72, blue: 0.35, alpha: 1)
            ctx.fill(CGRect(x: -6, y: -3.1, width: 3, height: 6.2))
            ctx.setFillColor(red: 1, green: 0.24, blue: 0.15, alpha: 1)
            ctx.fill(CGRect(x: -6, y: -6, width: 3, height: 2))
            ctx.restoreGState()
        }
    }

    // The bracket, screw and brushed metal highlight never turn with the arm.
    private static func bearingCap() -> CGImage {
        image(size: 36) { ctx in
            ctx.setFillColor(gray: 0.15, alpha: 1)
            ctx.fill(CGRect(x: 0, y: -5, width: 16, height: 10))
            ctx.setFillColor(gray: 0.68, alpha: 1)
            ctx.fill(CGRect(x: 0, y: -3.5, width: 16, height: 7))
            ctx.setFillColor(gray: 0.97, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 1.5, width: 16, height: 1.5))
            ctx.setShadow(offset: CGSize(width: 0, height: -1), blur: 3, color: NSColor.black.cgColor)
            ctx.setFillColor(gray: 0.11, alpha: 1)
            ctx.fillEllipse(in: circle(10))
            ctx.setShadow(offset: .zero, blur: 0, color: nil)
            let metal = CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(), colorComponents:
                [1, 1, 0.50, 1, 0.97, 1, 0.35, 1], locations: [0, 0.42, 0.56, 1], count: 4)!
            for r: CGFloat in [9, 4] {
                ctx.saveGState()
                ctx.addEllipse(in: circle(r))
                ctx.clip()
                ctx.drawLinearGradient(metal, start: CGPoint(x: -r, y: r), end: CGPoint(x: r, y: -r), options: [])
                ctx.restoreGState()
                ctx.setFillColor(gray: 0.13, alpha: 1)
                ctx.fillEllipse(in: circle(r == 9 ? 7 : 1.45))
            }
        }
    }
}

final class TurntableController {
    var landed: Bool { motion.landed }
    var readyForPlayback: Bool {
        layout == nil || motion.readyForPlayback || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
    var awaitingDrop: Bool { motion.awaitingDrop }
    private var panel: NSPanel?
    private lazy var face = TurntableFace()
    private var layout: TurntableLayout?
    private var motion = TurntableMotion()
    private var previousTime: TimeInterval = 0
    private var lastHover: TimeInterval = -.infinity

    func hide() {
        panel?.orderOut(nil)
        if let layout { face.display(TurntableMotion(), layout: layout) }
        layout = nil
        lastHover = -.infinity
        motion = TurntableMotion()
    }

    func update(dock: CGRect, visible: Bool, track: NowPlaying?, cover: CGImage?, direction: TrackDirection,
                preparingPlay: Bool, now: TimeInterval) -> Bool {
        guard visible, dock.width > dock.height,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(CGPoint(x: dock.midX, y: dock.midY)) }) else {
            if layout != nil { hide() }
            return false
        }
        let next = TurntableLayout(dock: dock, screen: screen.frame)
        if panel == nil {
            let p = NSPanel(contentRect: next.frame, styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.dockWindow)) - 1)
            p.hidesOnDeactivate = false
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = false
            p.ignoresMouseEvents = true
            p.animationBehavior = .none
            p.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
            p.contentView?.wantsLayer = true
            p.contentView?.layer?.addSublayer(face.root)
            panel = p
        }
        let changed = layout != next
        let wasExtended = motion.needsRightSpace
        if next.contains(NSEvent.mouseLocation, pull: motion.pull) { lastHover = now }
        let wasMoving = motion.moving
        let before = motion.pull
        let previousProgress = motion.progress
        let previousHeight = motion.needleHeight
        motion.update(track: track, cover: cover, direction: direction, hovered: now - lastHover < 0.12,
                      reduced: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
                      dt: max(0, now - previousTime), preparingPlay: preparingPlay)
        previousTime = now
        if changed || wasExtended != motion.needsRightSpace {
            panel?.setFrame(motion.needsRightSpace ? next.rightFlightFrame : next.frame, display: false)
            layout = next
        }
        if changed || face.current.cover !== motion.cover || wasMoving || motion.moving || before != motion.pull
            || previousProgress != motion.progress || previousHeight != motion.needleHeight {
            face.display(motion, layout: next)
        }
        if panel?.isVisible == false { panel?.orderFrontRegardless() }
        return motion.moving && !motion.steadySpin
    }
}
