import AppKit

final class DockWaterView: NSView {
    private let colorSpace = CGColorSpaceCreateDeviceRGB()

    var cornerRadius: CGFloat = 22.0
    var opacityScale: CGFloat = 0.72
    var visibility: CGFloat = 0.0
    var frontHeights: [Float] = []
    var backHeights: [Float] = []
    var foam: [Float] = []
    var particles: [WaterParticle] = []
    var visualConfig: VisualConfig = .default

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
