import AppKit
import Foundation

// Generates an understated mineral-ocean squircle AppIcon.icns for DockWater.
let outputPath = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Resources/AppIcon.icns"
let workDir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("DockWaterIcon.iconset")
let fm = FileManager.default
try? fm.removeItem(at: workDir)
try fm.createDirectory(at: workDir, withIntermediateDirectories: true)

func renderIcon(size: Int) -> Data? {
    let s = CGFloat(size)
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: size,
        pixelsHigh: size,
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

    let cs = CGColorSpaceCreateDeviceRGB()
    let inset = s * 0.088
    let rect = CGRect(x: inset, y: inset, width: s - inset * 2, height: s - inset * 2)
    let radius = rect.width * 0.225
    let squircle = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)

    // Soft ambient shadow
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.018), blur: s * 0.035, color: NSColor(calibratedWhite: 0, alpha: 0.30).cgColor)
    ctx.addPath(squircle)
    ctx.setFillColor(NSColor(calibratedRed: 0.09, green: 0.12, blue: 0.15, alpha: 1.0).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Clip to squircle
    ctx.saveGState()
    ctx.addPath(squircle)
    ctx.clip()

    // Matte slate glass backdrop
    let bgColors = [
        NSColor(calibratedRed: 0.14, green: 0.18, blue: 0.22, alpha: 1.0).cgColor,
        NSColor(calibratedRed: 0.08, green: 0.11, blue: 0.14, alpha: 1.0).cgColor
    ] as CFArray
    if let bgGrad = CGGradient(colorsSpace: cs, colors: bgColors, locations: [0.0, 1.0]) {
        ctx.drawLinearGradient(bgGrad, start: CGPoint(x: s * 0.5, y: rect.maxY), end: CGPoint(x: s * 0.5, y: rect.minY), options: [])
    }

    // Subtle frosted glass Dock pill silhouette inside lower half
    let pillW = rect.width * 0.80
    let pillH = rect.height * 0.36
    let pillRect = CGRect(x: (s - pillW) * 0.5, y: rect.minY + rect.height * 0.24, width: pillW, height: pillH)
    let pillPath = CGPath(roundedRect: pillRect, cornerWidth: pillH * 0.36, cornerHeight: pillH * 0.36, transform: nil)

    ctx.saveGState()
    ctx.addPath(pillPath)
    ctx.clip()

    // Glass interior tint
    ctx.setFillColor(NSColor(calibratedRed: 0.17, green: 0.23, blue: 0.28, alpha: 0.65).cgColor)
    ctx.fill(pillRect)

    // Back wave
    let backWave = CGMutablePath()
    backWave.move(to: CGPoint(x: pillRect.minX, y: pillRect.minY))
    for i in 0...60 {
        let u = CGFloat(i) / 60.0
        let x = pillRect.minX + u * pillRect.width
        let centerEnv = exp(-pow((u - 0.5) / 0.26, 2))
        let hNorm = 0.22 + centerEnv * 0.42 + 0.12 * pow(sin(u * .pi * 5.0), 2)
        let y = pillRect.minY + hNorm * pillRect.height
        backWave.addLine(to: CGPoint(x: x, y: y))
    }
    backWave.addLine(to: CGPoint(x: pillRect.maxX, y: pillRect.minY))
    backWave.closeSubpath()
    ctx.addPath(backWave)
    ctx.setFillColor(NSColor(calibratedRed: 0.25, green: 0.41, blue: 0.49, alpha: 0.55).cgColor)
    ctx.fillPath()

    // Front steep symmetric ocean wave
    let frontWave = CGMutablePath()
    let crest = CGMutablePath()
    frontWave.move(to: CGPoint(x: pillRect.minX, y: pillRect.minY))
    for i in 0...80 {
        let u = CGFloat(i) / 80.0
        let x = pillRect.minX + u * pillRect.width
        let d = abs(u - 0.5) * 2.0
        let bass = exp(-pow(d / 0.40, 2)) * 0.52
        let side = exp(-pow((d - 0.66) / 0.22, 2)) * 0.30
        let chop = pow(0.5 + 0.5 * cos(d * .pi * 5.5), 2.4) * 0.16
        let hNorm = min(0.84, 0.16 + bass + side + chop)
        let y = pillRect.minY + hNorm * pillRect.height
        frontWave.addLine(to: CGPoint(x: x, y: y))
        if i == 0 {
            crest.move(to: CGPoint(x: x, y: y))
        } else {
            crest.addLine(to: CGPoint(x: x, y: y))
        }
    }
    frontWave.addLine(to: CGPoint(x: pillRect.maxX, y: pillRect.minY))
    frontWave.closeSubpath()

    ctx.saveGState()
    ctx.addPath(frontWave)
    ctx.clip()
    let waveColors = [
        NSColor(calibratedRed: 0.56, green: 0.74, blue: 0.81, alpha: 0.92).cgColor,
        NSColor(calibratedRed: 0.22, green: 0.41, blue: 0.51, alpha: 0.88).cgColor,
        NSColor(calibratedRed: 0.10, green: 0.21, blue: 0.29, alpha: 0.86).cgColor
    ] as CFArray
    if let wGrad = CGGradient(colorsSpace: cs, colors: waveColors, locations: [0.0, 0.48, 1.0]) {
        ctx.drawLinearGradient(wGrad, start: CGPoint(x: pillRect.midX, y: pillRect.maxY), end: CGPoint(x: pillRect.midX, y: pillRect.minY), options: [])
    }
    ctx.restoreGState()

    // Foam crest highlight
    ctx.addPath(crest)
    ctx.setStrokeColor(NSColor(calibratedRed: 0.94, green: 0.98, blue: 1.0, alpha: 0.90).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.011))
    ctx.setLineCap(.round)
    ctx.setLineJoin(.round)
    ctx.strokePath()

    // Delicate spray dots
    let dots: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [
        (0.47, 0.82, 0.012, 0.85),
        (0.52, 0.86, 0.009, 0.72),
        (0.54, 0.78, 0.011, 0.80),
        (0.24, 0.62, 0.009, 0.75),
        (0.76, 0.64, 0.009, 0.75)
    ]
    for (ux, uy, rr, al) in dots {
        let cx = pillRect.minX + ux * pillRect.width
        let cy = pillRect.minY + uy * pillRect.height
        let r = max(0.7, rr * s)
        ctx.setFillColor(NSColor(calibratedRed: 0.96, green: 0.99, blue: 1.0, alpha: al).cgColor)
        ctx.fillEllipse(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
    }

    ctx.restoreGState()

    // Crisp Liquid Glass bevel rim around Dock pill
    ctx.addPath(pillPath)
    ctx.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.28).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.008))
    ctx.strokePath()

    // Outer subtle inner highlight
    ctx.addPath(squircle)
    ctx.setStrokeColor(NSColor(calibratedWhite: 1.0, alpha: 0.14).cgColor)
    ctx.setLineWidth(max(1.0, s * 0.008))
    ctx.strokePath()

    ctx.restoreGState()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])
}

let specs: [(String, Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024)
]

for (name, px) in specs {
    if let data = renderIcon(size: px) {
        try data.write(to: workDir.appendingPathComponent(name))
    }
}

let outURL = URL(fileURLWithPath: outputPath)
try fm.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
try? fm.removeItem(at: outURL)

let proc = Process()
proc.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
proc.arguments = ["-c", "icns", workDir.path, "-o", outURL.path]
try proc.run()
proc.waitUntilExit()
guard proc.terminationStatus == 0 else {
    fputs("iconutil failed with status \(proc.terminationStatus)\n", stderr)
    exit(1)
}
try? fm.removeItem(at: workDir)
print("Generated \(outURL.path)")
