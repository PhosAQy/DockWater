import AppKit
import ImageIO
import simd

struct AlbumArtwork {
    let cover: CGImage?
    let gradient: AlbumGradient
    static let empty = AlbumArtwork(cover: nil, gradient: .fallback)

    // A missing thumbnail during a skip is not a colour change. Keep the
    // previous water palette but never put the old sleeve on the new record.
    func updating(with incoming: AlbumArtwork, changingTrack: Bool) -> AlbumArtwork {
        if incoming.cover != nil { return incoming }
        return changingTrack ? AlbumArtwork(cover: nil, gradient: gradient) : self
    }

    // Decode once per cover off the render thread. The same thumbnail supplies
    // both the centre label of the record and the colours of the water.
    static func decode(_ data: Data?) -> AlbumArtwork {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 240,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return .empty }
        return AlbumArtwork(cover: image, gradient: .sample(image))
    }
}

struct AlbumGradient: Equatable {
    typealias RGB = SIMD3<Double>
    let stops: [RGB]
    static let fallback = AlbumGradient(stops: [
        RGB(0.74, 0.98, 1), RGB(0.38, 0.91, 0.98), RGB(0.17, 0.80, 0.98), RGB(0.09, 0.63, 0.93),
        RGB(0.12, 0.53, 0.96), RGB(0.14, 0.44, 0.93), RGB(0.16, 0.34, 0.87)
    ])

    // Blend light intensities (gamma ~2) so complementary colours meet in a
    // luminous transition instead of losing brightness when averaged.
    static func blend(_ a: RGB, _ b: RGB, fraction: Double) -> RGB {
        (a * a * (1 - fraction) + b * b * fraction).squareRoot()
    }

    private static func waterColor(_ sample: RGB, depth: Double) -> RGB {
        let peak = sample.max()
        let chroma = peak - sample.min()
        // A pale cover still needs a coloured body, while dark covers need
        // light without lifting the black component into a muddy grey.
        let ice = RGB(0.47, 0.88, 0.98) - RGB(0.34, 0.38, 0.14) * depth
        let neutral = ice * (0.975 + 0.025 * peak)
        guard chroma > 0.014 else { return neutral }
        let saturation = min(0.89, 0.38 + 0.49 * chroma / peak + 0.15 * depth)
        let tint = RGB(repeating: 1) - (RGB(repeating: peak) - sample) * (saturation / chroma)
        let bright = tint * (0.935 + 0.045 * peak - 0.105 * depth)
        let hueWeight = min(1, (chroma - 0.014) / min(0.075, peak * 0.26))
        return blend(neutral, bright, fraction: hueWeight)
    }

    static func sample(_ cover: CGImage) -> AlbumGradient {
        let side = 56
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                  bytesPerRow: side * 4, space: space,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data else { return .fallback }
        ctx.interpolationQuality = .high
        ctx.draw(cover, in: CGRect(x: 0, y: 0, width: side, height: side))
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        // Blur across each row and then along the vertical axis. Retain the
        // original order of the colours, giving vivid details a little more weight.
        var rows = [RGB](repeating: .zero, count: side)
        var weights = [Double](repeating: 0, count: side)
        for i in stride(from: 0, to: side * side * 4, by: 4) where bytes[i + 3] > 128 {
            let row = i / (side * 4)
            let rgb = RGB(Double(bytes[i]), Double(bytes[i + 1]), Double(bytes[i + 2])) / Double(bytes[i + 3])
            let w = 0.15 + (rgb.max() - rgb.min()) * 2.1
            rows[row] += rgb * rgb * w
            weights[row] += w
        }
        let stops = fallback.stops.indices.map { i -> RGB in
            let t = Double(i) / Double(fallback.stops.count - 1)
            var sum = RGB.zero
            var weight = 0.0
            for y in 0..<side {
                let d = (Double(y) / Double(side - 1) - t) / 0.105
                let w = exp(-0.5 * d * d)
                sum += rows[y] * w
                weight += weights[y] * w
            }
            guard weight > 0.01 else { return fallback.stops[i] }
            return waterColor((sum / weight).squareRoot(), depth: t)
        }
        return AlbumGradient(stops: stops)
    }

    func color(at index: Int) -> NSColor {
        let rgb = stops[index]
        return NSColor(srgbRed: rgb.x, green: rgb.y, blue: rgb.z, alpha: 1)
    }
}

struct AlbumRipple {
    let previous: AlbumGradient
    var front: Float

    // The crest leads a soft band of colour. Bow it with the surface slope.
    func fraction(at u: Float, normal: Float) -> Float {
        let t = min(1, max(0, (front - u + normal * 0.016 + 0.065) / 0.20))
        return t * t * (3 - 2 * t)
    }
}

// Only colour is rasterised here. The same vector outline as the other water
// styles clips the result, so shading cannot change the amount of water.
final class AlbumWaterFill {
    private var bitmap: CGContext?
    private var previousPalette: AlbumGradient?
    private var previousColors = [UInt32]()
    private var palette: AlbumGradient?
    private var colors = [UInt32](repeating: 0, count: 32 * 256)

    private func unpack(_ color: UInt32) -> SIMD3<Float> {
        SIMD3(Float(color >> 16 & 255), Float(color >> 8 & 255), Float(color & 255))
    }

    // Cache the depth and lighting combinations until the cover changes.
    private func updateColors(_ gradient: AlbumGradient) {
        guard gradient != palette else { return }
        palette = gradient
        let stops = gradient.stops.map { $0 * $0 }
        let white = AlbumGradient.RGB(repeating: 1)
        for i in 0..<256 {
            let depth = Double(i) / 255
            let p = depth * Double(stops.count - 1)
            let j = min(Int(p), stops.count - 2)
            let t = p - Double(j)
            let a = stops[max(0, j - 1)], b = stops[j]
            let c = stops[j + 1], d = stops[min(stops.count - 1, j + 2)]
            // A cubic B-spline blends adjacent swatches without sharp colour bands.
            let left = (1 - t) * (1 - t) * (1 - t) / 6
            let right = t * t * t / 6
            let mid = (4 - 6 * t * t + 3 * t * t * t) / 6
            let energy = a * left + b * mid + c * (1 - left - mid - right) + d * right
            let dye = energy.squareRoot()
            let base = dye * (1 - 0.125 * depth) + AlbumGradient.RGB(0.0, 0.017, 0.036)
            let surface = exp(-depth * 12)
            for k in 0..<32 {
                let light = Double(k) / 31
                let glint = surface * (0.17 + 0.31 * light) + 0.05 * light * (1 - depth)
                let body = base * (0.92 + 0.14 * light)
                let rgb = simd_clamp(body + (white - body) * glint, .zero, white) * 255
                colors[k * 256 + i] = 0xff000000 | UInt32(rgb.x) << 16 | UInt32(rgb.y) << 8 | UInt32(rgb.z)
            }
        }
    }

    func draw(in ctx: CGContext, bounds: CGRect, front: [Float], back: [Float], gradient: AlbumGradient,
              ripple: AlbumRipple? = nil) {
        let device = ctx.convertToDeviceSpace(bounds)
        let width = Int(abs(device.width).rounded()), height = Int(abs(device.height).rounded())
        guard width > 0, height > 0, front.count >= 2, front.count == back.count else { return }
        if bitmap?.width != width || bitmap?.height != height {
            bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue)
        }
        guard let bitmap, let data = bitmap.data else { return }
        if let ripple, previousPalette != ripple.previous {
            updateColors(ripple.previous)
            previousColors = colors
            previousPalette = ripple.previous
        }
        updateColors(gradient)
        let pixels = data.assumingMemoryBound(to: UInt32.self)
        let stride = bitmap.bytesPerRow / 4
        let last = front.count - 1
        let dx = Float(last) / Float(width)
        for x in 0..<width {
            let u = (Float(x) + 0.5) * dx
            let j = min(last - 1, Int(u))
            let f = u - Float(j)
            let top = front[j] + (front[j + 1] - front[j]) * f
            let rear = back[j] + (back[j + 1] - back[j]) * f
            let h = max(0.5, top * Float(height))
            // Light comes from the upper left. Average the neighbouring slopes
            // so adjacent columns join smoothly as the wave travels.
            let start = front[j + 1] - front[max(0, j - 1)]
            let end = front[min(last, j + 2)] - front[j]
            let slope = (start + (end - start) * f) * Float(height) * dx * 0.5
            let normal = slope / sqrt(1 + slope * slope)
            let shade = Int((normal + 1) * 15.5 + 0.5) * 256
            let fraction = ripple?.fraction(at: u / Float(last), normal: normal) ?? 1
            // Use the distance below this column's moving surface. The slower
            // rear wave bends the colour most at mid-depth and never moves the edges.
            let bend = min(0.55, max(0, (top - rear) / max(0.01, top))) - 0.18 * normal
            let inverse = 1 / h
            // Cover both endpoints of the segment plus the antialiased edge.
            let high = max(front[j], front[j + 1]) * Float(height)
            for y in 0..<min(height, Int(high.rounded(.up)) + 1) {
                let depth = max(0, 1 - (Float(y) + 0.5) * inverse)
                let refracted = depth - bend * depth * (1 - depth)
                let index = shade + Int(refracted * 255 + 0.5)
                let pixel = (height - y - 1) * stride + x
                if fraction == 1 {
                    pixels[pixel] = colors[index]
                } else if fraction == 0 {
                    pixels[pixel] = previousColors[index]
                } else {
                    // Blend in light intensity to preserve brightness across complementary covers.
                    let a = unpack(previousColors[index])
                    let b = unpack(colors[index])
                    let rgb = (a * a * (1 - fraction) + b * b * fraction).squareRoot()
                    pixels[pixel] = 0xff000000 | UInt32(rgb.x) << 16 | UInt32(rgb.y) << 8 | UInt32(rgb.z)
                }
            }
        }
        if let image = bitmap.makeImage() {
            ctx.draw(image, in: bounds)
        }
    }
}

struct AlbumTransition {
    private var from: AlbumGradient
    private var target: AlbumGradient
    private var start: TimeInterval = 0

    init(_ gradient: AlbumGradient = .fallback) {
        from = gradient
        target = gradient
    }

    mutating func change(to gradient: AlbumGradient, at now: TimeInterval) {
        guard gradient != target else { return }
        from = sample(at: now)
        target = gradient
        start = now
    }

    func sample(at now: TimeInterval) -> AlbumGradient {
        guard from != target else { return target }
        let t = (now - start) / 2.5
        guard t < 1 else { return target }
        guard t > 0 else { return from }
        let eased = t * t * (3 - 2 * t)
        return AlbumGradient(stops: zip(from.stops, target.stops).map { AlbumGradient.blend($0, $1, fraction: eased) })
    }
}
