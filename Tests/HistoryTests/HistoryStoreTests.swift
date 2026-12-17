import AppKit
import XCTest
@testable import MoliShot

final class HistoryStoreTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MoliShotHistoryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testStoreCreatesReadableEntry() throws {
        let store = HistoryStore(directory: directory)
        let entry = try XCTUnwrap(store.store(image: makeImage(color: .white, size: NSSize(width: 40, height: 30))))
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertNotNil(store.image(for: entry))
    }

    func testUpdateAnnotationsPersistsRenderedImageAndEditableState() throws {
        let store = HistoryStore(directory: directory)
        let base = makeImage(color: .white, size: NSSize(width: 40, height: 30))
        let entry = try XCTUnwrap(store.store(image: base))

        let annotations: [Annotation] = [
            RectAnnotation(start: NSPoint(x: 4, y: 4), end: NSPoint(x: 30, y: 22),
                           style: AnnotationStyle(color: .red, strokeWidth: 3))
        ]
        let crop = CGRect(x: 2, y: 2, width: 36, height: 26)
        let rendered = AnnotationRenderer.render(annotations: annotations, cropRect: crop, baseImage: base)

        store.updateAnnotations(for: entry.id, renderedImage: rendered, baseImage: base,
                                annotations: annotations, cropRect: crop)

        let storedData = try Data(contentsOf: entry.url(in: directory))
        XCTAssertEqual(storedData, rendered.pngData(), "history main PNG should be the annotated render")
        XCTAssertTrue(FileManager.default.fileExists(atPath: entry.baseURL(in: directory).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: entry.sidecarURL(in: directory).path))

        let state = try XCTUnwrap(store.editState(for: entry))
        XCTAssertEqual(state.annotations.count, 1)
        XCTAssertEqual(state.annotations.first?.id, annotations.first?.id)
        XCTAssertEqual(state.cropRect, crop)
        XCTAssertEqual(state.baseImage.size, base.size)
        XCTAssertEqual(pixelBytes(state.baseImage), pixelBytes(base),
                       "edit state should keep the original base pixels")
    }

    func testDeleteRemovesCompanionFiles() throws {
        let store = HistoryStore(directory: directory)
        let base = makeImage(color: .white, size: NSSize(width: 20, height: 20))
        let entry = try XCTUnwrap(store.store(image: base))
        store.updateAnnotations(for: entry.id, renderedImage: base, baseImage: base, annotations: [], cropRect: nil)

        store.delete(entry)
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: entry.baseURL(in: directory).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: entry.sidecarURL(in: directory).path))
    }

    func testRetentionPruneRemovesCompanionFiles() throws {
        let previousLimit = UserDefaults.standard.object(forKey: "historyLimit")
        AppSettings.historyLimit = 1
        defer {
            if let previousLimit {
                UserDefaults.standard.set(previousLimit, forKey: "historyLimit")
            } else {
                UserDefaults.standard.removeObject(forKey: "historyLimit")
            }
        }

        let store = HistoryStore(directory: directory)
        let base = makeImage(color: .white, size: NSSize(width: 20, height: 20))
        let first = try XCTUnwrap(store.store(image: base))
        store.updateAnnotations(for: first.id, renderedImage: base, baseImage: base, annotations: [], cropRect: nil)

        XCTAssertNotNil(store.store(image: base))
        XCTAssertEqual(store.entries.count, 1)
        XCTAssertNil(store.entries.first { $0.id == first.id })
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.baseURL(in: directory).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.sidecarURL(in: directory).path))
    }

    func testEditorFlushesAnnotationsIntoHistoryOnClose() throws {
        _ = NSApplication.shared
        let store = HistoryStore(directory: directory)
        let base = makeImage(color: .white, size: NSSize(width: 240, height: 160))
        let entry = try XCTUnwrap(store.store(image: base))
        let controller = EditorWindowController(
            image: base, title: "History integration",
            historyEntryID: entry.id, historyStore: store,
            onAddToShelf: { _ in }, onClose: { _ in }
        )
        controller.showWindow(nil)
        defer { controller.close() }
        let window = try XCTUnwrap(controller.window)
        let canvas = try XCTUnwrap(descendants(try XCTUnwrap(window.contentView)).compactMap { $0 as? EditorView }.first)
        canvas.currentTool = .rectangle
        canvas.strokeColor = .red
        func event(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type, location: canvas.convert(point, to: nil), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil,
                eventNumber: 0, clickCount: 1, pressure: 1
            ))
        }
        canvas.mouseDown(with: try event(.leftMouseDown, NSPoint(x: 10, y: 10)))
        canvas.mouseDragged(with: try event(.leftMouseDragged, NSPoint(x: 100, y: 70)))
        canvas.mouseUp(with: try event(.leftMouseUp, NSPoint(x: 100, y: 70)))
        XCTAssertEqual(canvas.annotations.count, 1)

        controller.close()

        let stored = try XCTUnwrap(store.image(for: entry))
        XCTAssertNotEqual(stored.pngData(), base.pngData(), "closing must flush the annotated render")
        let state = try XCTUnwrap(store.editState(for: entry))
        XCTAssertEqual(state.annotations.count, 1)
        XCTAssertEqual(state.baseImage.size, base.size)

        // Reopening from history restores the editable annotations.
        let reopened = EditorWindowController(
            image: state.baseImage, title: "History reopen",
            historyEntryID: entry.id, historyStore: store,
            restoredAnnotations: state.annotations, restoredCropRect: state.cropRect,
            onAddToShelf: { _ in }, onClose: { _ in }
        )
        reopened.showWindow(nil)
        defer { reopened.close() }
        let reopenedCanvas = try XCTUnwrap(
            descendants(try XCTUnwrap(reopened.window?.contentView)).compactMap { $0 as? EditorView }.first
        )
        XCTAssertEqual(reopenedCanvas.annotations.count, 1)
    }

    private func descendants(_ view: NSView) -> [NSView] {
        [view] + view.subviews.flatMap(descendants)
    }

    private func pixelBytes(_ image: NSImage) -> [UInt8] {
        guard let cg = image.cgImageRef else { return [] }
        var bytes = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: &bytes,
            width: cg.width,
            height: cg.height,
            bitsPerComponent: 8,
            bytesPerRow: cg.width * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return [] }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return bytes
    }

    private func makeImage(color: NSColor, size: NSSize) -> NSImage {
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
        return NSImage(cgImage: rep.cgImage!, size: size)
    }
}
