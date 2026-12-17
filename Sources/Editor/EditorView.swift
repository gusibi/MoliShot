import AppKit

protocol EditorViewDelegate: AnyObject {
    func editorViewDidChangeSelection(_ view: EditorView)
    func editorViewDidChangeContent(_ view: EditorView)
    func editorViewDidChangeTool(_ view: EditorView)
}

enum EditorUndoResult {
    case cancelledTextEditing
    case cancelledPendingInteraction
    case undid
    case redid
    case nothingToUndo
    case nothingToRedo
}

/// Snapshot of editor state for undo/redo. `selectedID` tracks selection
/// across snapshots by identity (stable UUID) rather than index, so undo can
/// re-resolve the selected annotation if it still exists. `numberCounter`
/// is included so undoing a number annotation creation restores the counter.
struct EditorState {
    var annotations: [Annotation]
    var cropRect: NSRect?
    var selectedID: UUID?
    var numberCounter: Int
}

final class EditorView: NSView {

    weak var delegate: EditorViewDelegate?

    var baseImage: NSImage {
        didSet {
            // A new base image invalidates all cached blur/pixelate renders
            // (they sample pixels from the old image).
            RegionEffectDrawing.invalidateAll()
            needsDisplay = true
        }
    }

    var currentTool: AnnotationTool = .select {
        didSet {
            updateCursor()
            delegate?.editorViewDidChangeTool(self)
        }
    }
    var strokeColor: NSColor = .systemRed
    var strokeWidth: CGFloat = 3
    var fontSize: CGFloat = 20

    private(set) var annotations: [Annotation] = []
    private(set) var selected: Annotation?

    private var inProgress: Annotation?
    private var dragStart: NSPoint?
    private var lastPoint: NSPoint?
    private var numberCounter: Int = 1
    private var didDragMove = false
    private var pendingTextCreation = false
    private var styleCoalesceID: UUID?
    private var editingAnnotationID: UUID?
    private var editingOriginalAnnotation: TextAnnotation?
    private var editingTopAnchorY: CGFloat = 0
    private var editingAppliedMaxWidth: CGFloat?

    var isEditingText: Bool { editingTextView != nil }
    var hasClearableContent: Bool { !annotations.isEmpty || cropRect != nil }

    private var resizeHandle: ResizeHandle?
    private var resizeOriginalBounds: CGRect = .zero
    private var resizeStarted = false

    /// Crop editing modal. When true, mouse events draw/adjust `cropRect`;
    /// draw renders a dim mask outside it. When false with `cropRect` set, the
    /// canvas shows the committed (non-destructive) cropped view.
    private(set) var cropMode = false
    private var cropAdjust = CropAdjust.none
    private var cropDragStart: CGPoint?

    /// Which part of the crop rect a drag is adjusting.
    private enum CropAdjust {
        case none, move, drawing
        case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left
    }

    private var cropRect: NSRect?

    private var history = HistoryStack<EditorState>()

    init(image: NSImage, annotations: [Annotation] = [], cropRect: NSRect? = nil) {
        self.baseImage = image
        self.annotations = annotations
        self.cropRect = cropRect
        let restoredMax = annotations.compactMap { ($0 as? NumberAnnotation)?.number }.max() ?? 0
        self.numberCounter = restoredMax + 1
        let frameSize = cropRect?.size ?? image.size
        super.init(frame: NSRect(origin: .zero, size: frameSize))
        wantsLayer = true
        history.push(snapshot())  // baseline state
    }

    /// Committed crop rect (nil while none is applied or while the crop modal
    /// is still in progress). Used by the history persistence bridge.
    var committedCropRect: NSRect? {
        cropMode ? nil : cropRect
    }

    // MARK: - History

    private func snapshot() -> EditorState {
        EditorState(annotations: annotations, cropRect: cropRect,
                    selectedID: selected?.id, numberCounter: numberCounter)
    }

    private func restore(_ state: EditorState) {
        annotations = state.annotations
        cropRect = state.cropRect
        cropMode = false
        numberCounter = state.numberCounter
        if let id = state.selectedID, let ann = annotations.first(where: { $0.id == id }) {
            selected = ann
        } else {
            selected = nil
        }
        syncFrameToCrop()
        delegate?.editorViewDidChangeContent(self)
        delegate?.editorViewDidChangeSelection(self)
        updateCursor()
        needsDisplay = true
    }

    /// Checkpoint the current state after an atomic operation.
    private func commitHistory() {
        history.push(snapshot())
        styleCoalesceID = nil
    }

    /// Checkpoint a style change, coalescing consecutive changes to the same
    /// annotation (e.g. a continuous slider drag) into a single undo step.
    private func commitStyleChange(_ id: UUID) {
        if styleCoalesceID == id {
            history.replaceCurrent(snapshot())
        } else {
            history.push(snapshot())
            styleCoalesceID = id
        }
    }

    private func writeBack(_ ann: Annotation) {
        if let idx = annotations.firstIndex(where: { $0.id == ann.id }) {
            annotations[idx] = ann
        }
        if selected?.id == ann.id {
            selected = ann
        }
    }

    // MARK: - Style editing (applies to selection, else defaults)

    func setStrokeColor(_ color: NSColor) {
        strokeColor = color
        applyStyleToSelected { $0.color = color }
    }

    func setStrokeWidth(_ width: CGFloat) {
        strokeWidth = width
        applyStyleToSelected { $0.strokeWidth = width }
    }

    func setFontSize(_ size: CGFloat) {
        fontSize = size
        applyStyleToSelected { $0.fontSize = size }
    }

    func setOpacity(_ opacity: CGFloat) {
        applyStyleToSelected { $0.opacity = max(0, min(1, opacity)) }
    }

    // MARK: - Fill colour (rect / ellipse / highlight)

    var selectedSupportsFill: Bool {
        selected is RectAnnotation || selected is EllipseAnnotation || selected is HighlightAnnotation
    }

    var effectiveFillColor: NSColor? {
        selectedSupportsFill ? selected?.style.fillColor : nil
    }

    func setFillColor(_ color: NSColor?) {
        applyStyleToSelected { $0.fillColor = color?.usingColorSpace(.sRGB) }
    }

    /// Toggle fill on/off. When turning on with no current fill, default to
    /// the stroke colour at 50% alpha.
    func setFillEnabled(_ enabled: Bool) {
        applyStyleToSelected {
            if enabled {
                $0.fillColor = $0.fillColor ?? $0.color.withAlphaComponent(0.5)
            } else {
                $0.fillColor = nil
            }
        }
    }

    // MARK: - Per-type effect params (blur radius / pixelate size)

    var selectedIsBlur: Bool { selected is BlurAnnotation }
    var selectedIsPixelate: Bool { selected is PixelateAnnotation }

    var selectedEffectValue: CGFloat {
        if let b = selected as? BlurAnnotation { return b.radius }
        if let p = selected as? PixelateAnnotation { return p.pixelSize }
        return 0
    }

    func setBlurRadius(_ r: CGFloat) {
        guard var b = selected as? BlurAnnotation else { return }
        b.radius = max(0, r)
        writeBack(b)
        commitStyleChange(b.id)
        delegate?.editorViewDidChangeContent(self)
        needsDisplay = true
    }

    func setPixelSize(_ s: CGFloat) {
        guard var p = selected as? PixelateAnnotation else { return }
        p.pixelSize = max(2, s)
        writeBack(p)
        commitStyleChange(p.id)
        delegate?.editorViewDidChangeContent(self)
        needsDisplay = true
    }

    private func applyStyleToSelected(_ mutate: (inout AnnotationStyle) -> Void) {
        guard var sel = selected else { return }
        var st = sel.style
        mutate(&st)
        sel.style = st
        writeBack(sel)
        if let textAnn = sel as? TextAnnotation, editingAnnotationID == textAnn.id {
            syncEditingTextViewStyle(textAnn.style)
        } else {
            commitStyleChange(sel.id)
        }
        delegate?.editorViewDidChangeContent(self)
        needsDisplay = true
    }

    /// Whether the selection is a text annotation (font size has visible effect).
    var selectedIsText: Bool { selected is TextAnnotation }

    var hasSelection: Bool { selected != nil }

    /// Current effective style for the controls: the selected annotation's
    /// style, or the default style for new annotations when nothing is selected.
    var effectiveStyle: AnnotationStyle {
        if let sel = selected { return sel.style }
        return AnnotationStyle(color: strokeColor, strokeWidth: strokeWidth, fontSize: fontSize)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        if cropMode {
            drawCropModal(ctx)
            return
        }

        // Committed crop: translate so the crop rect's origin maps to (0,0);
        // the view's (shrunk) bounds clips the rest.
        if let crop = cropRect {
            ctx.saveGState()
            ctx.translateBy(x: -crop.origin.x, y: -crop.origin.y)
            baseImage.draw(in: NSRect(origin: .zero, size: baseImage.size),
                           from: .zero, operation: .copy, fraction: 1)
            drawAnnotations(in: ctx)
            drawSelectionOverlay(in: ctx)
            ctx.restoreGState()
            return
        }

        // Full image (no crop).
        baseImage.draw(in: bounds, from: .zero, operation: .copy, fraction: 1)
        drawAnnotations(in: ctx)
        drawSelectionOverlay(in: ctx)
    }

    /// Draw committed + in-progress annotations, each with its own opacity.
    private func drawAnnotations(in ctx: CGContext) {
        for ann in annotations {
            if ann.id == editingAnnotationID { continue }
            ctx.saveGState()
            ctx.setAlpha(ann.style.opacity)
            ann.draw(in: ctx, base: baseImage)
            ctx.restoreGState()
        }
        if let ip = inProgress {
            ctx.saveGState()
            ctx.setAlpha(ip.style.opacity)
            ip.draw(in: ctx, base: baseImage)
            ctx.restoreGState()
        }
    }

    private func drawSelectionOverlay(in ctx: CGContext) {
        guard editingAnnotationID == nil, let sel = selected else { return }
        let pad: CGFloat = 4 / viewScale
        let box = sel.bounds.insetBy(dx: -pad, dy: -pad)
        ctx.setStrokeColor(NSColor.systemBlue.cgColor)
        ctx.setLineDash(phase: 0, lengths: [4, 3])
        ctx.setLineWidth(1)
        ctx.stroke(box)
        ctx.setLineDash(phase: 0, lengths: [])
        drawHandles(for: sel, in: ctx)
    }

    private func drawCropModal(_ ctx: CGContext) {
        baseImage.draw(in: bounds, from: .zero, operation: .copy, fraction: 1)
        for ann in annotations { ann.draw(in: ctx, base: baseImage) }

        if let crop = cropRect {
            // Dim everything outside the crop rect.
            let b = bounds
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.45).cgColor)
            ctx.fill([
                CGRect(x: b.minX, y: b.minY, width: b.width, height: max(0, crop.minY - b.minY)),
                CGRect(x: b.minX, y: crop.maxY, width: b.width, height: max(0, b.maxY - crop.maxY)),
                CGRect(x: b.minX, y: crop.minY, width: max(0, crop.minX - b.minX), height: crop.height),
                CGRect(x: crop.maxX, y: crop.minY, width: max(0, b.maxX - crop.maxX), height: crop.height),
            ])
            // Crop border + handles.
            ctx.setStrokeColor(NSColor.systemYellow.cgColor)
            ctx.setLineWidth(2)
            ctx.stroke(crop)
            let r: CGFloat = 4
            ctx.setFillColor(NSColor.white.cgColor)
            ctx.setStrokeColor(NSColor.systemYellow.cgColor)
            ctx.setLineWidth(1.5)
            for hp in cropHandlePoints(crop) {
                let rect = CGRect(x: hp.x - r, y: hp.y - r, width: r * 2, height: r * 2)
                ctx.fillEllipse(in: rect)
                ctx.strokeEllipse(in: rect)
            }
        }
    }

    private func cropHandlePoints(_ c: CGRect) -> [CGPoint] {
        [
            CGPoint(x: c.minX, y: c.minY), CGPoint(x: c.midX, y: c.minY), CGPoint(x: c.maxX, y: c.minY),
            CGPoint(x: c.maxX, y: c.midY), CGPoint(x: c.maxX, y: c.maxY), CGPoint(x: c.midX, y: c.maxY),
            CGPoint(x: c.minX, y: c.maxY), CGPoint(x: c.minX, y: c.midY),
        ]
    }

    // MARK: - Mouse

    override func mouseDown(with event: NSEvent) {
        commitActiveTextEditing()
        // Claim first responder so Return/Esc/Delete reach this view; AppKit
        // does not do this automatically for plain NSViews.
        if window?.firstResponder !== self {
            window?.makeFirstResponder(self)
        }
        let p = convert(event.locationInWindow, from: nil)
        dragStart = p
        lastPoint = p

        if cropMode {
            cropMouseDown(at: p)
            return
        }

        let bp = basePoint(from: p)

        switch currentTool {
        case .select:
            // Double-click on a text annotation always enters text editing —
            // check this BEFORE resize handles so the 8pt handles around a short
            // text box never hijack the second click.
            if event.clickCount >= 2,
               let id = AnnotationHitTester.hitTest(point: bp, annotations: annotations, toleranceScale: viewScale),
               let text = annotations.first(where: { $0.id == id }) as? TextAnnotation {
                selected = text
                delegate?.editorViewDidChangeSelection(self)
                beginEditingText(text)
                needsDisplay = true
                return
            }
            if let sel = selected, let h = sel.handle(at: bp, toleranceScale: viewScale) {
                resizeHandle = h
                resizeOriginalBounds = sel.bounds
                resizeStarted = false
                return
            }
            if let id = AnnotationHitTester.hitTest(point: bp, annotations: annotations, toleranceScale: viewScale) {
                selected = annotations.first { $0.id == id }
            } else {
                selected = nil
            }
            delegate?.editorViewDidChangeSelection(self)
            updateCursor()
            needsDisplay = true
        case .arrow, .rectangle, .ellipse, .line, .highlight, .blur, .pixelate:
            inProgress = makeShape(start: bp, end: bp)
        case .pen:
            let pen = PenAnnotation(points: [bp], style: defaultStyle())
            inProgress = pen
        case .text:
            // Clicking an existing text annotation while in Text tool edits it
            // directly instead of stacking a new empty annotation on top.
            if let id = AnnotationHitTester.hitTest(point: bp, annotations: annotations, toleranceScale: viewScale),
               let existing = annotations.first(where: { $0.id == id }) as? TextAnnotation {
                selected = existing
                delegate?.editorViewDidChangeSelection(self)
                beginEditingText(existing, isNew: false)
                needsDisplay = true
                return
            }
            let clampedOrigin = clampedNewTextOrigin(for: bp, fontSize: fontSize)
            let t = TextAnnotation(origin: clampedOrigin, text: "", style: defaultStyle())
            annotations.append(t)
            selected = t
            pendingTextCreation = true
            delegate?.editorViewDidChangeSelection(self)
            beginEditingText(t, isNew: true)
            delegate?.editorViewDidChangeContent(self)
            needsDisplay = true
        case .number:
            let n = NumberAnnotation(center: bp, number: numberCounter, style: defaultStyle())
            numberCounter += 1
            annotations.append(n)
            selected = n
            commitHistory()
            delegate?.editorViewDidChangeSelection(self)
            delegate?.editorViewDidChangeContent(self)
            currentTool = .select
            needsDisplay = true
        case .crop:
            break  // crop is a modal, not a tool; handled via cropMode
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        defer { lastPoint = p }

        if cropMode {
            cropMouseDragged(at: p)
            return
        }

        let bp = basePoint(from: p)

        if currentTool == .select, let handle = resizeHandle, let sel = selected {
            let resized = applyResize(to: sel, handle: handle, to: bp)
            writeBack(resized)
            if !resizeStarted {
                history.push(snapshot())
                resizeStarted = true
            } else {
                history.replaceCurrent(snapshot())
            }
            delegate?.editorViewDidChangeContent(self)
            needsDisplay = true
            return
        }

        if currentTool == .select, var sel = selected, let last = lastPoint {
            let lastBP = basePoint(from: last)
            sel.move(by: NSSize(width: bp.x - lastBP.x, height: bp.y - lastBP.y))
            selected = sel
            if let idx = annotations.firstIndex(where: { $0.id == sel.id }) {
                annotations[idx] = sel
            }
            didDragMove = true
            delegate?.editorViewDidChangeContent(self)
            needsDisplay = true
            return
        }

        switch currentTool {
        case .pen:
            if var pen = inProgress as? PenAnnotation {
                pen.points.append(bp)
                inProgress = pen
                needsDisplay = true
            }
        case .arrow, .rectangle, .ellipse, .line, .highlight, .blur, .pixelate:
            if var shape = inProgress as? any BoundedShapeAnnotation {
                let target = event.modifierFlags.contains(.shift)
                    ? constrainedEndPoint(from: shape.start, to: bp, for: currentTool)
                    : bp
                shape.end = target
                inProgress = shape
                needsDisplay = true
            }
        default: break
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            dragStart = nil
            lastPoint = nil
        }

        if cropMode {
            cropMouseUp()
            return
        }

        if resizeHandle != nil {
            resizeHandle = nil
            resizeStarted = false
            // A click without drag made no history entry and changed nothing;
            // a drag already coalesced its final state into the current snapshot.
            needsDisplay = true
            return
        }

        if let ip = inProgress {
            var committedShape: Annotation?
            if let shape = ip as? any BoundedShapeAnnotation {
                let isLinear = shape is LineAnnotation || shape is ArrowAnnotation
                let isValid = isLinear
                    ? hypot(shape.end.x - shape.start.x, shape.end.y - shape.start.y) > 2
                    : (shape.bounds.width > 2 && shape.bounds.height > 2)
                if isValid {
                    annotations.append(shape)
                    committedShape = shape
                    selected = shape
                    commitHistory()
                }
            } else if let pen = ip as? PenAnnotation, pen.points.count > 1 {
                annotations.append(pen)
                committedShape = pen
                commitHistory()
            }
            inProgress = nil
            if committedShape != nil {
                delegate?.editorViewDidChangeSelection(self)
            }
            delegate?.editorViewDidChangeContent(self)
            if currentTool != .select && currentTool != .pen {
                currentTool = .select
            }
        }

        if didDragMove {
            commitHistory()
            didDragMove = false
        }
        needsDisplay = true
    }

    override func keyDown(with event: NSEvent) {
        if cropMode {
            if event.keyCode == 36 { applyCropModal(); return }   // Return → apply
            if event.keyCode == 53 { cancelCropMode(); return }   // Esc → cancel
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 51 || event.keyCode == 117 { // delete / forward delete
            deleteSelection()
        } else if event.keyCode == 53 { // esc
            cancelCurrentInteraction()
        } else if event.keyCode == 36 || event.keyCode == 76 { // return / enter
            if !editSelectedTextIfApplicable() {
                super.keyDown(with: event)
            }
        } else if handleArrowNudge(event) {
            return
        } else {
            super.keyDown(with: event)
        }
    }

    @discardableResult
    func editSelectedTextIfApplicable() -> Bool {
        guard !cropMode, editingTextView == nil, let text = selected as? TextAnnotation else { return false }
        beginEditingText(text, isNew: false)
        return true
    }

    @discardableResult
    func nudgeSelection(dx: CGFloat, dy: CGFloat) -> Bool {
        guard !cropMode, editingTextView == nil, var sel = selected else { return false }
        sel.move(by: NSSize(width: dx, height: dy))
        writeBack(sel)
        commitStyleChange(sel.id)
        delegate?.editorViewDidChangeContent(self)
        needsDisplay = true
        return true
    }

    private func handleArrowNudge(_ event: NSEvent) -> Bool {
        guard !cropMode, editingTextView == nil, selected != nil else { return false }
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 123: return nudgeSelection(dx: -step, dy: 0) // left
        case 124: return nudgeSelection(dx: step, dy: 0)  // right
        case 125: return nudgeSelection(dx: 0, dy: -step) // down (y-up)
        case 126: return nudgeSelection(dx: 0, dy: step)  // up (y-up)
        default: return false
        }
    }

    private func constrainedEndPoint(from start: NSPoint, to end: NSPoint, for tool: AnnotationTool) -> NSPoint {
        let dx = end.x - start.x
        let dy = end.y - start.y
        switch tool {
        case .line, .arrow:
            let len = hypot(dx, dy)
            guard len > 0 else { return end }
            let step = CGFloat.pi / 4
            let snapped = (atan2(dy, dx) / step).rounded() * step
            return NSPoint(x: start.x + cos(snapped) * len, y: start.y + sin(snapped) * len)
        case .rectangle, .ellipse:
            let side = max(abs(dx), abs(dy))
            return NSPoint(x: start.x + (dx >= 0 ? side : -side),
                           y: start.y + (dy >= 0 ? side : -side))
        default:
            return end
        }
    }

    /// Delete the selected annotation. Shared by keyDown and the Edit menu.
    @discardableResult
    func deleteSelection() -> Bool {
        guard !cropMode, let sel = selected else { return false }
        annotations.removeAll { $0.id == sel.id }
        selected = nil
        commitHistory()
        delegate?.editorViewDidChangeContent(self)
        delegate?.editorViewDidChangeSelection(self)
        needsDisplay = true
        return true
    }

    private func makeShape(start: NSPoint, end: NSPoint) -> Annotation {
        let style = defaultStyle()
        switch currentTool {
        case .arrow: return ArrowAnnotation(start: start, end: end, style: style)
        case .rectangle: return RectAnnotation(start: start, end: end, style: style)
        case .ellipse: return EllipseAnnotation(start: start, end: end, style: style)
        case .line: return LineAnnotation(start: start, end: end, style: style)
        case .highlight: return HighlightAnnotation(start: start, end: end, style: style)
        case .blur: return BlurAnnotation(start: start, end: end, style: style)
        case .pixelate: return PixelateAnnotation(start: start, end: end, style: style)
        case .crop: return RectAnnotation(start: start, end: end, style: style)
        default: return RectAnnotation(start: start, end: end, style: style)
        }
    }

    private func defaultStyle() -> AnnotationStyle {
        AnnotationStyle(color: strokeColor, strokeWidth: strokeWidth, fontSize: fontSize)
    }

    // MARK: - Resize

    private func applyResize(to ann: Annotation, handle: ResizeHandle, to p: CGPoint) -> Annotation {
        switch handle {
        case .startEndpoint:
            if var b = ann as? any BoundedShapeAnnotation { b.start = p; return b }
            return ann
        case .endEndpoint:
            if var b = ann as? any BoundedShapeAnnotation { b.end = p; return b }
            return ann
        default:
            let newBounds = resizedBounds(from: resizeOriginalBounds, handle: handle, to: p)
            return ann.resized(to: newBounds)
        }
    }

    /// Compute the new bbox by moving the dragged handle's edge(s) to `p`,
    /// anchoring the opposite side. Prevents inversion and enforces a 1pt min.
    private func resizedBounds(from original: CGRect, handle: ResizeHandle, to p: CGPoint) -> CGRect {
        var minX = original.minX, maxX = original.maxX, minY = original.minY, maxY = original.maxY
        switch handle {
        case .topLeft, .top, .topRight: maxY = p.y
        case .bottomLeft, .bottom, .bottomRight: minY = p.y
        default: break
        }
        switch handle {
        case .topLeft, .left, .bottomLeft: minX = p.x
        case .topRight, .right, .bottomRight: maxX = p.x
        default: break
        }
        if minX > maxX { Swift.swap(&minX, &maxX) }
        if minY > maxY { Swift.swap(&minY, &maxY) }
        let minSize: CGFloat = 1
        if maxX - minX < minSize { maxX = minX + minSize }
        if maxY - minY < minSize { maxY = minY + minSize }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func drawHandles(for ann: Annotation, in ctx: CGContext) {
        let r: CGFloat = 4 / viewScale
        ctx.setFillColor(NSColor.white.cgColor)
        ctx.setStrokeColor(NSColor.systemBlue.cgColor)
        ctx.setLineWidth(1.5)
        for (_, hp) in ann.handlePoints {
            let rect = CGRect(x: hp.x - r, y: hp.y - r, width: r * 2, height: r * 2)
            ctx.fillEllipse(in: rect)
            ctx.strokeEllipse(in: rect)
        }
    }

    // MARK: - Crop (non-destructive modal)

    /// Size the canvas should occupy: full image while editing crop or when no
    /// crop is committed; the crop rect size once a crop is committed.
    var effectiveSize: NSSize {
        cropMode || cropRect == nil ? baseImage.size : cropRect!.size
    }

    /// Offset from view coordinates to base-image coordinates. Non-zero only
    /// when a crop is committed (the view is shrunk to the crop and translated).
    private var cropOrigin: CGPoint {
        (cropMode || cropRect == nil) ? .zero : cropRect!.origin
    }

    /// Map a view-space point (from mouse events) to base-image coordinates.
    private func basePoint(from viewPoint: NSPoint) -> NSPoint {
        let o = cropOrigin
        return NSPoint(x: viewPoint.x + o.x, y: viewPoint.y + o.y)
    }

    /// Map a base-image point to view coordinates (accounts for committed crop).
    private func viewPoint(from basePoint: NSPoint) -> NSPoint {
        let o = cropOrigin
        return NSPoint(x: basePoint.x - o.x, y: basePoint.y - o.y)
    }

    /// Visible canvas rect in base-image coordinates.
    private var visibleCanvasBaseRect: NSRect {
        NSRect(origin: cropOrigin, size: effectiveSize)
    }

    private func syncFrameToCrop() {
        let newSize = effectiveSize
        if !frame.size.equalTo(newSize) {
            frame = NSRect(origin: .zero, size: newSize)
            invalidateIntrinsicContentSize()
        }
    }

    func enterCropMode() {
        commitActiveTextEditing()
        selected = nil
        currentTool = .select
        cropMode = true
        cropRect = nil
        syncFrameToCrop()
        updateCursor()
        delegate?.editorViewDidChangeContent(self)
        delegate?.editorViewDidChangeTool(self)
        needsDisplay = true
    }

    /// Apply the in-progress crop: commit cropRect, exit modal. No-op if no
    /// valid rect was drawn.
    @discardableResult
    func applyCropModal() -> Bool {
        guard cropMode else { return false }
        guard let r = cropRect, r.width > 5, r.height > 5 else {
            cropRect = nil
            cropMode = false
            syncFrameToCrop()
            updateCursor()
            delegate?.editorViewDidChangeTool(self)
            needsDisplay = true
            return false
        }
        // Normalize (origin at min corner).
        cropRect = r
        cropMode = false
        cropAdjust = .none
        cropDragStart = nil
        commitHistory()
        syncFrameToCrop()
        updateCursor()
        delegate?.editorViewDidChangeContent(self)
        delegate?.editorViewDidChangeTool(self)
        needsDisplay = true
        return true
    }

    func cancelCropMode() {
        guard cropMode else { return }
        cropMode = false
        cropRect = nil
        cropAdjust = .none
        cropDragStart = nil
        syncFrameToCrop()
        updateCursor()
        delegate?.editorViewDidChangeTool(self)
        needsDisplay = true
    }

    // MARK: - Crop modal mouse handling

    private func cropMouseDown(at p: CGPoint) {
        cropDragStart = p
        if let crop = cropRect {
            if let h = cropHandle(at: p, in: crop) {
                cropAdjust = h
            } else if crop.contains(p) {
                cropAdjust = .move
            } else {
                // Start a new crop rect from scratch.
                cropRect = rectFrom(a: p, b: p)
                cropAdjust = .drawing
            }
        } else {
            cropRect = rectFrom(a: p, b: p)
            cropAdjust = .drawing
        }
        needsDisplay = true
    }

    private func cropMouseDragged(at p: CGPoint) {
        guard var crop = cropRect, let start = cropDragStart else { return }
        switch cropAdjust {
        case .drawing:
            crop = rectFrom(a: start, b: p)
        case .move:
            crop.origin.x += p.x - start.x
            crop.origin.y += p.y - start.y
            cropDragStart = p
        case .none:
            return
        case .topLeft, .top, .topRight, .right, .bottomRight, .bottom, .bottomLeft, .left:
            crop = adjustCrop(crop, handle: cropAdjust, to: p)
        }
        cropRect = crop
        needsDisplay = true
    }

    private func cropMouseUp() {
        cropAdjust = .none
        cropDragStart = nil
        // Discard a too-small crop rect drawn by accident.
        if let c = cropRect, c.width < 5 || c.height < 5 {
            cropRect = nil
        }
        needsDisplay = true
    }

    private func cropHandle(at p: CGPoint, in c: CGRect) -> CropAdjust? {
        let tol: CGFloat = 8
        let nearL = abs(p.x - c.minX) <= tol
        let nearR = abs(p.x - c.maxX) <= tol
        let nearB = abs(p.y - c.minY) <= tol
        let nearT = abs(p.y - c.maxY) <= tol
        if nearL && nearT { return .topLeft }
        if nearR && nearT { return .topRight }
        if nearR && nearB { return .bottomRight }
        if nearL && nearB { return .bottomLeft }
        if nearT { return .top }
        if nearR { return .right }
        if nearB { return .bottom }
        if nearL { return .left }
        return nil
    }

    private func adjustCrop(_ c: CGRect, handle: CropAdjust, to p: CGPoint) -> CGRect {
        var minX = c.minX, maxX = c.maxX, minY = c.minY, maxY = c.maxY
        switch handle {
        case .topLeft, .top, .topRight: maxY = p.y
        case .bottomLeft, .bottom, .bottomRight: minY = p.y
        default: break
        }
        switch handle {
        case .topLeft, .left, .bottomLeft: minX = p.x
        case .topRight, .right, .bottomRight: maxX = p.x
        default: break
        }
        if minX > maxX { Swift.swap(&minX, &maxX) }
        if minY > maxY { Swift.swap(&minY, &maxY) }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private func rectFrom(a: CGPoint, b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y),
               width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// Display magnification of the enclosing scroll view. Hit tolerances and
    /// handle sizes are specified in screen points, so callers divide world
    /// geometry by this to keep a constant on-screen feel at any zoom.
    private var viewScale: CGFloat {
        max(enclosingScrollView?.magnification ?? 1, 0.01)
    }

    private func updateCursor() {
        // Cursor rects (resetCursorRects) own the cursor; just re-resolve them.
        window?.invalidateCursorRects(for: self)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if cropMode {
            addCursorRect(bounds, cursor: .crosshair)
            return
        }
        switch currentTool {
        case .select:
            break // selection-aware rects below
        case .text:
            addCursorRect(bounds, cursor: .iBeam)
            return
        default:
            addCursorRect(bounds, cursor: .crosshair)
            return
        }
        addCursorRect(bounds, cursor: .arrow)
        guard let sel = selected else { return }
        addCursorRect(sel.bounds, cursor: .openHand)
        let s = viewScale
        for (handle, hp) in sel.handlePoints {
            let rect = NSRect(x: hp.x - 8 / s, y: hp.y - 8 / s,
                              width: 16 / s, height: 16 / s)
            addCursorRect(rect, cursor: cursorForHandle(handle))
        }
    }

    private func cursorForHandle(_ handle: ResizeHandle) -> NSCursor {
        switch handle {
        case .left, .right: return .resizeLeftRight
        case .top, .bottom: return .resizeUpDown
        case .startEndpoint, .endEndpoint: return .crosshair
        default: return .crosshair // corners: no reliable diagonal cursor pre-macOS 15
        }
    }

    // MARK: - Public actions

    @discardableResult
    func undo() -> EditorUndoResult {
        if editingTextView != nil {
            cancelCurrentInteraction()
            return .cancelledTextEditing
        }
        if inProgress != nil {
            cancelCurrentInteraction()
            return .cancelledPendingInteraction
        }
        guard let prev = history.undo() else { return .nothingToUndo }
        restore(prev)
        currentTool = .select
        return .undid
    }

    @discardableResult
    func redo() -> EditorUndoResult {
        if editingTextView != nil { return .nothingToRedo }
        guard let next = history.redo() else { return .nothingToRedo }
        restore(next)
        return .redid
    }

    var canUndo: Bool { history.canUndo || editingTextView != nil || inProgress != nil }
    var canRedo: Bool { history.canRedo }

    // MARK: - Z-order

    /// Annotations are drawn in array order, so the last element is on top.
    /// Reordering the array changes stacking. Each op pushes history.
    @discardableResult
    func bringForward() -> Bool { reorder(delta: 1) }

    @discardableResult
    func sendBackward() -> Bool { reorder(delta: -1) }

    @discardableResult
    func bringToFront() -> Bool { reorder(toFront: true) }

    @discardableResult
    func sendToBack() -> Bool { reorder(toFront: false) }

    @discardableResult
    private func reorder(delta: Int) -> Bool {
        guard let sel = selected, let idx = annotations.firstIndex(where: { $0.id == sel.id }) else { return false }
        let target = idx + delta
        guard target >= 0, target < annotations.count else { return false }
        annotations.swapAt(idx, target)
        commitHistory()
        delegate?.editorViewDidChangeContent(self)
        needsDisplay = true
        return true
    }

    @discardableResult
    private func reorder(toFront: Bool) -> Bool {
        guard let sel = selected, let idx = annotations.firstIndex(where: { $0.id == sel.id }) else { return false }
        let ann = annotations.remove(at: idx)
        if toFront { annotations.append(ann) } else { annotations.insert(ann, at: 0) }
        commitHistory()
        delegate?.editorViewDidChangeContent(self)
        needsDisplay = true
        return true
    }

    // MARK: - Copy / Paste / Duplicate (#17)

    /// Offset applied to pasted/duplicated annotations so they don't overlap
    /// the original exactly.
    private static let pasteOffset: CGFloat = 10

    @discardableResult
    func copySelection() -> Bool {
        guard let sel = selected else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        if let blob = AnnotationClipboard.encode([sel]) {
            pb.setData(blob, forType: NSPasteboard.PasteboardType(AnnotationClipboard.uti))
        }
        // PNG fallback so other apps receive an image of the annotation region.
        if let png = renderFinalImage().pngData() {
            pb.setData(png, forType: .png)
        }
        return true
    }

    @discardableResult
    func paste() -> Bool {
        let pb = NSPasteboard.general
        let utiType = NSPasteboard.PasteboardType(AnnotationClipboard.uti)
        if let data = pb.data(forType: utiType) {
            var decoded = AnnotationClipboard.decode(data)
            if !decoded.isEmpty {
                let delta = Self.pasteOffset
                for i in decoded.indices { decoded[i].move(by: NSSize(width: delta, height: delta)) }
                annotations.append(contentsOf: decoded)
                selected = decoded.last
                commitHistory()
                delegate?.editorViewDidChangeContent(self)
                delegate?.editorViewDidChangeSelection(self)
                needsDisplay = true
                return true
            }
        }
        return false
    }

    @discardableResult
    func duplicateSelection() -> Bool {
        guard let sel = selected else { return false }
        var copy = sel.withNewId()
        copy.move(by: NSSize(width: Self.pasteOffset, height: Self.pasteOffset))
        annotations.append(copy)
        selected = copy
        commitHistory()
        delegate?.editorViewDidChangeContent(self)
        delegate?.editorViewDidChangeSelection(self)
        needsDisplay = true
        return true
    }

    @discardableResult
    func clearAll() -> Bool {
        commitActiveTextEditing()
        let hadContent = !annotations.isEmpty || cropRect != nil
        annotations.removeAll()
        selected = nil
        cropRect = nil
        cropMode = false
        numberCounter = 1
        currentTool = .select
        commitHistory()
        syncFrameToCrop()
        delegate?.editorViewDidChangeContent(self)
        needsDisplay = true
        return hadContent
    }

    override var intrinsicContentSize: NSSize { effectiveSize }

    // MARK: - Export

    func renderFinalImage() -> NSImage {
        commitActiveTextEditing()
        // While the crop modal is open, export the full image (the in-progress
        // crop is not committed). Once committed, cropRect is applied.
        let crop = cropMode ? nil : cropRect
        return AnnotationRenderer.render(annotations: annotations, cropRect: crop, baseImage: baseImage)
    }

    // MARK: - Text editing

    private static let textEditorPaddingX: CGFloat = 6
    private static let textEditorPaddingY: CGFloat = 4
    private static let textCanvasMargin: CGFloat = 8

    private var editingContainer: InlineTextEditorContainer?
    private var editingTextView: InlineTextEditorView?

    func commitActiveTextEditing() {
        if let tv = editingTextView {
            commitEditing(tv)
        }
    }

    func cancelCurrentInteraction() {
        if cropMode {
            cancelCropMode()
            return
        }

        if let tv = editingTextView {
            cancelEditing(tv)
            return
        }

        if inProgress != nil {
            inProgress = nil
            currentTool = .select
            needsDisplay = true
            return
        }

        if selected != nil {
            selected = nil
            delegate?.editorViewDidChangeSelection(self)
            updateCursor()
            needsDisplay = true
            return
        }

        if currentTool != .select {
            currentTool = .select
            needsDisplay = true
        }
    }

    /// Ensure a newly clicked text origin leaves comfortable horizontal room
    /// inside the canvas so typing near the right edge never starts clipped.
    private func clampedNewTextOrigin(for point: NSPoint, fontSize: CGFloat) -> NSPoint {
        let canvas = visibleCanvasBaseRect
        let font = NSFont.systemFont(ofSize: fontSize, weight: .semibold)
        let lineHeight = TextAnnotation.measureSize(text: "", font: font, maxWidth: nil).height
        let minRoom = min(180, max(60, canvas.width - Self.textCanvasMargin * 2))
        let maxX = max(canvas.minX + Self.textCanvasMargin, canvas.maxX - Self.textCanvasMargin - minRoom)
        let clampedX = min(max(point.x, canvas.minX + Self.textCanvasMargin), maxX)
        let minY = canvas.minY + Self.textCanvasMargin
        let maxY = max(minY, canvas.maxY - Self.textCanvasMargin - lineHeight)
        let clampedY = min(max(point.y, minY), maxY)
        return NSPoint(x: clampedX, y: clampedY)
    }

    private func beginEditingText(_ annotation: TextAnnotation, isNew: Bool = false) {
        commitActiveTextEditing()

        editingAnnotationID = annotation.id
        editingOriginalAnnotation = annotation
        editingAppliedMaxWidth = annotation.maxWidth

        let currentBounds = annotation.bounds
        editingTopAnchorY = currentBounds.maxY

        let container = InlineTextEditorContainer(frame: .zero)
        let tv = InlineTextEditorView(frame: .zero)
        tv.placeholderText = L10n.text(.textInputPlaceholder)
        tv.string = annotation.text
        tv.delegate = self
        tv.onCommit = { [weak self, weak tv] in
            guard let self, let tv else { return }
            self.commitEditing(tv)
            self.currentTool = .select
        }
        tv.onCancel = { [weak self, weak tv] in
            guard let self, let tv else { return }
            self.cancelEditing(tv)
        }
        container.addSubview(tv)
        addSubview(container)

        editingContainer = container
        editingTextView = tv

        syncEditingTextViewStyle(annotation.style)
        if !MoliDesign.reduceMotion {
            container.alphaValue = 0
            MoliMotion.run(duration: MoliMotion.micro, curve: MoliMotion.easeOut) {
                container.animator().alphaValue = 1
            }
        }
        window?.makeFirstResponder(tv)
        if !isNew, !annotation.text.isEmpty {
            tv.selectAll(nil)
        }
        delegate?.editorViewDidChangeSelection(self)
        needsDisplay = true
    }

    private func syncEditingTextViewStyle(_ style: AnnotationStyle) {
        guard let tv = editingTextView else { return }
        let font = NSFont.systemFont(ofSize: style.fontSize, weight: .semibold)
        let attrs = TextAnnotation.textAttributes(font: font, color: style.color)
        tv.font = font
        tv.textColor = style.color
        tv.insertionPointColor = style.color
        tv.typingAttributes = attrs
        tv.defaultParagraphStyle = attrs[.paragraphStyle] as? NSParagraphStyle
        if let storage = tv.textStorage, storage.length > 0 {
            storage.setAttributes(attrs, range: NSRange(location: 0, length: storage.length))
        }
        tv.alphaValue = style.opacity
        resizeEditingTextView()
    }

    /// Auto-grow horizontally while short, then automatically wrap at the right
    /// canvas margin and expand downward so long or multi-line text is never clipped.
    private func resizeEditingTextView() {
        guard let tv = editingTextView,
              let container = editingContainer,
              let id = editingAnnotationID,
              var ann = annotations.first(where: { $0.id == id }) as? TextAnnotation else { return }

        let font = ann.font
        let canvas = visibleCanvasBaseRect
        let availableWidth = max(60, canvas.maxX - ann.origin.x - Self.textCanvasMargin)
        let minWidth = min(availableWidth, max(80, ceil((tv.placeholderText as NSString).size(withAttributes: [.font: font]).width) + 12))

        let liveText = tv.string
        let sampleText = liveText.isEmpty ? tv.placeholderText : liveText
        let unconstrained = TextAnnotation.measureSize(text: sampleText, font: font, maxWidth: nil)

        let contentWidth: CGFloat
        let contentHeight: CGFloat
        if let fixedMax = editingOriginalAnnotation?.maxWidth {
            let wrapWidth = max(40, min(fixedMax, availableWidth))
            let measured = TextAnnotation.measureSize(text: sampleText, font: font, maxWidth: wrapWidth)
            contentWidth = wrapWidth
            contentHeight = measured.height
            editingAppliedMaxWidth = wrapWidth
        } else if unconstrained.width > availableWidth {
            let measured = TextAnnotation.measureSize(text: sampleText, font: font, maxWidth: availableWidth)
            contentWidth = availableWidth
            contentHeight = measured.height
            editingAppliedMaxWidth = availableWidth
        } else {
            contentWidth = max(unconstrained.width + 6, minWidth)
            contentHeight = unconstrained.height
            editingAppliedMaxWidth = nil
        }

        // Keep top line anchored (y-up coordinates); if text grows past bottom
        // of canvas, gently push it up so it remains visible.
        let minOriginY = canvas.minY + Self.textCanvasMargin
        let newOriginY = max(minOriginY, editingTopAnchorY - contentHeight)
        ann.origin.y = newOriginY
        ann.maxWidth = editingAppliedMaxWidth
        writeBack(ann)

        let viewOrigin = viewPoint(from: ann.origin)
        let padX = Self.textEditorPaddingX
        let padY = Self.textEditorPaddingY
        container.frame = NSRect(
            x: viewOrigin.x - padX,
            y: viewOrigin.y - padY,
            width: contentWidth + padX * 2,
            height: contentHeight + padY * 2
        )
        tv.textContainer?.containerSize = NSSize(width: contentWidth, height: CGFloat.greatestFiniteMagnitude)
        tv.frame = NSRect(x: padX, y: padY, width: contentWidth, height: contentHeight)
        tv.needsDisplay = true
        needsDisplay = true
    }

    private func commitEditing(_ sender: InlineTextEditorView) {
        guard let tv = editingTextView, tv === sender else { return }
        let rawText = tv.string
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let original = editingOriginalAnnotation
        let targetID = editingAnnotationID

        detachTextEditor()

        if let id = targetID,
           var liveAnn = annotations.first(where: { $0.id == id }) as? TextAnnotation {
            if trimmed.isEmpty {
                annotations.removeAll { $0.id == id }
                if selected?.id == id { selected = nil }
                if !pendingTextCreation { commitHistory() }
                delegate?.editorViewDidChangeSelection(self)
            } else {
                liveAnn.text = rawText
                liveAnn.maxWidth = editingAppliedMaxWidth
                let changed = pendingTextCreation
                    || liveAnn.text != original?.text
                    || liveAnn.maxWidth != original?.maxWidth
                    || liveAnn.style != original?.style
                    || liveAnn.origin != original?.origin
                writeBack(liveAnn)
                if changed {
                    commitHistory()
                }
            }
        }
        pendingTextCreation = false
        editingAppliedMaxWidth = nil
        window?.makeFirstResponder(self)
        delegate?.editorViewDidChangeSelection(self)
        delegate?.editorViewDidChangeContent(self)
        updateCursor()
        needsDisplay = true
    }

    private func cancelEditing(_ sender: InlineTextEditorView) {
        guard editingTextView === sender else { return }
        let original = editingOriginalAnnotation
        let targetID = editingAnnotationID
        let wasNew = pendingTextCreation

        detachTextEditor()

        if wasNew, let id = targetID {
            annotations.removeAll { $0.id == id }
            if selected?.id == id { selected = nil }
        } else if let original {
            // Restore the existing annotation completely (text, position, style, wrap).
            writeBack(original)
            selected = original
        }

        pendingTextCreation = false
        editingAppliedMaxWidth = nil
        currentTool = .select
        window?.makeFirstResponder(self)
        delegate?.editorViewDidChangeSelection(self)
        delegate?.editorViewDidChangeContent(self)
        updateCursor()
        needsDisplay = true
    }

    private func detachTextEditor() {
        editingTextView?.delegate = nil
        editingContainer?.removeFromSuperview()
        editingContainer = nil
        editingTextView = nil
        editingAnnotationID = nil
        editingOriginalAnnotation = nil
    }
}

extension EditorView: NSTextViewDelegate {
    func textDidChange(_ notification: Notification) {
        guard let tv = notification.object as? InlineTextEditorView, tv === editingTextView else { return }
        resizeEditingTextView()
    }

    func textDidEndEditing(_ notification: Notification) {
        guard let tv = notification.object as? InlineTextEditorView, tv === editingTextView else { return }
        commitEditing(tv)
        currentTool = .select
    }
}

private final class InlineTextEditorContainer: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        applyStyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyle()
    }

    private func applyStyle() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.cornerRadius = 5
            layer?.backgroundColor = NSColor.adaptive(
                light: NSColor.white.withAlphaComponent(0.28),
                dark: NSColor.black.withAlphaComponent(0.32)
            ).cgColor
            layer?.borderWidth = 1.5
            layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
        }
    }
}

private final class InlineTextEditorView: NSTextView {
    var placeholderText: String = "" {
        didSet { needsDisplay = true }
    }
    var onCommit: (() -> Void)?
    var onCancel: (() -> Void)?

    override init(frame frameRect: NSRect) {
        let storage = NSTextStorage()
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: max(frameRect.width, 60), height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        layoutManager.addTextContainer(container)
        super.init(frame: frameRect, textContainer: container)
        drawsBackground = false
        isRichText = false
        importsGraphics = false
        allowsUndo = true
        isEditable = true
        isSelectable = true
        isHorizontallyResizable = false
        isVerticallyResizable = true
        textContainerInset = .zero
        focusRingType = .none
    }

    override init(frame frameRect: NSRect, textContainer container: NSTextContainer?) {
        super.init(frame: frameRect, textContainer: container)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        if string.isEmpty, !placeholderText.isEmpty, let font {
            let color = (textColor ?? .labelColor).withAlphaComponent(0.45)
            let attrs = TextAnnotation.textAttributes(font: font, color: color)
            (placeholderText as NSString).draw(in: bounds, withAttributes: attrs)
        }
    }

    override func keyDown(with event: NSEvent) {
        // Never hijack Return/Esc while an IME (e.g. Chinese Pinyin) has marked text.
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == 53 { // Esc
            onCancel?()
            return
        }
        if event.keyCode == 36 || event.keyCode == 76 { // Return / Enter
            if flags.contains(.shift) || flags.contains(.option) {
                insertNewlineIgnoringFieldEditor(nil)
                return
            }
            onCommit?()
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        guard !hasMarkedText() else { return }
        onCancel?()
    }
}
