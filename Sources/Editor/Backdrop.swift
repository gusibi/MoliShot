import AppKit
import CoreImage

/// Export framing styles that place the annotated screenshot on a generated
/// backdrop. Applied only at export time (copy/save/upload/shelf): the
/// original canvas, OCR, pin and captured history stay untouched.
enum BackdropPreset: String, CaseIterable, Codable {
    case none, frosted, graphite, cream, blush, mint, lavender
    case sunset, mist, dune, aurora, ocean, nightSky, grid, paper, bokeh

    var isEnabled: Bool { self != .none }

    /// Dark canvases get a deeper shadow and a subtler rim highlight.
    var isDarkCanvas: Bool {
        switch self {
        case .graphite, .sunset, .aurora, .ocean, .nightSky, .bokeh:
            return true
        default:
            return false
        }
    }

    var title: String {
        switch self {
        case .none: return BackdropText.text("原图", "Original")
        case .frosted: return BackdropText.text("磨砂玻璃", "Frosted")
        case .graphite: return BackdropText.text("石墨", "Graphite")
        case .cream: return BackdropText.text("奶油", "Cream")
        case .blush: return BackdropText.text("樱花", "Blush")
        case .mint: return BackdropText.text("薄荷", "Mint")
        case .lavender: return BackdropText.text("薰衣草", "Lavender")
        case .sunset: return BackdropText.text("日落", "Sunset")
        case .mist: return BackdropText.text("雾山", "Mist")
        case .dune: return BackdropText.text("沙丘", "Dune")
        case .aurora: return BackdropText.text("极光", "Aurora")
        case .ocean: return BackdropText.text("深海", "Ocean")
        case .nightSky: return BackdropText.text("星空", "Night Sky")
        case .grid: return BackdropText.text("方格", "Grid")
        case .paper: return BackdropText.text("纸感", "Paper")
        case .bokeh: return BackdropText.text("光斑", "Bokeh")
        }
    }
}

/// Copy kept next to the backdrop feature, like `ShelfText`.
enum BackdropText {
    static func text(_ zh: String, _ en: String) -> String { L10n.isChinese ? zh : en }
    static var title: String { text("背景", "Backdrop") }
    static var hint: String { text("复制或保存时套用，不影响原始截图", "Applied when copying or saving. The original stays untouched.") }
    static func copied(_ preset: BackdropPreset) -> String {
        text("已复制 · \(preset.title)背景", "Copied with \(preset.title) backdrop")
    }
    static func applied(_ preset: BackdropPreset) -> String {
        preset.isEnabled
            ? text("已套用\(preset.title)背景", "\(preset.title) backdrop applied")
            : text("已关闭背景", "Backdrop off")
    }
}

/// Renders an annotated screenshot onto a generated backdrop: margin,
/// rounded corners, soft drop shadow, then the preset artwork behind it.
/// Works in real pixel space and preserves the source's logical scale so
/// `pngData()` / pasteboard / save output stay at native resolution.
enum BackgroundRenderer {

    private static let ciContext = CIContext()

    /// Longest-side target for thumbnail previews while picking a backdrop.
    static let previewMaxDimension = 220

    /// Downscale once for picker tiles so every preset previews from the same
    /// small source instead of re-sampling the full screenshot per tile.
    static func previewImage(from image: NSImage, maxDimension: Int = previewMaxDimension) -> NSImage {
        guard let cg = image.cgImageRef, max(cg.width, cg.height) > maxDimension,
              let small = downscaled(cg, maxDimension: maxDimension) else { return image }
        return NSImage(cgImage: small, size: NSSize(width: small.width, height: small.height))
    }

    /// - Parameter maxDimension: When set, the source is downscaled first
    ///   (used for live picker thumbnails). Output keeps the aspect ratio of
    ///   the source plus the frame margin.
    static func render(image: NSImage, preset: BackdropPreset, maxDimension: Int? = nil) -> NSImage {
        guard preset.isEnabled, let fullCG = image.cgImageRef else { return image }
        let sourceCG: CGImage
        if let maxDimension, max(fullCG.width, fullCG.height) > maxDimension,
           let small = downscaled(fullCG, maxDimension: maxDimension) {
            sourceCG = small
        } else {
            sourceCG = fullCG
        }

        let srcW = sourceCG.width
        let srcH = sourceCG.height
        guard srcW > 0, srcH > 0 else { return image }
        let margin = max(10, Int((CGFloat(min(srcW, srcH)) * 0.10).rounded()))
        let outW = srcW + margin * 2
        let outH = srcH + margin * 2

        guard let outCG = makeBitmap(width: outW, height: outH, draw: { rect in
            let canvas = rect
            let sourceImage = NSImage(cgImage: sourceCG, size: NSSize(width: srcW, height: srcH))
            drawBackground(preset, in: canvas, sourceCG: sourceCG)
            let shotRect = canvas.insetBy(dx: CGFloat(margin), dy: CGFloat(margin))
            let radius = max(CGFloat(6), min(CGFloat(min(srcW, srcH)) * 0.03, 36))
            drawScreenshot(sourceImage, in: shotRect, cornerRadius: radius, margin: CGFloat(margin), preset: preset)
        }) else { return image }

        let logicalScale = fullCG.width > 0 ? image.size.width / CGFloat(fullCG.width) : 1
        return NSImage(cgImage: outCG, size: NSSize(width: CGFloat(outW) * logicalScale,
                                                    height: CGFloat(outH) * logicalScale))
    }

    // MARK: - Bitmap & image helpers

    private static func makeBitmap(width: Int, height: Int, draw: (NSRect) -> Void) -> CGImage? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ), let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        rep.size = NSSize(width: width, height: height)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        context.shouldAntialias = true
        draw(NSRect(x: 0, y: 0, width: width, height: height))
        context.flushGraphics()
        NSGraphicsContext.current = previous
        return rep.cgImage
    }

    private static func downscaled(_ cg: CGImage, maxDimension: Int) -> CGImage? {
        let longest = max(cg.width, cg.height)
        guard longest > maxDimension else { return cg }
        let scale = CGFloat(maxDimension) / CGFloat(longest)
        let width = max(1, Int((CGFloat(cg.width) * scale).rounded()))
        let height = max(1, Int((CGFloat(cg.height) * scale).rounded()))
        let source = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        return makeBitmap(width: width, height: height) { rect in
            source.draw(in: rect, from: .zero, operation: .copy, fraction: 1,
                        respectFlipped: true,
                        hints: [.interpolation: NSImageInterpolation.high.rawValue])
        }
    }

    private static func blurredImage(from cg: CGImage, radius: CGFloat) -> CGImage? {
        let input = CIImage(cgImage: cg)
        guard let filter = CIFilter(name: "CIGaussianBlur") else { return nil }
        filter.setValue(input.clampedToExtent(), forKey: kCIInputImageKey)
        filter.setValue(radius, forKey: kCIInputRadiusKey)
        guard let output = filter.outputImage?.cropped(to: input.extent) else { return nil }
        return ciContext.createCGImage(output, from: input.extent)
    }

    private static func drawAspectFill(_ image: NSImage, in rect: NSRect) {
        let src = image.size
        guard src.width > 0, src.height > 0 else { return }
        let scale = max(rect.width / src.width, rect.height / src.height)
        let size = NSSize(width: src.width * scale, height: src.height * scale)
        let target = NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2,
                            width: size.width, height: size.height)
        image.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1,
                   respectFlipped: true,
                   hints: [.interpolation: NSImageInterpolation.high.rawValue])
    }

    // MARK: - Screenshot card

    private static func drawScreenshot(_ image: NSImage, in rect: NSRect, cornerRadius: CGFloat,
                                       margin: CGFloat, preset: BackdropPreset) {
        let path = NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius)

        let shadow = NSShadow()
        let dark = preset.isDarkCanvas
        shadow.shadowColor = NSColor.black.withAlphaComponent(preset == .frosted ? 0.38 : (dark ? 0.55 : 0.26))
        shadow.shadowBlurRadius = max(6, margin * 0.7)
        shadow.shadowOffset = NSSize(width: 0, height: -max(3, margin * 0.24))
        NSGraphicsContext.saveGraphicsState()
        shadow.set()
        NSColor.black.withAlphaComponent(0.88).setFill()
        path.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        path.addClip()
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1,
                   respectFlipped: true,
                   hints: [.interpolation: NSImageInterpolation.high.rawValue])
        NSGraphicsContext.restoreGraphicsState()

        // A hairline rim keeps the card crisp against busy backdrops.
        path.lineWidth = max(1, margin * 0.022)
        NSColor.white.withAlphaComponent(preset == .frosted ? 0.45 : (dark ? 0.18 : 0.35)).setStroke()
        path.stroke()
    }

    // MARK: - Low-level drawing

    private static func srgb(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor.srgb(hex: hex, alpha: alpha)
    }

    private static func fillLinear(_ rect: NSRect, colors: [NSColor], from: NSPoint, to: NSPoint) {
        guard let gradient = NSGradient(colors: colors) else { return }
        gradient.draw(from: from, to: to, options: [])
    }

    private static func fillLinear(_ rect: NSRect, colors: [NSColor], angle: CGFloat) {
        guard let gradient = NSGradient(colors: colors) else { return }
        gradient.draw(in: rect, angle: angle)
    }

    private static func radialGlow(center: NSPoint, radius: CGFloat, color: NSColor, alpha: CGFloat) {
        guard radius > 0, alpha > 0,
              let gradient = NSGradient(colors: [color.withAlphaComponent(alpha), color.withAlphaComponent(0)]) else { return }
        gradient.draw(fromCenter: center, radius: 0, toCenter: center, radius: radius, options: [])
    }

    private static func vignette(in rect: NSRect, color: NSColor, alpha: CGFloat) {
        let center = NSPoint(x: rect.midX, y: rect.midY)
        let outer = hypot(rect.width, rect.height) * 0.55
        guard let gradient = NSGradient(colors: [color.withAlphaComponent(0), color.withAlphaComponent(alpha)]) else { return }
        gradient.draw(fromCenter: center, radius: outer * 0.35,
                      toCenter: center, radius: outer,
                      options: [.drawsAfterEndingLocation])
    }

    private static func fillCircle(center: NSPoint, radius: CGFloat, color: NSColor) {
        color.setFill()
        NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius,
                                    width: radius * 2, height: radius * 2)).fill()
    }

    private static func strokeCircle(center: NSPoint, radius: CGFloat, color: NSColor, lineWidth: CGFloat) {
        color.setStroke()
        let path = NSBezierPath(ovalIn: NSRect(x: center.x - radius, y: center.y - radius,
                                               width: radius * 2, height: radius * 2))
        path.lineWidth = lineWidth
        path.stroke()
    }

    private static func fillWedge(apex: NSPoint, to p1: NSPoint, to p2: NSPoint, color: NSColor) {
        let path = NSBezierPath()
        path.move(to: apex)
        path.line(to: p1)
        path.line(to: p2)
        path.close()
        color.setFill()
        path.fill()
    }

    private static func ridge(in rect: NSRect, baseline: CGFloat, amplitude: CGFloat,
                              frequency: CGFloat, phase: CGFloat, color: NSColor) {
        let path = NSBezierPath()
        let steps = 64
        path.move(to: NSPoint(x: rect.minX, y: rect.minY))
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let x = rect.minX + rect.width * t
            let wave = sin(t * frequency * 2 * .pi + phase) * 0.65
                + sin(t * frequency * 2.3 * 2 * .pi + phase * 1.7) * 0.35
            let y = rect.minY + rect.height * (baseline + amplitude * wave)
            path.line(to: NSPoint(x: x, y: y))
        }
        path.line(to: NSPoint(x: rect.maxX, y: rect.minY))
        path.close()
        color.setFill()
        path.fill()
    }

    private static func strokeWave(in rect: NSRect, baseline: CGFloat, amplitude: CGFloat,
                                   wavelength: CGFloat, phase: CGFloat, color: NSColor, lineWidth: CGFloat) {
        let path = NSBezierPath()
        let steps = 72
        for i in 0...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let x = rect.minX + rect.width * t
            let y = rect.minY + rect.height * baseline
                + sin(t * wavelength * 2 * .pi + phase) * rect.height * amplitude
            let point = NSPoint(x: x, y: y)
            if i == 0 { path.move(to: point) } else { path.line(to: point) }
        }
        color.setStroke()
        path.lineWidth = lineWidth
        path.stroke()
    }

    /// Deterministic pseudo-random generator so presets look identical on
    /// every render (and in tests) without storing any assets.
    private struct SeededRandom {
        private var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> CGFloat {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return CGFloat((state >> 33) & 0xFFFFFF) / CGFloat(0xFFFFFF)
        }
        mutating func range(_ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
            lower + (upper - lower) * next()
        }
    }

    // MARK: - Preset backgrounds

    private static func drawBackground(_ preset: BackdropPreset, in rect: NSRect, sourceCG: CGImage) {
        let w = rect.width
        let h = rect.height
        let short = min(w, h)
        let long = max(w, h)
        let bottomLeft = NSPoint(x: rect.minX, y: rect.minY)
        let topRight = NSPoint(x: rect.maxX, y: rect.maxY)
        let bottomCenter = NSPoint(x: rect.midX, y: rect.minY)
        let topCenter = NSPoint(x: rect.midX, y: rect.maxY)

        switch preset {
        case .none:
            break

        case .frosted:
            let small = downscaled(sourceCG, maxDimension: 720) ?? sourceCG
            let blurredCG = blurredImage(from: small, radius: 28) ?? small
            let blurred = NSImage(cgImage: blurredCG, size: NSSize(width: blurredCG.width, height: blurredCG.height))
            drawAspectFill(blurred, in: rect)
            NSColor.white.withAlphaComponent(0.16).setFill()
            rect.fill()
            if let sheen = NSGradient(colors: [
                NSColor.white.withAlphaComponent(0.20),
                NSColor.clear,
                NSColor.black.withAlphaComponent(0.16),
            ]) {
                sheen.draw(from: NSPoint(x: rect.midX, y: rect.maxY),
                           to: NSPoint(x: rect.midX, y: rect.minY), options: [])
            }
            vignette(in: rect, color: .black, alpha: 0.18)

        case .graphite:
            fillLinear(rect, colors: [srgb(0x17181B), srgb(0x2B2E34), srgb(0x1F2126)], from: bottomLeft, to: topRight)
            radialGlow(center: NSPoint(x: rect.minX + w * 0.18, y: rect.maxY - h * 0.12),
                       radius: long * 0.6, color: .white, alpha: 0.08)
            vignette(in: rect, color: .black, alpha: 0.30)

        case .cream:
            fillLinear(rect, colors: [srgb(0xFBF5EA), srgb(0xEFE3D0), srgb(0xE7D7C0)], from: bottomLeft, to: topRight)
            radialGlow(center: NSPoint(x: rect.minX + w * 0.15, y: rect.maxY - h * 0.12),
                       radius: long * 0.65, color: .white, alpha: 0.35)
            radialGlow(center: NSPoint(x: rect.maxX - w * 0.1, y: rect.minY + h * 0.1),
                       radius: short * 0.7, color: srgb(0xD9BFA0), alpha: 0.25)
            vignette(in: rect, color: srgb(0x7A5B3A), alpha: 0.10)

        case .blush:
            fillLinear(rect, colors: [srgb(0xFFEFF4), srgb(0xFAD3E2), srgb(0xEAB8D2)], from: bottomLeft, to: topRight)
            radialGlow(center: NSPoint(x: rect.minX + w * 0.15, y: rect.maxY - h * 0.12),
                       radius: long * 0.65, color: .white, alpha: 0.45)
            radialGlow(center: NSPoint(x: rect.maxX - w * 0.08, y: rect.minY + h * 0.1),
                       radius: short * 0.75, color: srgb(0xFF9FC4), alpha: 0.30)
            vignette(in: rect, color: srgb(0xA34A73), alpha: 0.12)

        case .mint:
            fillLinear(rect, colors: [srgb(0xEDFBF5), srgb(0xC9F0E1), srgb(0x9ADECB)], from: bottomLeft, to: topRight)
            radialGlow(center: NSPoint(x: rect.maxX - w * 0.12, y: rect.maxY - h * 0.1),
                       radius: long * 0.6, color: .white, alpha: 0.40)
            radialGlow(center: NSPoint(x: rect.minX + w * 0.1, y: rect.minY + h * 0.12),
                       radius: short * 0.7, color: srgb(0x6CCFB0), alpha: 0.25)
            vignette(in: rect, color: srgb(0x2E7D68), alpha: 0.10)

        case .lavender:
            fillLinear(rect, colors: [srgb(0xF6F1FF), srgb(0xDED0FF), srgb(0xC2ABF4)], from: bottomLeft, to: topRight)
            radialGlow(center: NSPoint(x: rect.minX + w * 0.15, y: rect.maxY - h * 0.12),
                       radius: long * 0.62, color: .white, alpha: 0.40)
            radialGlow(center: NSPoint(x: rect.maxX - w * 0.08, y: rect.minY + h * 0.1),
                       radius: short * 0.72, color: srgb(0xB28CFF), alpha: 0.25)
            vignette(in: rect, color: srgb(0x5B3E96), alpha: 0.13)

        case .sunset:
            fillLinear(rect, colors: [srgb(0xFFC27A), srgb(0xFF8E6B), srgb(0xD8557E), srgb(0x6B2D6B), srgb(0x24173F)],
                       from: bottomCenter, to: topCenter)
            let sunCenter = NSPoint(x: rect.minX + w * 0.82, y: rect.minY + h * 0.74)
            radialGlow(center: sunCenter, radius: short * 0.48, color: srgb(0xFFE3A8), alpha: 0.70)
            fillCircle(center: sunCenter, radius: short * 0.095, color: srgb(0xFFF3D0, alpha: 0.95))
            ridge(in: rect, baseline: 0.17, amplitude: 0.055, frequency: 1.1, phase: 0.6, color: srgb(0x4A2354))
            ridge(in: rect, baseline: 0.10, amplitude: 0.050, frequency: 1.4, phase: 2.1, color: srgb(0x2E1639))
            ridge(in: rect, baseline: 0.045, amplitude: 0.040, frequency: 1.8, phase: 3.4, color: srgb(0x180C22))
            vignette(in: rect, color: srgb(0x14081F), alpha: 0.22)

        case .mist:
            fillLinear(rect, colors: [srgb(0x4F7188), srgb(0x8FAEC2), srgb(0xC7DDE8), srgb(0xEAF4FA)],
                       from: bottomCenter, to: topCenter)
            let sunCenter = NSPoint(x: rect.minX + w * 0.78, y: rect.minY + h * 0.78)
            radialGlow(center: sunCenter, radius: short * 0.42, color: .white, alpha: 0.55)
            fillCircle(center: sunCenter, radius: short * 0.065, color: NSColor.white.withAlphaComponent(0.9))
            ridge(in: rect, baseline: 0.32, amplitude: 0.075, frequency: 1.3, phase: 0.2, color: srgb(0x8AA8BC))
            ridge(in: rect, baseline: 0.21, amplitude: 0.065, frequency: 1.7, phase: 1.1, color: srgb(0x5E7E94))
            ridge(in: rect, baseline: 0.11, amplitude: 0.055, frequency: 2.0, phase: 2.3, color: srgb(0x35506A))
            // Low fog bands soften the base of the ridges.
            if let fog = NSGradient(colors: [NSColor.clear, NSColor.white.withAlphaComponent(0.28), NSColor.clear]) {
                let band = NSRect(x: rect.minX, y: rect.minY + h * 0.16, width: w, height: h * 0.24)
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: band).addClip()
                fog.draw(from: NSPoint(x: rect.midX, y: band.minY),
                         to: NSPoint(x: rect.midX, y: band.maxY), options: [])
                NSGraphicsContext.restoreGraphicsState()
            }
            vignette(in: rect, color: srgb(0x20394D), alpha: 0.16)

        case .dune:
            fillLinear(rect, colors: [srgb(0xE8A96E), srgb(0xF6C882), srgb(0xFBE4BF)],
                       from: bottomCenter, to: topCenter)
            let sunCenter = NSPoint(x: rect.minX + w * 0.18, y: rect.minY + h * 0.72)
            radialGlow(center: sunCenter, radius: short * 0.45, color: srgb(0xFFF6DC), alpha: 0.65)
            ridge(in: rect, baseline: 0.31, amplitude: 0.080, frequency: 0.8, phase: 0.4, color: srgb(0xE2A566))
            ridge(in: rect, baseline: 0.21, amplitude: 0.070, frequency: 0.95, phase: 1.6, color: srgb(0xC8844A))
            ridge(in: rect, baseline: 0.11, amplitude: 0.060, frequency: 1.1, phase: 2.7, color: srgb(0x9B5A36))
            vignette(in: rect, color: srgb(0x5E3420), alpha: 0.14)

        case .aurora:
            fillLinear(rect, colors: [srgb(0x041019), srgb(0x081C2B), srgb(0x0C2A3A)],
                       from: bottomCenter, to: topCenter)
            let ribbonColors = [srgb(0x4DFFB0), srgb(0x36E0D0), srgb(0x8B7CFF)]
            let steps = 36
            for i in 0...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let x = rect.minX + w * t
                let y = rect.minY + h * (0.55 + 0.18 * sin(t * 2 * .pi * 1.4 + 0.4)
                    + 0.08 * sin(t * 2 * .pi * 3.1))
                let color = ribbonColors[min(ribbonColors.count - 1, Int(t * CGFloat(ribbonColors.count)))]
                let radius = short * (0.16 + 0.06 * sin(t * 2 * .pi * 2.1))
                radialGlow(center: NSPoint(x: x, y: y), radius: radius, color: color, alpha: 0.22)
            }
            for i in 0...20 {
                let t = CGFloat(i) / 20
                let x = rect.minX + w * (0.1 + 0.85 * t)
                let y = rect.minY + h * (0.78 + 0.10 * sin(t * 2 * .pi * 1.2))
                radialGlow(center: NSPoint(x: x, y: y), radius: short * 0.11,
                           color: i % 2 == 0 ? srgb(0x7DFFE0) : srgb(0xA68CFF), alpha: 0.14)
            }
            var stars = SeededRandom(seed: 0xA0A0)
            for _ in 0..<45 {
                let x = rect.minX + w * stars.next()
                let y = rect.minY + h * stars.next()
                let r = max(0.6, short * 0.0012 * stars.range(0.6, 2.0))
                fillCircle(center: NSPoint(x: x, y: y), radius: r,
                           color: NSColor.white.withAlphaComponent(stars.range(0.35, 0.85)))
            }
            vignette(in: rect, color: .black, alpha: 0.35)

        case .ocean:
            fillLinear(rect, colors: [srgb(0x031A30), srgb(0x073A58), srgb(0x0E6580)],
                       from: bottomCenter, to: topCenter)
            let apex = NSPoint(x: rect.midX, y: rect.maxY)
            for i in -3...3 {
                let spread = CGFloat(i) * w * 0.14
                let p1 = NSPoint(x: rect.midX + spread - w * 0.06, y: rect.minY)
                let p2 = NSPoint(x: rect.midX + spread + w * 0.06, y: rect.minY)
                fillWedge(apex: apex, to: p1, to: p2, color: NSColor.white.withAlphaComponent(0.035))
            }
            radialGlow(center: apex, radius: long * 0.5, color: srgb(0x7FF3FF), alpha: 0.18)
            for i in 0..<5 {
                strokeWave(in: rect, baseline: 0.10 + CGFloat(i) * 0.055,
                           amplitude: 0.018, wavelength: 1.1 + CGFloat(i) * 0.25,
                           phase: CGFloat(i) * 1.3,
                           color: NSColor.white.withAlphaComponent(0.10 + CGFloat(i) * 0.025),
                           lineWidth: max(1, short * 0.004))
            }
            var bubbles = SeededRandom(seed: 0x0CEA)
            for _ in 0..<20 {
                let x = rect.minX + w * bubbles.next()
                let y = rect.minY + h * bubbles.next()
                let r = short * bubbles.range(0.002, 0.008)
                fillCircle(center: NSPoint(x: x, y: y), radius: r,
                           color: NSColor.white.withAlphaComponent(bubbles.range(0.06, 0.18)))
            }
            vignette(in: rect, color: srgb(0x010B18), alpha: 0.30)

        case .nightSky:
            fillLinear(rect, colors: [srgb(0x050817), srgb(0x0B1232), srgb(0x1A2450)],
                       from: bottomLeft, to: topRight)
            let nebulaColors = [srgb(0x7C6CFF), srgb(0x4D8DFF), srgb(0xC86CFF)]
            for i in 0..<8 {
                let t = CGFloat(i) / 7
                let center = NSPoint(x: rect.minX + w * (0.15 + 0.7 * t),
                                     y: rect.minY + h * (0.12 + 0.78 * t))
                radialGlow(center: center, radius: long * 0.28,
                           color: nebulaColors[i % nebulaColors.count], alpha: 0.10)
            }
            var stars = SeededRandom(seed: 0x57A25)
            for _ in 0..<120 {
                let x = rect.minX + w * stars.next()
                let y = rect.minY + h * stars.next()
                let r = max(0.5, short * 0.0012 * stars.range(0.5, 2.4))
                fillCircle(center: NSPoint(x: x, y: y), radius: r,
                           color: NSColor.white.withAlphaComponent(stars.range(0.25, 1.0)))
            }
            vignette(in: rect, color: .black, alpha: 0.25)

        case .grid:
            fillLinear(rect, colors: [srgb(0xF8FAFD), srgb(0xE9F0F8), srgb(0xDFE9F4)],
                       from: bottomLeft, to: topRight)
            let spacing = max(12, short * 0.065)
            let minor = NSBezierPath()
            let major = NSBezierPath()
            let minorWidth = max(1, short * 0.002)
            var index = 0
            var x = rect.minX + spacing
            while x < rect.maxX {
                let path = index % 4 == 0 ? major : minor
                path.move(to: NSPoint(x: x, y: rect.minY))
                path.line(to: NSPoint(x: x, y: rect.maxY))
                x += spacing
                index += 1
            }
            index = 0
            var y = rect.minY + spacing
            while y < rect.maxY {
                let path = index % 4 == 0 ? major : minor
                path.move(to: NSPoint(x: rect.minX, y: y))
                path.line(to: NSPoint(x: rect.maxX, y: y))
                y += spacing
                index += 1
            }
            srgb(0x9FB6CF, alpha: 0.55).setStroke()
            minor.lineWidth = minorWidth
            minor.stroke()
            srgb(0x7C9BBF, alpha: 0.55).setStroke()
            major.lineWidth = minorWidth * 1.6
            major.stroke()
            radialGlow(center: NSPoint(x: rect.minX + w * 0.15, y: rect.maxY - h * 0.1),
                       radius: long * 0.55, color: .white, alpha: 0.30)
            vignette(in: rect, color: srgb(0x5E7FA3), alpha: 0.08)

        case .paper:
            srgb(0xFBF6EC).setFill()
            rect.fill()
            radialGlow(center: NSPoint(x: rect.minX + w * 0.1, y: rect.maxY - h * 0.1),
                       radius: long * 0.42, color: srgb(0xFFD9C2), alpha: 0.45)
            radialGlow(center: NSPoint(x: rect.maxX - w * 0.1, y: rect.maxY - h * 0.12),
                       radius: long * 0.40, color: srgb(0xCFE8FF), alpha: 0.40)
            radialGlow(center: NSPoint(x: rect.minX + w * 0.08, y: rect.minY + h * 0.1),
                       radius: long * 0.40, color: srgb(0xFFF0B8), alpha: 0.40)
            radialGlow(center: NSPoint(x: rect.maxX - w * 0.1, y: rect.minY + h * 0.1),
                       radius: long * 0.42, color: srgb(0xFFD3E2), alpha: 0.42)
            var grain = SeededRandom(seed: 0x9A9E2)
            for _ in 0..<140 {
                let x = rect.minX + w * grain.next()
                let y = rect.minY + h * grain.next()
                let r = max(0.4, short * 0.0016 * grain.range(0.5, 1.5))
                fillCircle(center: NSPoint(x: x, y: y), radius: r,
                           color: NSColor.black.withAlphaComponent(0.025))
            }
            vignette(in: rect, color: srgb(0xA38A6B), alpha: 0.10)

        case .bokeh:
            fillLinear(rect, colors: [srgb(0x120D24), srgb(0x24173F), srgb(0x3A1F4D)],
                       from: bottomLeft, to: topRight)
            let palette = [srgb(0xFFD79A), srgb(0xFF9EC4), srgb(0x8FE8FF), srgb(0xB79BFF)]
            var bokeh = SeededRandom(seed: 0xB0CEA)
            for i in 0..<22 {
                let center = NSPoint(x: rect.minX + w * bokeh.next(), y: rect.minY + h * bokeh.next())
                let radius = short * bokeh.range(0.035, 0.13)
                let color = palette[i % palette.count]
                radialGlow(center: center, radius: radius * 1.5, color: color, alpha: 0.32)
                fillCircle(center: center, radius: radius * 0.55, color: color.withAlphaComponent(0.20))
                strokeCircle(center: center, radius: radius * 0.9, color: color.withAlphaComponent(0.16),
                             lineWidth: max(1, short * 0.004))
            }
            vignette(in: rect, color: .black, alpha: 0.30)
        }
    }
}
