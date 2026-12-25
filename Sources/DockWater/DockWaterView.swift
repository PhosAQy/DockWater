import AppKit

final class DockWaterView: NSView {
    private let colorSpace = CGColorSpaceCreateDeviceRGB()
    private var cachedSandTexture: CGImage?
    private var cachedSandIsDark: Bool?

    var cornerRadius: CGFloat = 22.0
    var opacityScale: CGFloat = 0.72
    var visibility: CGFloat = 0.0
    var frontHeights: [Float] = []
    var backHeights: [Float] = []
    var foam: [Float] = []
    var particles: [WaterParticle] = []
    var sandGrains: [SandGrain] = []
    var visualConfig: VisualConfig = .default
    var style: VisualStyle = .ocean

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)

        let alpha = max(0, min(1, opacityScale * visibility))
        guard alpha > 0.005, frontHeights.count >= 2, backHeights.count >= 2 else { return }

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
        switch style {
        case .ocean:
            drawOcean(ctx: ctx, alpha: alpha, isDark: isDark)
        case .honey:
            drawHoney(ctx: ctx, alpha: alpha, isDark: isDark)
        case .dune:
            drawDune(ctx: ctx, alpha: alpha, isDark: isDark)
        }

        ctx.restoreGState()
    }

    private func drawOcean(ctx: CGContext, alpha: CGFloat, isDark: Bool) {
        let pal = isDark ? visualConfig.dark : visualConfig.light
        let foamCfg = visualConfig.foam

        // 1. Deep background coastal swell
        let backPath = makeWaterPath(heights: backHeights)
        ctx.saveGState()
        ctx.addPath(backPath)
        ctx.clip()
        drawVerticalGradient(ctx: ctx, colors: [
            pal.color(pal.backTop, alphaScale: alpha),
            pal.color(pal.backBottom, alphaScale: alpha)
        ])
        ctx.restoreGState()

        // 2. Steeper foreground sea body
        let frontPath = makeWaterPath(heights: frontHeights)
        ctx.saveGState()
        ctx.addPath(frontPath)
        ctx.clip()
        drawVerticalGradient(ctx: ctx, colors: [
            pal.color(pal.frontTop, alphaScale: alpha),
            pal.color(pal.frontMid, alphaScale: alpha),
            pal.color(pal.frontBottom, alphaScale: alpha)
        ], locations: [0.0, 0.42, 1.0])

        // 3. Textured crest foam ribbon hugging breaking waves
        if foam.count == frontHeights.count {
            let foamPath = makeFoamBandPath(heights: frontHeights, foam: foam, maxThickness: CGFloat(foamCfg.bandThickness))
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

        // 5. Crisp translucent sea-mist crest highlight along the wave profile
        let lineW = max(0.5, CGFloat(foamCfg.crestLineWidth))
        let crestPath = makeCrestPath(heights: frontHeights, halfStroke: lineW * 0.5)
        ctx.addPath(crestPath)
        ctx.setStrokeColor(pal.color(pal.crestStroke, alphaScale: alpha))
        ctx.setLineWidth(lineW)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.strokePath()

        // 6. Bright foam tufts clinging to the sharpest crests (batched into 2 paths)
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
                ctx.setFillColor(pal.color(pal.foamTuft, alphaScale: alpha * 0.92))
                ctx.fillPath()
            }
        }

        // 7. Arcing sea-spray droplets thrown off steep crests (batched by alpha bucket)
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

    private func drawHoney(ctx: CGContext, alpha: CGFloat, isDark: Bool) {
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
        let glossRibbon = makeGlossBandPath(heights: frontHeights, thickness: 10.0)
        ctx.addPath(glossRibbon)
        ctx.setFillColor(NSColor(calibratedRed: 1.00, green: 0.98, blue: 0.72, alpha: 0.54 * alpha).cgColor)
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
            ctx.setStrokeColor(NSColor(calibratedRed: 0.68, green: 0.38, blue: 0.02, alpha: 0.58 * alpha).cgColor)
            ctx.setLineWidth(1.05)
            ctx.strokePath()
        }
        if !bubbleGlint.isEmpty {
            ctx.addPath(bubbleGlint)
            ctx.setFillColor(NSColor(calibratedRed: 1.00, green: 0.99, blue: 0.86, alpha: 0.88 * alpha).cgColor)
            ctx.fillPath()
        }

        ctx.restoreGState()

        // Luminous golden-yellow top surface tension meniscus line
        let crestPath = makeCrestPath(heights: frontHeights, halfStroke: 1.3)
        ctx.addPath(crestPath)
        ctx.setStrokeColor(NSColor(calibratedRed: 1.00, green: 0.98, blue: 0.70, alpha: 0.96 * alpha).cgColor)
        ctx.setLineWidth(2.6)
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

    private func drawDune(ctx: CGContext, alpha: CGFloat, isDark: Bool) {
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
        let ridgeSteps: [(CGFloat, CGFloat)] = [(11.0, 0.11), (6.0, 0.16), (2.5, 0.22)]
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
            let thickness = max(0.35, CGFloat(foam[i]) * maxThickness + (heights[i] > 0.45 ? 1.2 : 0.0))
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
