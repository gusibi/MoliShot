import AppKit

struct HistoryEntry: Codable {
    let id: UUID
    let filename: String
    let timestamp: Date

    func url(in directory: URL) -> URL {
        directory.appendingPathComponent(filename)
    }

    /// Original captured pixels, kept only once annotations/crop exist so the
    /// editor can keep re-rendering (and re-editing) without re-compositing
    /// onto already-flattened pixels.
    func baseURL(in directory: URL) -> URL {
        directory.appendingPathComponent("\(id.uuidString).base.png")
    }

    /// Sidecar JSON holding encoded annotations + committed crop rect.
    func sidecarURL(in directory: URL) -> URL {
        directory.appendingPathComponent("\(id.uuidString).annotations.json")
    }
}

/// Everything needed to reopen a history item in the editor with its
/// annotations and crop restored.
struct HistoryEditState {
    let baseImage: NSImage
    let annotations: [Annotation]
    let cropRect: NSRect?
}

final class HistoryStore {
    static let shared = HistoryStore()

    private let indexURL: URL
    let directory: URL
    private(set) var entries: [HistoryEntry] = []

    var onChange: (() -> Void)?
    var onEntryUpdated: ((UUID) -> Void)?

    private struct Sidecar: Codable {
        var annotationsData: Data?
        var cropRect: [CGFloat]?
    }

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = support.appendingPathComponent("MoliShot/History", isDirectory: true)
        self.indexURL = dir.appendingPathComponent("index.json")
        self.directory = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        load()
        pruneIfNeeded(saveAfterPrune: true)
    }

    /// Test-friendly initializer bound to an explicit storage directory.
    init(directory: URL) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        self.directory = directory
        self.indexURL = directory.appendingPathComponent("index.json")
        load()
        pruneIfNeeded(saveAfterPrune: true)
    }

    @discardableResult
    func store(image: NSImage) -> HistoryEntry? {
        guard let data = image.pngData() else { return nil }
        let id = UUID()
        let filename = "\(id.uuidString).png"
        let url = directory.appendingPathComponent(filename)
        do {
            try data.write(to: url, options: .atomic)
            let entry = HistoryEntry(id: id, filename: filename, timestamp: Date())
            entries.insert(entry, at: 0)
            pruneIfNeeded(saveAfterPrune: false)
            save()
            onChange?()
            return entry
        } catch {
            NSLog("History store failed: \(error)")
            return nil
        }
    }

    /// Persist the annotated render into the entry's main PNG (which is what
    /// the grid, Quick Look, drag-out and Finder reveal show) while keeping
    /// the original capture + annotation model alongside it for re-editing.
    func updateAnnotations(for entryID: UUID, renderedImage: NSImage,
                           baseImage: NSImage?, annotations: [Annotation], cropRect: NSRect?) {
        guard let entry = entries.first(where: { $0.id == entryID }) else { return }
        guard let renderedData = renderedImage.pngData() else { return }
        let baseURL = entry.baseURL(in: directory)
        if !FileManager.default.fileExists(atPath: baseURL.path) {
            guard let baseImage, let baseData = baseImage.pngData() else { return }
            do {
                try baseData.write(to: baseURL, options: .atomic)
            } catch {
                NSLog("History base store failed: \(error)")
                return
            }
        }
        let sidecar = Sidecar(
            annotationsData: AnnotationClipboard.encode(annotations),
            cropRect: cropRect.map { [$0.minX, $0.minY, $0.width, $0.height] }
        )
        do {
            let data = try JSONEncoder().encode(sidecar)
            try data.write(to: entry.sidecarURL(in: directory), options: .atomic)
        } catch {
            NSLog("History sidecar store failed: \(error)")
        }
        do {
            try renderedData.write(to: entry.url(in: directory), options: .atomic)
            onEntryUpdated?(entry.id)
        } catch {
            NSLog("History update failed: \(error)")
        }
    }

    func delete(_ entry: HistoryEntry) {
        let url = entry.url(in: directory)
        do {
            try FileManager.default.trashItem(at: url, resultingItemURL: nil)
        } catch {
            try? FileManager.default.removeItem(at: url)
        }
        try? FileManager.default.removeItem(at: entry.baseURL(in: directory))
        try? FileManager.default.removeItem(at: entry.sidecarURL(in: directory))
        entries.removeAll { $0.id == entry.id }
        save()
        onChange?()
    }

    func image(for entry: HistoryEntry) -> NSImage? {
        NSImage(contentsOf: entry.url(in: directory))
    }

    /// Load the editable original + annotations for an entry. Older entries
    /// without companions simply reopen from their main PNG as the base.
    func editState(for entry: HistoryEntry) -> HistoryEditState? {
        guard let main = image(for: entry) else { return nil }
        var base = main
        let baseURL = entry.baseURL(in: directory)
        if FileManager.default.fileExists(atPath: baseURL.path),
           let storedBase = NSImage(contentsOf: baseURL) {
            base = storedBase
        }
        var annotations: [Annotation] = []
        var cropRect: NSRect?
        if let data = try? Data(contentsOf: entry.sidecarURL(in: directory)),
           let sidecar = try? JSONDecoder().decode(Sidecar.self, from: data) {
            if let annotationsData = sidecar.annotationsData {
                annotations = AnnotationClipboard.decode(annotationsData, assigningNewIDs: false)
            }
            if let r = sidecar.cropRect, r.count == 4 {
                cropRect = NSRect(x: r[0], y: r[1], width: r[2], height: r[3])
            }
        }
        return HistoryEditState(baseImage: base, annotations: annotations, cropRect: cropRect)
    }

    func applyRetentionLimit() {
        pruneIfNeeded(saveAfterPrune: true)
        onChange?()
    }

    private func pruneIfNeeded(saveAfterPrune: Bool) {
        let max = AppSettings.historyLimit
        var didPrune = false
        while entries.count > max, let last = entries.last {
            try? FileManager.default.removeItem(at: last.url(in: directory))
            try? FileManager.default.removeItem(at: last.baseURL(in: directory))
            try? FileManager.default.removeItem(at: last.sidecarURL(in: directory))
            entries.removeLast()
            didPrune = true
        }
        if didPrune, saveAfterPrune {
            save()
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([HistoryEntry].self, from: data) else { return }
        entries = decoded.filter { FileManager.default.fileExists(atPath: $0.url(in: directory).path) }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: indexURL)
        }
    }
}
