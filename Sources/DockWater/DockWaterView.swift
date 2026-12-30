import AppKit

final class DockWaterView: NSView {
    private let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
    private var cachedSandTexture: CGImage?
    private var cachedSandIsDark: Bool?

    var cornerRadius: CGFloat = 22.0
    /// True for the behind-Dock window whose frame includes AXList's top overhang; false inside the trimmed menu preview.
    var trimTopOverhang: Bool = true
    var opacityScale: CGFloat = 0.72
    var visibility: CGFloat = 0.0
    var frontHeights: [Float] = []
    var backHeights: [Float] = []
    var foam: [Float] = []
    var particles: [WaterParticle] = []
    var sandGrains: [SandGrain] = []
    var pianoKeys: [Float] = []
    var pour: PourSnapshot = PourSnapshot()
    var visualConfig: VisualConfig = .default
    var style: VisualStyle = .clearWater
    var albumGradient = AlbumGradient.fallback
    private lazy var albumFill = AlbumWaterFill()
    private var albumTransition = AlbumTransition()
    private var albumRipple: AlbumRipple?

    func updateAlbum(_ gradient: AlbumGradient, landed: Bool, now: TimeInterval) -> Bool {
        if landed {
            albumRipple = gradient == albumGradient ? nil : AlbumRipple(previous: albumGradient, front: 0)
            albumTransition = AlbumTransition(gradient)
        } else {
            albumTransition.change(to: gradient, at: now)
        }
        let next = albumTransition.sample(at: now)
        guard next != albumGradient else { return false }
        albumGradient = next
        return true
    }

    func advanceAlbumRipple(to front: Float?) {
        guard let front else { albumRipple = nil; return }
        albumRipple?.front = front
    }
    /// Override for offscreen preview; defaults to runtime detection of macOS 26 (Tahoe).
    var forceMacOS26Boost: Bool? = nil

    private var isMacOS26Frost: Bool {
        forceMacOS26Boost ?? (ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 26)
    }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)

        let alpha = max(0, min(1, opacityScale * visibility))
        guard alpha > 0.005 else { return }
        if style != .piano {
            guard frontHeights.count >= 2, backHeights.count >= 2 else { return }
        }

        let radius = min(cornerRadius, min(bounds.width, bounds.height) * 0.5)
        let clipPath = CGPath(
            roundedRect: bounds,
            cornerWidth: radius,
            cornerHeight: radius,
            transform: nil
        )

        ctx.saveGState()
        ctx.addPath(clipPath)
        ctx.clip()

        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let frost = isMacOS26Frost
        switch style {
        case .clearWater:
            let pal = Self.clearWaterPalette(isDark: isDark)
            drawOcean(
                ctx: ctx,
                alpha: frost ? min(1.0, alpha * 1.24) : alpha,
                isDark: isDark,
                palette: frost ? Self.tahoeBoost(pal, isClearWater: true, isDark: isDark) : pal,
                frostBoost: frost
            )
        case .ocean, .albumWave:
            let pal = isDark ? visualConfig.dark : visualConfig.light
            drawOcean(
                ctx: ctx,
                alpha: min(1.0, alpha * (frost ? 1.44 : 1.32)),
                isDark: isDark,
                palette: frost ? Self.tahoeBoost(pal, isClearWater: false, isDark: isDark) : pal,
                frostBoost: frost
            )
        case .honey:
            drawHoney(ctx: ctx, alpha: frost ? min(1.0, alpha * 1.18) : alpha, isDark: isDark, frostBoost: frost)
        case .dune:
            drawDune(ctx: ctx, alpha: frost ? min(1.0, alpha * 1.18) : alpha, isDark: isDark, frostBoost: frost)
        case .piano:
            drawPiano(ctx: ctx, alpha: min(1.0, alpha * (frost ? 1.44 : 1.38)), isDark: isDark)
        }

        if style != .piano && pour.active {
            let pourBoost: CGFloat = (style == .ocean || style == .albumWave) ? (frost ? 1.44 : 1.32) : (frost ? 1.22 : 1.0)
            drawPourStream(ctx: ctx, alpha: min(1.0, alpha * pourBoost), isDark: isDark)
        }

        ctx.restoreGState()
    }

    private func drawPourStream(ctx: CGContext, alpha: CGFloat, isDark: Bool) {
        let w = bounds.width
        let h = bounds.height
        let streamX = pour.topX * w
        let ceilingY = 0.895 * h
        let yTop = min(ceilingY, max(0, pour.streamTop * h))
        let yBot = min(yTop, max(0, pour.streamBottom * h))
        let sW = pour.streamWidth
        let ap = pour.aperture

        // Draw recessed glass opening (洞口) cleanly inside the Dock top border so stream never clips out.
        if ap > 0.02 {
            let holeRX: CGFloat = (style == .honey ? 9.5 : 8.2) * ap
            let holeRY: CGFloat = (style == .honey ? 3.2 : 2.8) * ap
            let holeRect = CGRect(x: streamX - holeRX, y: ceilingY - holeRY, width: holeRX * 2, height: holeRY * 2)

            // Soft recessed outer bezel highlight
            let ringRect = holeRect.insetBy(dx: -1.1, dy: -0.9)
            ctx.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: (isDark ? 0.28 : 0.62) * alpha * ap).cgColor)
            ctx.setLineWidth(1.0)
            ctx.strokeEllipse(in: ringRect)

            // Dark hollow interior depth
            ctx.setFillColor(NSColor(calibratedWhite: 0.04, alpha: (isDark ? 0.68 : 0.34) * alpha * ap).cgColor)
            ctx.fillEllipse(in: holeRect)
        }

        guard yTop - yBot > 1.5 && sW > 0.02 else { return }

        let midY = (yTop + yBot) * 0.5
        if style == .dune {
            // Pouring dry matte sand speckles cascading strictly out of the top opening onto the growing heap.
            let p0 = CGMutablePath()
            let p1 = CGMutablePath()
            let p2 = CGMutablePath()
            let count = 28
            for k in 0..<count {
                let raw = (CGFloat(k) / CGFloat(count) + pour.phase * 2.2).truncatingRemainder(dividingBy: 1.0)
                let y = yTop - raw * (yTop - yBot)
                var hash = UInt32(truncatingIfNeeded: k &* 2654435761)
                hash ^= hash >> 13; hash &*= 0x5BD1E995; hash ^= hash >> 15
                let jx = (CGFloat(hash & 0xFF) / 255.0 - 0.5) * (4.6 * sW + raw * 3.0)
                let r = 0.85 + CGFloat((hash >> 8) & 0xFF) / 255.0 * 0.72
                let rect = CGRect(x: streamX + jx - r, y: y - r, width: r * 2, height: r * 2)
                switch k % 3 {
                case 0: p0.addEllipse(in: rect)
                case 1: p1.addEllipse(in: rect)
                default: p2.addEllipse(in: rect)
                }
            }
            let c0 = NSColor(calibratedRed: 0.95, green: 0.88, blue: 0.71, alpha: 0.92 * alpha)
            let c1 = NSColor(calibratedRed: 0.82, green: 0.68, blue: 0.48, alpha: 0.92 * alpha)
            let c2 = NSColor(calibratedRed: 0.56, green: 0.43, blue: 0.28, alpha: 0.90 * alpha)
            for (path, col) in [(p2, c2), (p1, c1), (p0, c0)] where !path.isEmpty {
                ctx.addPath(path); ctx.setFillColor(col.cgColor); ctx.fillPath()
            }
            return
        }

        // Plumb vertical liquid stream emerging strictly from INSIDE the oval opening (zero border clipping!).
        let topHalf: CGFloat = (style == .honey ? 5.2 : 4.2) * sW
        let botHalf: CGFloat = (style == .honey ? 3.2 : 2.4) * sW
        let streamPath = CGMutablePath()
        streamPath.move(to: CGPoint(x: streamX - topHalf, y: yTop))
        streamPath.addQuadCurve(to: CGPoint(x: streamX - botHalf, y: yBot), control: CGPoint(x: streamX - (topHalf + botHalf) * 0.44, y: midY))
        streamPath.addLine(to: CGPoint(x: streamX + botHalf, y: yBot))
        streamPath.addQuadCurve(to: CGPoint(x: streamX + topHalf, y: yTop), control: CGPoint(x: streamX + (topHalf + botHalf) * 0.44, y: midY))
        streamPath.closeSubpath()

        let bodyColor: NSColor
        let sheenColor: NSColor
        switch style {
        case .clearWater:
            bodyColor = isDark
                ? NSColor(displayP3Red: 0.86, green: 0.94, blue: 1.00, alpha: 0.46 * alpha)
                : NSColor(displayP3Red: 0.66, green: 0.80, blue: 0.94, alpha: 0.40 * alpha)
            sheenColor = NSColor(displayP3Red: 1.00, green: 1.00, blue: 1.00, alpha: 0.85 * alpha)
        case .ocean:
            bodyColor = NSColor(displayP3Red: 0.04, green: 0.58, blue: 1.00, alpha: 0.96 * alpha)
            sheenColor = NSColor(displayP3Red: 0.86, green: 0.97, blue: 1.00, alpha: 0.92 * alpha)
        case .albumWave:
            bodyColor = albumGradient.color(at: albumGradient.stops.count / 2).withAlphaComponent(alpha)
            sheenColor = .white.withAlphaComponent(alpha * 0.92)
        default: // honey
            bodyColor = NSColor(displayP3Red: 1.00, green: 0.84, blue: 0.14, alpha: 0.95 * alpha)
            sheenColor = NSColor(displayP3Red: 1.00, green: 0.98, blue: 0.72, alpha: 0.88 * alpha)
        }

        ctx.addPath(streamPath)
        ctx.setFillColor(bodyColor.cgColor)
        ctx.fillPath()

        // Specular animated shimmer line running straight down the vertical stream.
        let sheenPath = CGMutablePath()
        sheenPath.move(to: CGPoint(x: streamX - topHalf * 0.34, y: yTop))
        sheenPath.addLine(to: CGPoint(x: streamX - botHalf * 0.30, y: yBot))
        ctx.addPath(sheenPath)
        ctx.setStrokeColor(sheenColor.cgColor)
        ctx.setLineWidth(max(0.8, 1.25 * sW))
        ctx.setLineCap(.round)
        ctx.setLineDash(phase: -pour.phase * 95.0, lengths: [10.0, 5.0])
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])

        // Tiny bright impact crown collar where the vertical stream meets the rising pool.
        if pour.streamTop > 0.86 && yBot < h * 0.80 {
            let rx = (style == .honey ? 5.6 : 6.8) * sW
            let ry: CGFloat = (style == .honey ? 2.0 : 2.6) * sW
            ctx.setFillColor(sheenColor.cgColor)
            ctx.fillEllipse(in: CGRect(x: streamX - rx, y: max(0, yBot - ry * 0.4), width: rx * 2, height: ry * 1.4))
        }

        // Re-stroke front lip arc of the recessed hole slightly so the stream looks tucked INSIDE it!
        if ap > 0.02 && pour.streamTop > 0.86 {
            let holeRX: CGFloat = (style == .honey ? 9.5 : 8.2) * ap
            let holeRY: CGFloat = (style == .honey ? 3.2 : 2.8) * ap
            let frontLip = CGMutablePath()
            frontLip.addArc(
                center: .zero,
                radius: holeRX,
                startAngle: .pi,
                endAngle: 0,
                clockwise: true,
                transform: CGAffineTransform(translationX: streamX, y: ceilingY).scaledBy(x: 1, y: holeRY / max(0.1, holeRX))
            )
            ctx.addPath(frontLip)
            ctx.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: (isDark ? 0.32 : 0.68) * alpha * ap).cgColor)
            ctx.setLineWidth(0.95)
            ctx.strokePath()
        }
    }

    private static let clearWaterDark = PaletteConfig(
        backTop: [0.80, 0.89, 0.96, 0.22],
        backBottom: [0.58, 0.72, 0.84, 0.08],
        frontTop: [0.94, 0.98, 1.00, 0.44],
        frontMid: [0.76, 0.87, 0.96, 0.22],
        frontBottom: [0.52, 0.68, 0.82, 0.14],
        foamBand: [0.97, 0.995, 1.00, 0.56],
        crestStroke: [1.00, 1.00, 1.00, 0.88],
        foamTuft: [0.98, 0.995, 1.00, 0.82],
        bubble: [0.95, 0.985, 1.00, 0.58],
        spray: [0.99, 0.998, 1.00, 0.90]
    )

    private static let clearWaterLight = PaletteConfig(
        backTop: [0.56, 0.70, 0.84, 0.18],
        backBottom: [0.36, 0.52, 0.68, 0.07],
        frontTop: [0.70, 0.82, 0.92, 0.36],
        frontMid: [0.48, 0.64, 0.80, 0.19],
        frontBottom: [0.30, 0.46, 0.62, 0.12],
        foamBand: [1.00, 1.00, 1.00, 0.68],
        crestStroke: [1.00, 1.00, 1.00, 0.94],
        foamTuft: [1.00, 1.00, 1.00, 0.88],
        bubble: [1.00, 1.00, 1.00, 0.64],
        spray: [1.00, 1.00, 1.00, 0.92]
    )

    private static func clearWaterPalette(isDark: Bool) -> PaletteConfig {
        isDark ? clearWaterDark : clearWaterLight
    }

    /// Boosts body opacity, crest line contrast, and foam punch specifically to cut through
    /// macOS 26 (Tahoe)'s heavier Liquid Glass frosted blur without affecting macOS 27.
    private static func tahoeBoost(_ pal: PaletteConfig, isClearWater: Bool, isDark: Bool) -> PaletteConfig {
        func boostAlpha(_ arr: [Double], factor: Double, cap: Double = 1.0) -> [Double] {
            guard arr.count >= 4 else { return arr }
            return [arr[0], arr[1], arr[2], min(cap, arr[3] * factor)]
        }
        var out = pal
        if isClearWater {
            out.backTop = boostAlpha(pal.backTop, factor: 1.55, cap: 0.44)
            out.backBottom = boostAlpha(pal.backBottom, factor: 1.50, cap: 0.24)
            out.frontTop = boostAlpha(pal.frontTop, factor: 1.60, cap: isDark ? 0.72 : 0.62)
            out.frontMid = boostAlpha(pal.frontMid, factor: 1.65, cap: isDark ? 0.46 : 0.38)
            out.frontBottom = boostAlpha(pal.frontBottom, factor: 1.55, cap: 0.28)
        } else {
            out.backTop = boostAlpha(pal.backTop, factor: 1.15)
            out.backBottom = boostAlpha(pal.backBottom, factor: 1.15)
            out.frontTop = boostAlpha(pal.frontTop, factor: 1.12)
            out.frontMid = boostAlpha(pal.frontMid, factor: 1.12)
            out.frontBottom = boostAlpha(pal.frontBottom, factor: 1.12)
        }
        out.foamBand = boostAlpha(pal.foamBand, factor: 1.38)
        out.crestStroke = [1.0, 1.0, 1.0, 1.0]
        out.foamTuft = boostAlpha(pal.foamTuft, factor: 1.30)
        out.bubble = boostAlpha(pal.bubble, factor: 1.30)
        out.spray = boostAlpha(pal.spray, factor: 1.18)
        return out
    }

    private func drawOcean(ctx: CGContext, alpha: CGFloat, isDark: Bool, palette pal: PaletteConfig, frostBoost: Bool) {
        let foamCfg = visualConfig.foam

        // The rear layer never crosses the front surface. Use a single fill for
        // album water so blue from the ocean palette can't bleed through it.
        if style != .albumWave {
            ctx.saveGState()
            ctx.addPath(makeWaterPath(heights: backHeights))
            ctx.clip()
            drawVerticalGradient(ctx: ctx, colors: [
                pal.color(pal.backTop, alphaScale: alpha),
                pal.color(pal.backBottom, alphaScale: alpha)
            ])
            ctx.restoreGState()
        }

        ctx.saveGState()
        ctx.addPath(makeWaterPath(heights: frontHeights))
        ctx.clip()
        if style == .albumWave {
            ctx.saveGState()
            ctx.setAlpha(alpha)
            albumFill.draw(in: ctx, bounds: bounds, front: frontHeights, back: backHeights, gradient: albumGradient, ripple: albumRipple)
            ctx.restoreGState()
        } else {
            drawVerticalGradient(ctx: ctx, colors: [
                pal.color(pal.frontTop, alphaScale: alpha),
                pal.color(pal.frontMid, alphaScale: alpha),
                pal.color(pal.frontBottom, alphaScale: alpha)
            ], locations: [0.0, 0.42, 1.0])
        }

        // 3. Only a local audio attack lights up the surface.
        if foam.count == frontHeights.count {
            let maxThick = CGFloat(foamCfg.bandThickness) * (frostBoost ? 1.28 : 1.0)
            let foamPath = makeFoamBandPath(heights: frontHeights, foam: foam, maxThickness: maxThick)
            ctx.addPath(foamPath)
            ctx.setFillColor(pal.color(pal.foamBand, alphaScale: alpha))
            ctx.fillPath()
        }

        // 4. Submerged froth bubbles beneath the crests (batched by alpha bucket)
        let bubblePathA = CGMutablePath()
        let bubblePathB = CGMutablePath()
        for p in particles where p.isBubble {
            let lifeRatio = CGFloat(max(0, min(1, p.life / max(0.01, p.maxLife))))
            guard lifeRatio > 0.04 else { continue }
            let cx = CGFloat(p.x) * bounds.width
            let cy = min(bounds.height - CGFloat(p.radius), CGFloat(p.y) * bounds.height)
            let r = CGFloat(p.radius)
            let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
            if lifeRatio > 0.5 {
                bubblePathA.addEllipse(in: rect)
            } else {
                bubblePathB.addEllipse(in: rect)
            }
        }
        if !bubblePathA.isEmpty {
            ctx.addPath(bubblePathA)
            ctx.setFillColor(pal.color(pal.bubble, alphaScale: alpha * 0.90))
            ctx.fillPath()
        }
        if !bubblePathB.isEmpty {
            ctx.addPath(bubblePathB)
            ctx.setFillColor(pal.color(pal.bubble, alphaScale: alpha * 0.42))
            ctx.fillPath()
        }
        ctx.restoreGState()

        // 5. Keep a fine, subdued outline on travelling waves, even at their highest point.
        let lineW = max(0.5, CGFloat(foamCfg.crestLineWidth) * (frostBoost ? 1.48 : 1.0))
        let crestPath = makeCrestPath(heights: frontHeights, halfStroke: lineW * 0.5)
        ctx.addPath(crestPath)
        let outlineAlpha = alpha * (style == .clearWater ? 0.68 : 0.48)
        ctx.setStrokeColor(pal.color(pal.crestStroke, alphaScale: frostBoost ? outlineAlpha * 1.25 : outlineAlpha))
        ctx.setLineWidth(lineW)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()

        // 6. White glints stay at the struck bands as the wave moves on.
        if foam.count == frontHeights.count {
            let w = bounds.width
            let h = bounds.height
            let count = frontHeights.count
            let thresh = Float(foamCfg.tuftThreshold)
            let tuftScale = CGFloat(foamCfg.tuftSize)
            let tuftStrong = CGMutablePath()
            let tuftSoft = CGMutablePath()
            for i in 1..<(count - 1) {
                let f = foam[i]
                guard f > thresh else { continue }
                let u = CGFloat(i) / CGFloat(count - 1)
                let px = u * w
                let py = min(h - 1.2, CGFloat(frontHeights[i]) * h)
                let r = CGFloat(0.9) + CGFloat(f) * tuftScale
                let rect = CGRect(x: px - r * 1.15, y: py - r * 0.85, width: r * 2.3, height: r * 1.5)
                if f > thresh + 0.25 {
                    tuftStrong.addEllipse(in: rect)
                } else {
                    tuftSoft.addEllipse(in: rect)
                }
            }
            if !tuftSoft.isEmpty {
                ctx.addPath(tuftSoft)
                ctx.setFillColor(pal.color(pal.foamTuft, alphaScale: alpha * 0.50))
                ctx.fillPath()
            }
            if !tuftStrong.isEmpty {
                ctx.addPath(tuftStrong)
                ctx.setFillColor(pal.color(pal.foamTuft, alphaScale: alpha * 1.4))
                ctx.fillPath()
            }
        }

        // 7. Droplets from the same local attacks.
        let sprayStrong = CGMutablePath()
        let spraySoft = CGMutablePath()
        for p in particles where !p.isBubble {
            let lifeRatio = CGFloat(max(0, min(1, p.life / max(0.01, p.maxLife))))
            guard lifeRatio > 0.04 else { continue }
            let cx = CGFloat(p.x) * bounds.width
            let cy = min(bounds.height - CGFloat(p.radius), CGFloat(p.y) * bounds.height)
            let r = CGFloat(p.radius)
            let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
            if lifeRatio > 0.45 {
                sprayStrong.addEllipse(in: rect)
            } else {
                spraySoft.addEllipse(in: rect)
            }
        }
        if !spraySoft.isEmpty {
            ctx.addPath(spraySoft)
            ctx.setFillColor(pal.color(pal.spray, alphaScale: alpha * 0.42))
            ctx.fillPath()
        }
        if !sprayStrong.isEmpty {
            ctx.addPath(sprayStrong)
            ctx.setFillColor(pal.color(pal.spray, alphaScale: alpha * 0.94))
            ctx.fillPath()
        }
    }

    private func drawHoney(ctx: CGContext, alpha: CGFloat, isDark: Bool, frostBoost: Bool) {
        // Bright sunlit golden-yellow honey (luminous & clear behind Liquid Glass)
        let backPath = makeWaterPath(heights: backHeights)
        ctx.saveGState()
        ctx.addPath(backPath)
        ctx.clip()
        let backColors: [CGColor] = isDark
            ? [
                NSColor(calibratedRed: 1.00, green: 0.84, blue: 0.16, alpha: 0.68 * alpha).cgColor,
                NSColor(calibratedRed: 0.88, green: 0.64, blue: 0.06, alpha: 0.54 * alpha).cgColor
            ]
            : [
                NSColor(calibratedRed: 1.00, green: 0.84, blue: 0.18, alpha: 0.60 * alpha).cgColor,
                NSColor(calibratedRed: 0.90, green: 0.65, blue: 0.07, alpha: 0.46 * alpha).cgColor
            ]
        drawVerticalGradient(ctx: ctx, colors: backColors)
        ctx.restoreGState()

        // Main luminous golden honey body
        let frontPath = makeWaterPath(heights: frontHeights)
        ctx.saveGState()
        ctx.addPath(frontPath)
        ctx.clip()
        let frontColors: [CGColor] = isDark
            ? [
                NSColor(calibratedRed: 1.00, green: 0.95, blue: 0.36, alpha: 0.96 * alpha).cgColor,
                NSColor(calibratedRed: 1.00, green: 0.81, blue: 0.12, alpha: 0.92 * alpha).cgColor,
                NSColor(calibratedRed: 0.92, green: 0.62, blue: 0.05, alpha: 0.86 * alpha).cgColor
            ]
            : [
                NSColor(calibratedRed: 1.00, green: 0.94, blue: 0.32, alpha: 0.90 * alpha).cgColor,
                NSColor(calibratedRed: 1.00, green: 0.78, blue: 0.10, alpha: 0.84 * alpha).cgColor,
                NSColor(calibratedRed: 0.92, green: 0.60, blue: 0.05, alpha: 0.76 * alpha).cgColor
            ]
        drawVerticalGradient(ctx: ctx, colors: frontColors, locations: [0.0, 0.48, 1.0])

        // Bright creamy lemon-gold upper gloss sheen ribbon
        let glossRibbon = makeGlossBandPath(heights: frontHeights, thickness: frostBoost ? 12.0 : 10.0)
        ctx.addPath(glossRibbon)
        ctx.setFillColor(NSColor(calibratedRed: 1.00, green: 0.98, blue: 0.72, alpha: (frostBoost ? 0.72 : 0.54) * alpha).cgColor)
        ctx.fillPath()

        // Refracted honey bubbles living inside the liquid (caramel amber rim + warm cream core, legible through Liquid Glass)
        let bubbleCore = CGMutablePath()
        let bubbleRim = CGMutablePath()
        let bubbleGlint = CGMutablePath()
        for p in particles where p.isBubble {
            let lifeRatio = CGFloat(max(0, min(1, p.life / max(0.01, p.maxLife))))
            let fade = min(1.0, lifeRatio * 3.0)
            guard fade > 0.05 else { continue }
            let cx = CGFloat(p.x) * bounds.width
            let cy = min(bounds.height - CGFloat(p.radius) - 1.0, CGFloat(p.y) * bounds.height)
            let r = CGFloat(p.radius) * (0.78 + 0.22 * fade)
            let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
            bubbleCore.addEllipse(in: rect)
            bubbleRim.addEllipse(in: rect)
            let hr = max(0.6, r * 0.42)
            bubbleGlint.addEllipse(in: CGRect(x: cx - r * 0.34 - hr * 0.5, y: cy + r * 0.28 - hr * 0.5, width: hr, height: hr))
        }
        if !bubbleCore.isEmpty {
            ctx.addPath(bubbleCore)
            ctx.setFillColor(NSColor(calibratedRed: 1.00, green: 0.96, blue: 0.68, alpha: 0.56 * alpha).cgColor)
            ctx.fillPath()
        }
        if !bubbleRim.isEmpty {
            ctx.addPath(bubbleRim)
            ctx.setStrokeColor(NSColor(calibratedRed: 0.68, green: 0.38, blue: 0.02, alpha: (frostBoost ? 0.78 : 0.58) * alpha).cgColor)
            ctx.setLineWidth(frostBoost ? 1.38 : 1.05)
            ctx.strokePath()
        }
        if !bubbleGlint.isEmpty {
            ctx.addPath(bubbleGlint)
            ctx.setFillColor(NSColor(calibratedRed: 1.00, green: 0.99, blue: 0.86, alpha: 0.88 * alpha).cgColor)
            ctx.fillPath()
        }

        ctx.restoreGState()

        // Luminous golden-yellow top surface tension meniscus line
        let meniscusW: CGFloat = frostBoost ? 3.4 : 2.6
        let crestPath = makeCrestPath(heights: frontHeights, halfStroke: meniscusW * 0.5)
        ctx.addPath(crestPath)
        ctx.setStrokeColor(NSColor(calibratedRed: 1.00, green: 0.98, blue: 0.70, alpha: min(1.0, (frostBoost ? 1.08 : 0.96) * alpha)).cgColor)
        ctx.setLineWidth(meniscusW)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()
    }

    private func sandTexture(isDark: Bool) -> CGImage? {
        if let tex = cachedSandTexture, cachedSandIsDark == isDark {
            return tex
        }
        let texW = 2048
        let texH = 160
        guard let ctx = CGContext(
            data: nil,
            width: texW,
            height: texH,
            bitsPerComponent: 8,
            bytesPerRow: texW * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Matte opaque desert-sand base so grains blend seamlessly with zero gaps.
        let baseColor: NSColor = isDark
            ? NSColor(calibratedRed: 0.72, green: 0.59, blue: 0.41, alpha: 1.0)
            : NSColor(calibratedRed: 0.68, green: 0.55, blue: 0.37, alpha: 1.0)
        ctx.setFillColor(baseColor.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: texW, height: texH))

        // Deterministic PRNG scatter of ~11,000 crisp Retina mineral grains (zero diagonal order).
        var seed: UInt64 = 0xD1B54A32D192ED03
        func rand() -> CGFloat {
            seed ^= seed >> 12
            seed ^= seed << 25
            seed ^= seed >> 27
            let v = seed &* 0x2545F4914F6CDD1D
            return CGFloat((v >> 40) & 0xFFFFFF) / CGFloat(0x1000000)
        }

        let shades: [NSColor] = isDark
            ? [
                NSColor(calibratedRed: 0.95, green: 0.88, blue: 0.72, alpha: 0.56), // quartz oat
                NSColor(calibratedRed: 0.84, green: 0.72, blue: 0.52, alpha: 0.58), // sunlit sand
                NSColor(calibratedRed: 0.61, green: 0.47, blue: 0.30, alpha: 0.56), // ochre grain
                NSColor(calibratedRed: 0.44, green: 0.32, blue: 0.19, alpha: 0.48)  // dark mineral speck
            ]
            : [
                NSColor(calibratedRed: 0.92, green: 0.83, blue: 0.66, alpha: 0.56),
                NSColor(calibratedRed: 0.79, green: 0.66, blue: 0.46, alpha: 0.56),
                NSColor(calibratedRed: 0.55, green: 0.42, blue: 0.26, alpha: 0.56),
                NSColor(calibratedRed: 0.39, green: 0.29, blue: 0.17, alpha: 0.48)
            ]

        let paths = [CGMutablePath(), CGMutablePath(), CGMutablePath(), CGMutablePath()]
        for _ in 0..<11000 {
            let x = rand() * CGFloat(texW)
            let y = rand() * CGFloat(texH)
            let r = 0.75 + rand() * 1.45
            let pick = Int(rand() * 4.0) % 4
            paths[pick].addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        }
        for i in 0..<4 {
            ctx.addPath(paths[i])
            ctx.setFillColor(shades[i].cgColor)
            ctx.fillPath()
        }

        let img = ctx.makeImage()
        cachedSandTexture = img
        cachedSandIsDark = isDark
        return img
    }

    private func drawDune(ctx: CGContext, alpha: CGFloat, isDark: Bool, frostBoost: Bool) {
        // Solid, bottom-anchored dry granular sand pile (zero air gap, zero stripes, matte finish).
        let w = bounds.width
        let h = bounds.height
        let pilePath = makeWaterPath(heights: frontHeights)

        ctx.saveGState()
        ctx.addPath(pilePath)
        ctx.clip()

        // 1. Cached crisp Retina matte mineral sand texture clipped strictly inside the solid pile.
        if let tex = sandTexture(isDark: isDark) {
            ctx.setAlpha(min(1.0, alpha * 1.15))
            ctx.draw(tex, in: bounds)
            ctx.setAlpha(1.0)
        } else {
            ctx.setFillColor(NSColor(calibratedRed: 0.72, green: 0.59, blue: 0.41, alpha: alpha).cgColor)
            ctx.fill(bounds)
        }

        // 2. Feathered multi-step dusty sunlit ridge (no hard seam line, matte dry sand top).
        let ridgeBoost: CGFloat = frostBoost ? 1.38 : 1.0
        let ridgeSteps: [(CGFloat, CGFloat)] = [(11.0, 0.11 * ridgeBoost), (6.0, 0.16 * ridgeBoost), (2.5, 0.22 * ridgeBoost)]
        let ridgeTint = isDark
            ? (0.95, 0.88, 0.72)
            : (0.92, 0.83, 0.65)
        for (thick, strength) in ridgeSteps {
            let band = makeGlossBandPath(heights: frontHeights, thickness: thick)
            ctx.addPath(band)
            ctx.setFillColor(NSColor(calibratedRed: ridgeTint.0, green: ridgeTint.1, blue: ridgeTint.2, alpha: strength * alpha).cgColor)
            ctx.fillPath()
        }

        // 3. Subtle darker shaded sand pressed firmly against the bottom glass floor.
        let floorShade = [
            NSColor(calibratedRed: 0.34, green: 0.24, blue: 0.14, alpha: 0.38 * alpha).cgColor,
            NSColor(calibratedRed: 0.34, green: 0.24, blue: 0.14, alpha: 0.0).cgColor
        ]
        if let grad = CGGradient(colorsSpace: colorSpace, colors: floorShade as CFArray, locations: [0.0, 1.0]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: bounds.midX, y: 0),
                end: CGPoint(x: bounds.midX, y: min(h * 0.34, 24.0)),
                options: []
            )
        }
        ctx.restoreGState()

        // 4. Powdery granular crest grains along the dune contour so the edge reads as dry sand.
        let rim0 = CGMutablePath()
        let rim1 = CGMutablePath()
        let rim2 = CGMutablePath()
        let count = frontHeights.count
        for i in 0..<count {
            let u = CGFloat(i) / CGFloat(count - 1)
            let baseY = min(h - 1.0, max(1.0, CGFloat(frontHeights[i]) * h))
            // Deterministic per-column hash (no scrolling shimmer).
            var h1 = UInt32(truncatingIfNeeded: i &* 2654435761)
            for k in 0..<2 {
                h1 ^= h1 >> 13
                h1 &*= 0x5BD1E995
                h1 ^= h1 >> 15
                let jx = (CGFloat(h1 & 0xFF) / 255.0 - 0.5) * 4.4
                let jy = (CGFloat((h1 >> 8) & 0xFF) / 255.0 - 0.45) * 2.2
                let r = 0.68 + CGFloat((h1 >> 16) & 0xFF) / 255.0 * 0.72
                let cx = u * w + jx
                let cy = min(h - r, max(r, baseY + jy - CGFloat(k) * 0.85))
                let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
                switch Int((h1 >> 24) & 0xFF) % 3 {
                case 0: rim0.addEllipse(in: rect)
                case 1: rim1.addEllipse(in: rect)
                default: rim2.addEllipse(in: rect)
                }
            }
        }

        // 5. Dynamic airborne dry-sand spray & saltating trickle grains tossed straight off the pile.
        let air0 = CGMutablePath()
        let air1 = CGMutablePath()
        let air2 = CGMutablePath()
        for g in sandGrains {
            let cx = CGFloat(g.x) * w
            let cy = min(h - CGFloat(g.radius), max(CGFloat(g.radius), CGFloat(g.y) * h))
            let r = CGFloat(g.radius)
            let rect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
            switch g.tone {
            case 0: air0.addEllipse(in: rect)
            case 1: air1.addEllipse(in: rect)
            default: air2.addEllipse(in: rect)
            }
        }

        let c0: NSColor = isDark
            ? NSColor(calibratedRed: 0.95, green: 0.88, blue: 0.71, alpha: 0.92 * alpha)
            : NSColor(calibratedRed: 0.90, green: 0.80, blue: 0.61, alpha: 0.90 * alpha)
        let c1: NSColor = isDark
            ? NSColor(calibratedRed: 0.82, green: 0.68, blue: 0.48, alpha: 0.92 * alpha)
            : NSColor(calibratedRed: 0.76, green: 0.62, blue: 0.42, alpha: 0.90 * alpha)
        let c2: NSColor = isDark
            ? NSColor(calibratedRed: 0.56, green: 0.43, blue: 0.28, alpha: 0.90 * alpha)
            : NSColor(calibratedRed: 0.49, green: 0.37, blue: 0.23, alpha: 0.88 * alpha)

        for (p, col) in [(rim2, c2), (rim1, c1), (rim0, c0), (air2, c2), (air1, c1), (air0, c0)] where !p.isEmpty {
            ctx.addPath(p)
            ctx.setFillColor(col.cgColor)
            ctx.fillPath()
        }
    }

    // MARK: - 88-Key Minimalist Piano (A0..C8, 52 white + 36 black, warm non-neon glow)

    private static let blackKeyPitchClasses: Set<Int> = [1, 3, 6, 8, 10]

    private func drawPiano(ctx: CGContext, alpha: CGFloat, isDark: Bool) {
        let radius = min(cornerRadius, min(bounds.width, bounds.height) * 0.5)
        // Trim only the top AXList overhang vs visibleFrame.minY (e.g. 4pt on macOS 27) so the keyboard
        // top sits flush inside the visible Dock glass capsule.
        let screenOverhang: CGFloat
        if trimTopOverhang {
            if let win = window, let vis = win.screen?.visibleFrame {
                screenOverhang = min(12.0, max(4.0, win.frame.maxY - vis.minY))
            } else {
                screenOverhang = 4.0
            }
        } else {
            screenOverhang = 0.0
        }
        let bodyRect = CGRect(x: 0, y: 0, width: bounds.width, height: max(24, bounds.height - screenOverhang))
        let bodyRadius = min(radius, bodyRect.height * 0.5)
        let bodyPath = CGPath(roundedRect: bodyRect, cornerWidth: bodyRadius, cornerHeight: bodyRadius, transform: nil)

        // Resting alabaster / ivory gradient (used seamlessly across full capsule including rounded left/right ends).
        let topWhite: CGFloat = isDark ? 0.72 : 0.88
        let botWhite: CGFloat = isDark ? 0.84 : 0.96
        let restAlphaTop: CGFloat = (isDark ? 0.34 : 0.56) * alpha
        let restAlphaBot: CGFloat = (isDark ? 0.48 : 0.74) * alpha

        ctx.saveGState()
        ctx.addPath(bodyPath)
        ctx.clip()

        // Fill entire rounded capsule end-to-end with the same resting ivory white so zero bubbles appear on sides.
        if let baseGrad = CGGradient(
            colorsSpace: colorSpace,
            colors: [
                NSColor(displayP3Red: topWhite, green: topWhite, blue: min(1, topWhite + 0.02), alpha: restAlphaTop).cgColor,
                NSColor(displayP3Red: botWhite, green: botWhite, blue: min(1, botWhite + 0.01), alpha: restAlphaBot).cgColor
            ] as CFArray,
            locations: [0.0, 1.0]
        ) {
            ctx.drawLinearGradient(
                baseGrad,
                start: CGPoint(x: bodyRect.midX, y: bodyRect.maxY),
                end: CGPoint(x: bodyRect.midX, y: bodyRect.minY),
                options: []
            )
        }

        // Keep all 88 active keys intact inside the rounded caps; the outermost white keys (A0 and C8)
        // seamlessly extend all the way into the left/right rounded ends with no outer divider lines.
        let sidePad: CGFloat = max(14.0, bodyRadius * 0.72)
        let w = max(120, bodyRect.width - sidePad * 2.0)
        let h = bodyRect.height
        let ox = sidePad
        let oy = bodyRect.minY
        let whiteCount = 52
        let whiteW = w / CGFloat(whiteCount)
        let keyGap: CGFloat = 0.85
        let blackW = whiteW * 0.62
        let blackH = h * 0.58

        var whiteIndex = 0
        var blackSpecs: [(keyIdx: Int, x: CGFloat)] = []
        blackSpecs.reserveCapacity(36)

        // Subtle inner key divider lines separating the 52 white keys (no outer edge lines at 0 / whiteCount).
        ctx.setFillColor(NSColor(calibratedWhite: isDark ? 0.08 : 0.25, alpha: (isDark ? 0.34 : 0.20) * alpha).cgColor)
        for i in 1..<whiteCount {
            let lineX = ox + CGFloat(i) * whiteW - keyGap * 0.5
            ctx.fill(CGRect(x: lineX, y: oy, width: keyGap, height: h))
        }

        // 1. Draw pressed glows & depression shadows on active white keys (resting keys already seamless ivory).
        for k in 0..<88 {
            let midi = 21 + k
            let pc = midi % 12
            if Self.blackKeyPitchClasses.contains(pc) {
                blackSpecs.append((keyIdx: k, x: ox + CGFloat(whiteIndex) * whiteW - blackW * 0.5))
                continue
            }

            let level = k < pianoKeys.count ? CGFloat(max(0, min(1, pianoKeys[k]))) : 0
            if level > 0.04 {
                let minX = whiteIndex == 0 ? 0.0 : (ox + CGFloat(whiteIndex) * whiteW + keyGap * 0.5)
                let maxX = whiteIndex == whiteCount - 1 ? bodyRect.width : (ox + CGFloat(whiteIndex + 1) * whiteW - keyGap * 0.5)
                let pressInset: CGFloat = level * 0.9
                let leftInset: CGFloat = whiteIndex == 0 ? 0.0 : pressInset
                let rightInset: CGFloat = whiteIndex == whiteCount - 1 ? 0.0 : pressInset
                let activeRect = CGRect(x: minX + leftInset, y: oy, width: max(1, (maxX - minX) - leftInset - rightInset), height: h)

                ctx.saveGState()
                ctx.clip(to: activeRect)
                let glowAlpha = min(1.0, pow(level, 0.82) * alpha)
                let glowColors: [CGColor] = [
                    NSColor(displayP3Red: 1.00, green: 0.56, blue: 0.04, alpha: glowAlpha).cgColor,
                    NSColor(displayP3Red: 1.00, green: 0.80, blue: 0.24, alpha: glowAlpha).cgColor
                ]
                if let g = CGGradient(colorsSpace: colorSpace, colors: glowColors as CFArray, locations: [0.0, 1.0]) {
                    ctx.drawLinearGradient(
                        g,
                        start: CGPoint(x: activeRect.midX, y: activeRect.maxY),
                        end: CGPoint(x: activeRect.midX, y: activeRect.minY),
                        options: []
                    )
                }
                let shadowH = min(20.0, h * 0.30)
                if let sg = CGGradient(
                    colorsSpace: colorSpace,
                    colors: [
                        NSColor(calibratedWhite: 0.0, alpha: 0.52 * level * alpha).cgColor,
                        NSColor(calibratedWhite: 0.0, alpha: 0.0).cgColor
                    ] as CFArray,
                    locations: [0.0, 1.0]
                ) {
                    ctx.drawLinearGradient(
                        sg,
                        start: CGPoint(x: activeRect.midX, y: activeRect.maxY),
                        end: CGPoint(x: activeRect.midX, y: activeRect.maxY - shadowH),
                        options: []
                    )
                }
                ctx.setFillColor(NSColor(displayP3Red: 1.00, green: 0.94, blue: 0.68, alpha: min(1.0, 0.96 * level * alpha)).cgColor)
                ctx.fill(CGRect(x: activeRect.minX, y: oy, width: activeRect.width, height: 3.2 + level * 4.0))
                ctx.restoreGState()
            }

            whiteIndex += 1
        }

        // 2. Draw all 36 matte ebony black keys hanging cleanly from the top edge
        let bRadius: CGFloat = min(3.0, blackW * 0.28)
        let innerTop = oy + h
        for spec in blackSpecs {
            let level = spec.keyIdx < pianoKeys.count ? CGFloat(max(0, min(1, pianoKeys[spec.keyIdx]))) : 0
            let bRect = CGRect(x: spec.x, y: innerTop - blackH, width: blackW, height: blackH + bRadius)
            let bPath = CGPath(roundedRect: bRect, cornerWidth: bRadius, cornerHeight: bRadius, transform: nil)

            ctx.saveGState()
            ctx.addPath(bPath)
            ctx.clip()

            if let eg = CGGradient(
                colorsSpace: colorSpace,
                colors: [
                    NSColor(displayP3Red: 0.14, green: 0.14, blue: 0.16, alpha: 0.95 * alpha).cgColor,
                    NSColor(displayP3Red: 0.05, green: 0.05, blue: 0.07, alpha: 0.97 * alpha).cgColor
                ] as CFArray,
                locations: [0.0, 1.0]
            ) {
                ctx.drawLinearGradient(
                    eg,
                    start: CGPoint(x: bRect.midX, y: innerTop),
                    end: CGPoint(x: bRect.midX, y: innerTop - blackH),
                    options: []
                )
            }

            if level > 0.04 {
                let topGlow = min(1.0, level * 0.78 * alpha)
                let botGlow = min(1.0, pow(level, 0.82) * alpha)
                if let bg = CGGradient(
                    colorsSpace: colorSpace,
                    colors: [
                        NSColor(displayP3Red: 0.98, green: 0.54, blue: 0.04, alpha: topGlow).cgColor,
                        NSColor(displayP3Red: 1.00, green: 0.82, blue: 0.26, alpha: botGlow).cgColor
                    ] as CFArray,
                    locations: [0.0, 1.0]
                ) {
                    ctx.drawLinearGradient(
                        bg,
                        start: CGPoint(x: bRect.midX, y: innerTop),
                        end: CGPoint(x: bRect.midX, y: innerTop - blackH),
                        options: []
                    )
                }
                ctx.setFillColor(NSColor(displayP3Red: 1.00, green: 0.94, blue: 0.68, alpha: min(1.0, 0.98 * level * alpha)).cgColor)
                ctx.fill(CGRect(x: bRect.minX + 0.8, y: innerTop - blackH, width: max(1, bRect.width - 1.6), height: 2.8 + level * 2.4))
            } else {
                ctx.setFillColor(NSColor(calibratedWhite: 1.0, alpha: 0.14 * alpha).cgColor)
                ctx.fill(CGRect(x: bRect.minX + 1.2, y: innerTop - blackH + 1.5, width: max(1, bRect.width - 2.4), height: 1.2))
            }
            ctx.restoreGState()
        }

        ctx.restoreGState()
    }

    private func drawVerticalGradient(ctx: CGContext, colors: [CGColor], locations: [CGFloat]? = nil) {
        guard let gradient = CGGradient(
            colorsSpace: colorSpace,
            colors: colors as CFArray,
            locations: locations
        ) else { return }
        ctx.drawLinearGradient(
            gradient,
            start: CGPoint(x: bounds.midX, y: bounds.maxY),
            end: CGPoint(x: bounds.midX, y: bounds.minY),
            options: []
        )
    }

    private func makeWaterPath(heights: [Float]) -> CGMutablePath {
        let path = CGMutablePath()
        let count = heights.count
        let w = bounds.width
        let h = bounds.height

        path.move(to: CGPoint(x: 0, y: 0))
        for i in 0..<count {
            let u = CGFloat(i) / CGFloat(count - 1)
            let py = min(h, max(0, CGFloat(heights[i]) * h))
            path.addLine(to: CGPoint(x: u * w, y: py))
        }
        path.addLine(to: CGPoint(x: w, y: 0))
        path.closeSubpath()
        return path
    }

    private func makeGlossBandPath(heights: [Float], thickness: CGFloat) -> CGMutablePath {
        let path = CGMutablePath()
        let count = heights.count
        let w = bounds.width
        let h = bounds.height

        for i in 0..<count {
            let u = CGFloat(i) / CGFloat(count - 1)
            let py = min(h, max(0, CGFloat(heights[i]) * h))
            if i == 0 {
                path.move(to: CGPoint(x: u * w, y: py))
            } else {
                path.addLine(to: CGPoint(x: u * w, y: py))
            }
        }
        for i in stride(from: count - 1, through: 0, by: -1) {
            let u = CGFloat(i) / CGFloat(count - 1)
            let py = min(h, max(0, CGFloat(heights[i]) * h))
            let t = thickness * CGFloat(0.45 + 0.55 * min(1.0, heights[i] * 1.6))
            path.addLine(to: CGPoint(x: u * w, y: max(0, py - t)))
        }
        path.closeSubpath()
        return path
    }

    private func makeFoamBandPath(heights: [Float], foam: [Float], maxThickness: CGFloat) -> CGMutablePath {
        let path = CGMutablePath()
        let count = heights.count
        let w = bounds.width
        let h = bounds.height

        for i in 0..<count {
            let u = CGFloat(i) / CGFloat(count - 1)
            let py = min(h, max(0, CGFloat(heights[i]) * h))
            if i == 0 {
                path.move(to: CGPoint(x: u * w, y: py))
            } else {
                path.addLine(to: CGPoint(x: u * w, y: py))
            }
        }
        for i in stride(from: count - 1, through: 0, by: -1) {
            let u = CGFloat(i) / CGFloat(count - 1)
            let py = min(h, max(0, CGFloat(heights[i]) * h))
            let thickness = CGFloat(foam[i]) * maxThickness
            path.addLine(to: CGPoint(x: u * w, y: max(0, py - thickness)))
        }
        path.closeSubpath()
        return path
    }

    private func makeCrestPath(heights: [Float], halfStroke: CGFloat) -> CGMutablePath {
        let path = CGMutablePath()
        let count = heights.count
        let w = bounds.width
        let h = bounds.height
        let maxCrestY = max(0, h - halfStroke)

        for i in 0..<count {
            let u = CGFloat(i) / CGFloat(count - 1)
            let py = min(maxCrestY, max(0, CGFloat(heights[i]) * h))
            if i == 0 {
                path.move(to: CGPoint(x: u * w, y: py))
            } else {
                path.addLine(to: CGPoint(x: u * w, y: py))
            }
        }
        return path
    }
}
