import AppKit
import XCTest
@testable import MoliShot

final class BackdropRendererTests: XCTestCase {

    func testNoneReturnsSourceUnchanged() {
        let base = makeImage(color: .white, size: NSSize(width: 40, height: 30))
        let out = BackgroundRenderer.render(image: base, preset: .none)
        XCTAssertEqual(out.pngData(), base.pngData())
    }

    func testPresetsExpandCanvasAndPreserveLogicalScale() throws {
        let base = makeImage(color: .white, size: NSSize(width: 40, height: 30), logicalSize: NSSize(width: 20, height: 15))
        // margin = 10% of the shorter side (30) = 3 -> clamped to minimum 10px.
        let out = BackgroundRenderer.render(image: base, preset: .graphite)
        let px = try XCTUnwrap(out.pixelSize)
        XCTAssertEqual(px, NSSize(width: 60, height: 50))
        XCTAssertEqual(out.size.width, 30, accuracy: 0.001)
        XCTAssertEqual(out.size.height, 25, accuracy: 0.001)
    }

    func testEveryEnabledPresetProducesUniqueOutput() throws {
        let base = makeImage(color: NSColor(srgbRed: 0.85, green: 0.9, blue: 0.95, alpha: 1),
                             size: NSSize(width: 60, height: 45))
        var outputs: Set<Data> = []
        for preset in BackdropPreset.allCases where preset.isEnabled {
            let out = BackgroundRenderer.render(image: base, preset: preset)
            let data = try XCTUnwrap(out.pngData(), "\(preset.rawValue) failed to encode")
            XCTAssertNotEqual(data, base.pngData(), "\(preset.rawValue) must change the output")
            let px = try XCTUnwrap(out.pixelSize)
            XCTAssertEqual(px.width, 80, "\(preset.rawValue) width") // 60 + 2 * min margin (10)
            XCTAssertEqual(px.height, 65, "\(preset.rawValue) height")
            outputs.insert(data)
        }
        XCTAssertEqual(outputs.count, BackdropPreset.allCases.filter(\.isEnabled).count,
                       "each preset should look distinct")
    }

    func testMaxDimensionDownscalesPreviewSource() throws {
        let base = makeImage(color: .white, size: NSSize(width: 400, height: 300))
        let out = BackgroundRenderer.render(image: base, preset: .mint, maxDimension: 100)
        // Source becomes 100x75; margin = max(10, 75 * 0.1) = 10 -> 120x95.
        XCTAssertEqual(try XCTUnwrap(out.pixelSize), NSSize(width: 120, height: 95))
    }

    func testPreviewImageRespectsMaxDimension() throws {
        let base = makeImage(color: .white, size: NSSize(width: 400, height: 200))
        let small = BackgroundRenderer.previewImage(from: base, maxDimension: 100)
        XCTAssertEqual(try XCTUnwrap(small.pixelSize), NSSize(width: 100, height: 50))
    }

    private func makeImage(color: NSColor, size: NSSize, logicalSize: NSSize? = nil) -> NSImage {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: Int(size.width),
            pixelsHigh: Int(size.height),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        )!
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        color.setFill()
        NSRect(origin: .zero, size: size).fill()
        NSGraphicsContext.current = previous
        return NSImage(cgImage: rep.cgImage!, size: logicalSize ?? size)
    }
}
