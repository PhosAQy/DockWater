import AppKit
import Foundation

// Generates a crisp 1x (620x508) + 2x (1240x1016) HiDPI TIFF background for the DockWater DMG installer.
// Top half: deep understated coastal ocean waves & foam shoreline (DockWater.app icon sits at 310, 116).
// Middle: warm matte sandy beach with a stylized Dock bar row (Applications sits dead-center at 310, 312).
// Footer: concise first-launch Gatekeeper guide card (Privacy & Security / xattr).

let outPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/dmg-background.tiff"
let logicalW: CGFloat = 620
let logicalH: CGFloat = 514

func renderPNG(scale: CGFloat) -> Data? {
    let pw = Int(logicalW * scale)
    let ph = Int(logicalH * scale)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: pw,
        pixelsHigh: ph,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    ) else { return nil }

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    guard let ctx = NSGraphicsContext.current?.cgContext else {
        NSGraphicsContext.restoreGraphicsState()
        return nil
    }

    // Use top-left coordinate space matching Finder icon coordinates (620 x 440).
    ctx.translateBy(x: 0, y: CGFloat(ph))
    ctx.scaleBy(x: scale, y: -scale)

    let cs = CGColorSpaceCreateDeviceRGB()

    // Deterministic RNG for organic sand grain & sea spray
    var rng: UInt64 = 0x5A17_D0C4_2026_1225
    func rand() -> CGFloat {
        rng ^= rng >> 12
        rng ^= rng << 25
        rng ^= rng >> 27
        let v = rng &* 0x2545_F491_4F6C_DD1D
        return CGFloat((v >> 40) & 0xFFFFFF) / CGFloat(0x100_0000)
    }

    // Helper: shoreline y(x) in top-down coords (waves end around y = 212..226)
    func shoreY(_ x: CGFloat, offset: CGFloat = 0) -> CGFloat {
        let u = x / logicalW
        return 216 + offset
            + sin(u * .pi * 2.0 + 0.3) * 8.5
            + sin(u * .pi * 5.2 - 0.8) * 3.8
            + cos(u * .pi * 9.0 + 1.1) * 1.4
    }

    // 1. Warm matte sandy beach base (fills entire canvas, ocean covers top half)
    let sandColors = [
        NSColor(calibratedRed: 0.78, green: 0.73, blue: 0.65, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.86, green: 0.82, blue: 0.75, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.90, green: 0.86, blue: 0.80, alpha: 1.0).cgColor
    ] as CFArray
    if let sandGrad = CGGradient(colorsSpace: cs, colors: sandColors, locations: [0.0, 0.55, 1.0]) {
        ctx.drawLinearGradient(sandGrad, start: CGPoint(x: 0, y: 205), end: CGPoint(x: 0, y: logicalH), options: [])
    }

    // Subtle wet sand shadow band right under shoreline
    let wetPath = CGMutablePath()
    wetPath.move(to: CGPoint(x: 0, y: 0))
    wetPath.addLine(to: CGPoint(x: logicalW, y: 0))
    for i in stride(from: 120, through: 0, by: -1) {
        let x = CGFloat(i) / 120.0 * logicalW
        wetPath.addLine(to: CGPoint(x: x, y: shoreY(x, offset: 22) + sin(x * 0.03) * 2.5))
    }
    wetPath.closeSubpath()
    ctx.addPath(wetPath)
    ctx.setFillColor(NSColor(calibratedRed: 0.62, green: 0.56, blue: 0.48, alpha: 0.28).cgColor)
    ctx.fillPath()

    // Fine organic sand grain dots
    let lightGrain = CGMutablePath()
    let darkGrain = CGMutablePath()
    for _ in 0..<2200 {
        let gx = rand() * logicalW
        let gy = 205 + rand() * (logicalH - 205)
        let r = 0.45 + rand() * 0.95
        let rect = CGRect(x: gx, y: gy, width: r, height: r)
        if rand() > 0.48 {
            darkGrain.addEllipse(in: rect)
        } else {
            lightGrain.addEllipse(in: rect)
        }
    }
    ctx.addPath(darkGrain)
    ctx.setFillColor(NSColor(calibratedRed: 0.48, green: 0.42, blue: 0.34, alpha: 0.11).cgColor)
    ctx.fillPath()
    ctx.addPath(lightGrain)
    ctx.setFillColor(NSColor(calibratedWhite: 1.0, alpha: 0.22).cgColor)
    ctx.fillPath()

    // 2. Receding shallow water wash just ahead of main wave
    let shallowPath = CGMutablePath()
    shallowPath.move(to: CGPoint(x: 0, y: 0))
    shallowPath.addLine(to: CGPoint(x: logicalW, y: 0))
    for i in stride(from: 160, through: 0, by: -1) {
        let x = CGFloat(i) / 160.0 * logicalW
        shallowPath.addLine(to: CGPoint(x: x, y: shoreY(x, offset: 11) + sin(x * 0.042 + 1.2) * 2.2))
    }
    shallowPath.closeSubpath()
    ctx.addPath(shallowPath)
    ctx.setFillColor(NSColor(calibratedRed: 0.36, green: 0.56, blue: 0.64, alpha: 0.40).cgColor)
    ctx.fillPath()

    // Thin outer lacy foam line on wet sand
    let outerFoam = CGMutablePath()
    for i in 0...160 {
        let x = CGFloat(i) / 160.0 * logicalW
        let y = shoreY(x, offset: 11) + sin(x * 0.042 + 1.2) * 2.2
        if i == 0 { outerFoam.move(to: CGPoint(x: x, y: y)) }
        else { outerFoam.addLine(to: CGPoint(x: x, y: y)) }
    }
    ctx.addPath(outerFoam)
    ctx.setStrokeColor(NSColor(calibratedRed: 0.96, green: 0.98, blue: 0.99, alpha: 0.58).cgColor)
    ctx.setLineWidth(2.4)
    ctx.setLineCap(.round)
    ctx.strokePath()

    // 3. Main deep mineral-blue ocean body (matching DockWater's understated non-neon palette)
    let oceanPath = CGMutablePath()
    oceanPath.move(to: CGPoint(x: 0, y: 0))
    oceanPath.addLine(to: CGPoint(x: logicalW, y: 0))
    for i in stride(from: 180, through: 0, by: -1) {
        let x = CGFloat(i) / 180.0 * logicalW
        oceanPath.addLine(to: CGPoint(x: x, y: shoreY(x)))
    }
    oceanPath.closeSubpath()

    ctx.saveGState()
    ctx.addPath(oceanPath)
    ctx.clip()

    let oceanColors = [
        NSColor(calibratedRed: 0.08, green: 0.17, blue: 0.24, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.15, green: 0.30, blue: 0.39, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.27, green: 0.47, blue: 0.56, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.48, green: 0.67, blue: 0.74, alpha: 1.0).cgColor
    ] as CFArray
    if let oGrad = CGGradient(colorsSpace: cs, colors: oceanColors, locations: [0.0, 0.42, 0.78, 1.0]) {
        ctx.drawLinearGradient(oGrad, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: 230), options: [])
    }

    // Layered subtle internal wave swells for tactile ocean depth
    let swellSpecs: [(CGFloat, CGFloat, CGFloat, CGFloat, CGFloat)] = [
        (56, 5.5, 0.025, 0.2, 0.10),
        (106, 7.0, 0.020, 1.8, 0.12),
        (158, 6.5, 0.028, 3.1, 0.14),
        (192, 5.0, 0.032, 0.9, 0.18)
    ]
    for (baseY, amp, freq, phase, al) in swellSpecs {
        let sw = CGMutablePath()
        sw.move(to: CGPoint(x: 0, y: 0))
        sw.addLine(to: CGPoint(x: logicalW, y: 0))
        for i in stride(from: 120, through: 0, by: -1) {
            let x = CGFloat(i) / 120.0 * logicalW
            let y = baseY + sin(x * freq + phase) * amp + cos(x * freq * 1.9 - phase) * (amp * 0.35)
            sw.addLine(to: CGPoint(x: x, y: y))
        }
        sw.closeSubpath()
        ctx.addPath(sw)
        ctx.setFillColor(NSColor(calibratedRed: 0.06, green: 0.13, blue: 0.19, alpha: al * 0.65).cgColor)
        ctx.fillPath()

        // Soft crest gleam along each swell
        let crestLine = CGMutablePath()
        for i in 0...120 {
            let x = CGFloat(i) / 120.0 * logicalW
            let y = baseY + sin(x * freq + phase) * amp + cos(x * freq * 1.9 - phase) * (amp * 0.35)
            if i == 0 { crestLine.move(to: CGPoint(x: x, y: y)) }
            else { crestLine.addLine(to: CGPoint(x: x, y: y)) }
        }
        ctx.addPath(crestLine)
        ctx.setStrokeColor(NSColor(calibratedRed: 0.85, green: 0.93, blue: 0.96, alpha: al).cgColor)
        ctx.setLineWidth(1.2)
        ctx.strokePath()
    }

    // Thick organic shoreline foam ribbon inside ocean edge
    let foamBand = CGMutablePath()
    for i in 0...180 {
        let x = CGFloat(i) / 180.0 * logicalW
        let y = shoreY(x)
        if i == 0 { foamBand.move(to: CGPoint(x: x, y: y)) }
        else { foamBand.addLine(to: CGPoint(x: x, y: y)) }
    }
    for i in stride(from: 180, through: 0, by: -1) {
        let x = CGFloat(i) / 180.0 * logicalW
        let thick = 6.5 + abs(sin(x * 0.045 + 0.4)) * 6.5 + abs(cos(x * 0.09)) * 3.0
        foamBand.addLine(to: CGPoint(x: x, y: shoreY(x) - thick))
    }
    foamBand.closeSubpath()
    ctx.addPath(foamBand)
    ctx.setFillColor(NSColor(calibratedRed: 0.94, green: 0.98, blue: 0.99, alpha: 0.72).cgColor)
    ctx.fillPath()

    // Fine foam bubbles & sea spray droplets near the wave break
    let foamDots = CGMutablePath()
    for _ in 0..<180 {
        let x = rand() * logicalW
        let sy = shoreY(x)
        let y = sy - rand() * 24
        let r = 0.7 + rand() * 2.1
        foamDots.addEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
    }
    ctx.addPath(foamDots)
    ctx.setFillColor(NSColor(calibratedRed: 0.97, green: 0.99, blue: 1.0, alpha: 0.56).cgColor)
    ctx.fillPath()

    ctx.restoreGState()

    // Crisp leading white shoreline edge
    let shoreLine = CGMutablePath()
    for i in 0...180 {
        let x = CGFloat(i) / 180.0 * logicalW
        let y = shoreY(x)
        if i == 0 { shoreLine.move(to: CGPoint(x: x, y: y)) }
        else { shoreLine.addLine(to: CGPoint(x: x, y: y)) }
    }
    ctx.addPath(shoreLine)
    ctx.setStrokeColor(NSColor(calibratedRed: 0.98, green: 0.995, blue: 1.0, alpha: 0.92).cgColor)
    ctx.setLineWidth(3.0)
    ctx.setLineCap(.round)
    ctx.strokePath()

    // Helper to draw upright text inside our top-down flipped CGContext
    func drawText(_ text: String, font: NSFont, color: NSColor, centerX: CGFloat, topY: CGFloat) {
        let attr = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let sz = attr.size()
        ctx.saveGState()
        ctx.translateBy(x: centerX - sz.width * 0.5, y: topY + sz.height)
        ctx.scaleBy(x: 1, y: -1)
        attr.draw(at: .zero)
        ctx.restoreGState()
    }

    // Subtle app title at top-center (upright!)
    drawText(
        "DockWater",
        font: NSFont.systemFont(ofSize: 16, weight: .semibold),
        color: NSColor(calibratedRed: 0.93, green: 0.97, blue: 0.99, alpha: 0.90),
        centerX: logicalW * 0.5,
        topY: 18
    )

    // Subtle downward guide arrow from DockWater.app (y≈172) toward Applications inside Dock (y≈264)
    ctx.saveGState()
    let ax: CGFloat = logicalW * 0.5
    let arrowTop: CGFloat = 186
    let arrowBottom: CGFloat = 250
    ctx.setStrokeColor(NSColor(calibratedRed: 0.30, green: 0.27, blue: 0.23, alpha: 0.38).cgColor)
    ctx.setLineWidth(2.0)
    ctx.setLineDash(phase: 0, lengths: [4, 4])
    ctx.setLineCap(.round)
    ctx.move(to: CGPoint(x: ax, y: arrowTop))
    ctx.addLine(to: CGPoint(x: ax, y: arrowBottom))
    ctx.strokePath()

    // White glow on upper ocean segment of arrow for clean contrast
    ctx.setStrokeColor(NSColor(calibratedRed: 0.96, green: 0.98, blue: 0.99, alpha: 0.58).cgColor)
    ctx.move(to: CGPoint(x: ax, y: arrowTop))
    ctx.addLine(to: CGPoint(x: ax, y: min(arrowBottom, shoreY(ax))))
    ctx.strokePath()

    // Arrowhead
    ctx.setLineDash(phase: 0, lengths: [])
    ctx.setStrokeColor(NSColor(calibratedRed: 0.30, green: 0.27, blue: 0.23, alpha: 0.48).cgColor)
    ctx.setLineWidth(2.2)
    ctx.move(to: CGPoint(x: ax - 7, y: arrowBottom - 8))
    ctx.addLine(to: CGPoint(x: ax, y: arrowBottom))
    ctx.addLine(to: CGPoint(x: ax + 7, y: arrowBottom - 8))
    ctx.strokePath()
    ctx.restoreGState()

    // 4. Stylized frosted-glass Dock bar sitting along the sandy beach (Applications centered at 310, 322)
    let dockW: CGFloat = 564
    let dockH: CGFloat = 114
    let dockX: CGFloat = (logicalW - dockW) * 0.5
    let dockY: CGFloat = 266
    let dockRect = CGRect(x: dockX, y: dockY, width: dockW, height: dockH)
    let dockPath = CGPath(roundedRect: dockRect, cornerWidth: 28, cornerHeight: 28, transform: nil)

    // Soft beach drop shadow beneath Dock capsule
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -6), blur: 18, color: NSColor(calibratedRed: 0.28, green: 0.23, blue: 0.16, alpha: 0.22).cgColor)
    ctx.addPath(dockPath)
    ctx.setFillColor(NSColor(calibratedRed: 0.97, green: 0.96, blue: 0.94, alpha: 0.44).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Translucent glass fill inside Dock capsule
    ctx.saveGState()
    ctx.addPath(dockPath)
    ctx.clip()
    let glassColors = [
        NSColor(calibratedRed: 1.0, green: 0.99, blue: 0.97, alpha: 0.56).cgColor,
        NSColor(calibratedRed: 0.92, green: 0.89, blue: 0.84, alpha: 0.36).cgColor
    ] as CFArray
    if let gGrad = CGGradient(colorsSpace: cs, colors: glassColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(gGrad, start: CGPoint(x: dockRect.midX, y: dockRect.minY), end: CGPoint(x: dockRect.midX, y: dockRect.maxY), options: [])
    }
    ctx.restoreGState()

    // Subtle specular glass border around Dock capsule
    ctx.addPath(dockPath)
    ctx.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.78).cgColor)
    ctx.setLineWidth(1.3)
    ctx.strokePath()

    // Placeholder minimalist rounded app icons flanking Left & Right with clean gap around center slot
    let iconSize: CGFloat = 52
    let iconY: CGFloat = dockY + 26
    let slotGap: CGFloat = 14
    let sideMargin: CGFloat = 24
    let leftPositions: [CGFloat] = [
        dockX + sideMargin,
        dockX + sideMargin + iconSize + slotGap,
        dockX + sideMargin + (iconSize + slotGap) * 2
    ]
    let rightPositions: [CGFloat] = [
        dockRect.maxX - sideMargin - iconSize * 3 - slotGap * 2,
        dockRect.maxX - sideMargin - iconSize * 2 - slotGap,
        dockRect.maxX - sideMargin - iconSize
    ]

    let mutedTones: [NSColor] = [
        NSColor(calibratedRed: 0.55, green: 0.64, blue: 0.69, alpha: 0.34),
        NSColor(calibratedRed: 0.68, green: 0.65, blue: 0.59, alpha: 0.30),
        NSColor(calibratedRed: 0.52, green: 0.61, blue: 0.64, alpha: 0.32),
        NSColor(calibratedRed: 0.64, green: 0.63, blue: 0.61, alpha: 0.30),
        NSColor(calibratedRed: 0.56, green: 0.65, blue: 0.68, alpha: 0.32),
        NSColor(calibratedRed: 0.67, green: 0.62, blue: 0.57, alpha: 0.30)
    ]

    for (idx, px) in (leftPositions + rightPositions).enumerated() {
        let ir = CGRect(x: px, y: iconY, width: iconSize, height: iconSize)
        let ip = CGPath(roundedRect: ir, cornerWidth: 13, cornerHeight: 13, transform: nil)
        ctx.addPath(ip)
        ctx.setFillColor(mutedTones[idx].cgColor)
        ctx.fillPath()
        ctx.addPath(ip)
        ctx.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.48).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokePath()

        // Tiny subtle dot beneath icon mimicking active Dock indicators on outer placeholders
        if idx == 1 || idx == 4 {
            let dotR: CGFloat = 2.0
            ctx.setFillColor(NSColor(calibratedRed: 0.32, green: 0.35, blue: 0.38, alpha: 0.34).cgColor)
            ctx.fillEllipse(in: CGRect(x: ir.midX - dotR, y: ir.maxY + 8, width: dotR * 2, height: dotR * 2))
        }
    }

    // Center recessed drop slot around the real Applications icon (clean gap on both sides!)
    let centerSlot = CGRect(x: logicalW * 0.5 - 48, y: dockY + 8, width: 96, height: 98)
    let slotPath = CGPath(roundedRect: centerSlot, cornerWidth: 18, cornerHeight: 18, transform: nil)
    ctx.saveGState()
    ctx.addPath(slotPath)
    ctx.setFillColor(NSColor(calibratedRed: 0.30, green: 0.44, blue: 0.52, alpha: 0.08).cgColor)
    ctx.fillPath()
    ctx.addPath(slotPath)
    ctx.setStrokeColor(NSColor(calibratedRed: 0.28, green: 0.37, blue: 0.42, alpha: 0.36).cgColor)
    ctx.setLineWidth(1.3)
    ctx.setLineDash(phase: 0, lengths: [4, 4])
    ctx.strokePath()
    ctx.restoreGState()

    // Upright bottom guide card for Gatekeeper first-launch (matches sand aesthetic cleanly)
    drawText(
        "将 DockWater 拖入中间「应用程序」即可安装",
        font: NSFont.systemFont(ofSize: 11.5, weight: .medium),
        color: NSColor(calibratedRed: 0.30, green: 0.26, blue: 0.21, alpha: 0.78),
        centerX: logicalW * 0.5,
        topY: 389
    )

    let cardRect = CGRect(x: 28, y: 412, width: logicalW - 56, height: 86)
    let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 14, cornerHeight: 14, transform: nil)
    ctx.addPath(cardPath)
    ctx.setFillColor(NSColor(calibratedRed: 1.0, green: 0.99, blue: 0.96, alpha: 0.56).cgColor)
    ctx.fillPath()
    ctx.addPath(cardPath)
    ctx.setStrokeColor(NSColor(calibratedRed: 0.42, green: 0.37, blue: 0.30, alpha: 0.20).cgColor)
    ctx.setLineWidth(1.0)
    ctx.strokePath()

    func drawLeftText(_ text: String, font: NSFont, color: NSColor, x: CGFloat, topY: CGFloat) {
        let attr = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color])
        let sz = attr.size()
        ctx.saveGState()
        ctx.translateBy(x: x, y: topY + sz.height)
        ctx.scaleBy(x: 1, y: -1)
        attr.draw(at: .zero)
        ctx.restoreGState()
    }

    drawText(
        "首次打开若被系统拦截（仅需一次）",
        font: NSFont.systemFont(ofSize: 11.5, weight: .semibold),
        color: NSColor(calibratedRed: 0.22, green: 0.20, blue: 0.17, alpha: 0.92),
        centerX: logicalW * 0.5,
        topY: 421
    )
    drawLeftText(
        "① 前往「系统设置 → 隐私与安全」，滑到底部点击「仍要打开」",
        font: NSFont.systemFont(ofSize: 11, weight: .regular),
        color: NSColor(calibratedRed: 0.26, green: 0.23, blue: 0.20, alpha: 0.86),
        x: 46,
        topY: 441
    )
    drawLeftText(
        "② 若提示「已损坏」，打开右上「首次打开说明.txt」复制以下命令在终端执行：",
        font: NSFont.systemFont(ofSize: 10.5, weight: .regular),
        color: NSColor(calibratedRed: 0.30, green: 0.27, blue: 0.23, alpha: 0.78),
        x: 46,
        topY: 458
    )

    let codeRect = CGRect(x: 46, y: 474, width: logicalW - 92, height: 18)
    let codePath = CGPath(roundedRect: codeRect, cornerWidth: 5, cornerHeight: 5, transform: nil)
    ctx.addPath(codePath)
    ctx.setFillColor(NSColor(calibratedRed: 0.20, green: 0.23, blue: 0.26, alpha: 0.08).cgColor)
    ctx.fillPath()
    drawText(
        "xattr -dr com.apple.quarantine /Applications/DockWater.app",
        font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .medium),
        color: NSColor(calibratedRed: 0.16, green: 0.22, blue: 0.28, alpha: 0.90),
        centerX: logicalW * 0.5,
        topY: 477
    )

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let fm = FileManager.default
let tmpDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("DockWaterDMGBG")
try? fm.removeItem(at: tmpDir)
try fm.createDirectory(at: tmpDir, withIntermediateDirectories: true)

let url1x = tmpDir.appendingPathComponent("bg_1x.png")
let url2x = tmpDir.appendingPathComponent("bg_2x.png")
guard let data1x = renderPNG(scale: 1.0), let data2x = renderPNG(scale: 2.0) else {
    fputs("Failed to render PNG\n", stderr)
    exit(1)
}
try data1x.write(to: url1x)
try data2x.write(to: url2x)

// Save preview PNG if requested via 3rd arg
if CommandLine.arguments.count > 2 {
    try data2x.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
}

let outURL = URL(fileURLWithPath: outPath)
try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try? fm.removeItem(at: outURL)

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/tiffutil")
proc.arguments = ["-cathidpicheck", url1x.path, url2x.path, "-out", outURL.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fputs("tiffutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}
try? fm.removeItem(at: tmpDir)
print("Generated \(outURL.path)")
