import AppKit
import CoreGraphics

extension NSImage {
    /// 返回底层 CGImage 的真实像素，不做任何重采样。
    /// NSImage 由 `NSImage(cgImage:size:)` 构造时，size 为逻辑尺寸（points），
    /// 底层 CGImage 为真实像素（points × 显示 scale）。这里直接取像素，
    /// 不再依赖 NSScreen.main 的 backingScaleFactor，避免多屏下重采样导致的模糊。
    var cgImageRef: CGImage? {
        var rect = NSRect(origin: .zero, size: size)
        return cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }

    var pixelSize: NSSize? {
        guard let cg = cgImageRef else { return nil }
        return NSSize(width: cg.width, height: cg.height)
    }

    convenience init(cgImage: CGImage) {
        // size 设为像素尺寸（1:1 逻辑），避免依赖 NSScreen.main 的缩放因子
        self.init(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
    }

    func pngData() -> Data? {
        guard let cg = cgImageRef else { return nil }
        // NSBitmapImageRep(cgImage:) 保留 CGImage 的真实像素且不重采样；
        // rep.size 设为像素尺寸，保证 PNG 输出像素 = 捕获的真实分辨率。
        let rep = NSBitmapImageRep(cgImage: cg)
        rep.size = NSSize(width: cg.width, height: cg.height)
        return rep.representation(using: .png, properties: [.compressionFactor: 0.0])
    }

    /// JPEG encode at `quality` (0...1). Real pixel resolution preserved.
    func jpegData(quality: CGFloat = 0.85) -> Data? {
        guard let cg = cgImageRef else { return nil }
        let rep = NSBitmapImageRep(cgImage: cg)
        rep.size = NSSize(width: cg.width, height: cg.height)
        let q = max(0.05, min(1.0, quality))
        return rep.representation(using: .jpeg, properties: [.compressionFactor: NSNumber(value: Double(q))])
    }

    func cropped(to rect: NSRect) -> NSImage? {
        guard let cg = cgImageRef else { return nil }
        let scale = CGFloat(cg.width) / size.width
        let scaled = CGRect(
            x: rect.origin.x * scale,
            y: rect.origin.y * scale,
            width: rect.size.width * scale,
            height: rect.size.height * scale
        )
        guard let cropped = cg.cropping(to: scaled) else { return nil }
        return NSImage(cgImage: cropped, size: rect.size)
    }
}

extension NSPasteboard {
    func writeImage(_ image: NSImage) {
        clearContents()
        // 只写 PNG（真实像素分辨率），避免 tiffRepresentation 按逻辑尺寸生成 1x 低分辨率
        if let pngData = image.pngData() {
            setData(pngData, forType: .png)
        }
        writeObjects([image])
    }
}

extension NSColor {
    static func srgb(hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(
            srgbRed: CGFloat((hex >> 16) & 0xff) / 255,
            green: CGFloat((hex >> 8) & 0xff) / 255,
            blue: CGFloat(hex & 0xff) / 255,
            alpha: alpha
        )
    }

    static func adaptive(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }

    var hexString: String {
        guard let rgb = usingColorSpace(.sRGB) else { return "#000000" }
        let r = Int((rgb.redComponent * 255).rounded())
        let g = Int((rgb.greenComponent * 255).rounded())
        let b = Int((rgb.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", r, g, b)
    }

    var rgbString: String {
        guard let rgb = usingColorSpace(.sRGB) else { return "RGB 0, 0, 0" }
        let r = Int((rgb.redComponent * 255).rounded())
        let g = Int((rgb.greenComponent * 255).rounded())
        let b = Int((rgb.blueComponent * 255).rounded())
        return "RGB \(r), \(g), \(b)"
    }
}

/// Design tokens. Semantic system colors wherever one exists so the app picks
/// up vibrancy, the user's accent color, and Increase Contrast for free.
enum MoliDesign {
    static let card = NSColor.adaptive(light: .white, dark: .srgb(hex: 0x28292c))
    static let cardElevated = NSColor.adaptive(light: .srgb(hex: 0xf2f3f5), dark: .srgb(hex: 0x333438))
    static let canvas = NSColor.underPageBackgroundColor
    static let primaryText = NSColor.labelColor
    static let secondaryText = NSColor.secondaryLabelColor
    static let tertiaryText = NSColor.tertiaryLabelColor
    static let icon = NSColor.secondaryLabelColor
    static let hairline = NSColor.separatorColor
    static var accent: NSColor { .controlAccentColor }
    static var selection: NSColor { NSColor.controlAccentColor.withAlphaComponent(0.22) }
    static let hoverFill = NSColor.adaptive(
        light: NSColor.black.withAlphaComponent(0.06),
        dark: NSColor.white.withAlphaComponent(0.09)
    )

    static func toolbarFill(isSelected: Bool) -> NSColor {
        isSelected ? selection : .clear
    }

    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
}

/// Unified motion language for MoliShot: one set of durations, curves, and
/// Reduce Motion rules across every window and micro-interaction.
enum MoliMotion {
    /// Repeated micro-interactions: hover highlights, swatch selection, focus cue.
    static let micro: TimeInterval = 0.12
    /// Contextual state changes: HUDs, toasts, conditional controls, hover bars.
    static let quick: TimeInterval = 0.18
    /// Structural transitions: shelf expand/collapse, zoom glide, pin arrival, OCR reveal.
    static let standard: TimeInterval = 0.24

    /// Apple-style crisp deceleration curve (fast start, gentle settle).
    static var easeOut: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
    }

    /// Clean exit curve.
    static var easeIn: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.4, 0.0, 1.0, 1.0)
    }

    /// Balanced curve for symmetric layout/size transitions.
    static var easeInOut: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1.0)
    }

    static func run(
        duration: TimeInterval,
        curve: CAMediaTimingFunction = easeOut,
        allowsImplicitAnimation: Bool = false,
        animations: () -> Void,
        completion: (() -> Void)? = nil
    ) {
        if MoliDesign.reduceMotion {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0
                ctx.allowsImplicitAnimation = false
                animations()
            }, completionHandler: completion)
            return
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = curve
            ctx.allowsImplicitAnimation = allowsImplicitAnimation
            animations()
        }, completionHandler: completion)
    }
}

/// Toolbar/utility button with instant press feedback and an animated hover
/// highlight. `isSelectedAppearance` renders the accent-tinted selected state;
/// `isProminent` renders a filled accent (primary action) button.
final class MoliHoverButton: NSButton {
    var isSelectedAppearance = false { didSet { refreshStyle() } }
    var isProminent = false { didSet { refreshStyle() } }
    /// Destructive buttons tint their icon red on hover (e.g. Clear) so the
    /// consequence reads before the click, without needing a confirmation dialog.
    var isDestructive = false { didSet { refreshStyle() } }
    private var isHovered = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        isBordered = false
        title = ""  // drop NSButton's default "Button" title (icon-only by default)
        layer?.cornerRadius = 7
        refreshStyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil
        ))
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        refreshStyle(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        refreshStyle(animated: true)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshStyle()
    }

    func refreshStyle(animated: Bool = false) {
        let background: NSColor
        let tint: NSColor
        if isProminent {
            background = isHovered ? MoliDesign.accent.withAlphaComponent(0.85) : MoliDesign.accent
            tint = .white
        } else if isSelectedAppearance {
            background = MoliDesign.selection
            tint = MoliDesign.accent
        } else if isHovered {
            background = MoliDesign.hoverFill
            tint = isDestructive ? .systemRed : MoliDesign.primaryText
        } else {
            background = .clear
            tint = MoliDesign.icon
        }
        let apply = {
            self.layer?.backgroundColor = background.cgColor
            self.contentTintColor = tint
            // NSButton titles don't follow contentTintColor; when this button
            // carries a visible label (e.g. the crop confirm bar), tint it.
            if self.imagePosition != .imageOnly && !self.title.isEmpty {
                let para = NSMutableParagraphStyle()
                para.alignment = .center
                self.attributedTitle = NSAttributedString(string: self.title, attributes: [
                    .foregroundColor: tint,
                    .font: self.font ?? NSFont.systemFont(ofSize: 12, weight: .medium),
                    .paragraphStyle: para,
                ])
            }
        }
        if animated && !MoliDesign.reduceMotion {
            CATransaction.begin()
            CATransaction.setAnimationDuration(MoliMotion.micro)
            CATransaction.setAnimationTimingFunction(MoliMotion.easeOut)
            apply()
            CATransaction.commit()
        } else {
            apply()
        }
    }
}

/// A round preset-colour swatch for the editor's inline palette. Clicking it
/// picks that colour; the selected swatch shows a 2pt accent ring. There is no
/// native control for this, so it's drawn.
final class ColorSwatchButton: NSButton {
    let swatchColor: NSColor
    var isSelectedSwatch = false { didSet { refresh(animated: oldValue != isSelectedSwatch) } }

    init(color: NSColor) {
        self.swatchColor = color.usingColorSpace(.sRGB) ?? color
        super.init(frame: NSRect(x: 0, y: 0, width: 16, height: 16))
        wantsLayer = true
        isBordered = false
        title = ""
        setButtonType(.momentaryChange)
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: 16).isActive = true
        heightAnchor.constraint(equalToConstant: 16).isActive = true
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.width / 2
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refresh()
    }

    /// Whether two colours are close enough (in sRGB) to count as the same
    /// swatch — lets the palette reflect a colour set via the custom well.
    static func colorsMatch(_ a: NSColor, _ b: NSColor) -> Bool {
        guard let x = a.usingColorSpace(.sRGB), let y = b.usingColorSpace(.sRGB) else { return false }
        let tol: CGFloat = 0.02
        return abs(x.redComponent - y.redComponent) < tol &&
            abs(x.greenComponent - y.greenComponent) < tol &&
            abs(x.blueComponent - y.blueComponent) < tol &&
            abs(x.alphaComponent - y.alphaComponent) < tol
    }

    private var isWhiteish: Bool {
        swatchColor.redComponent > 0.9 && swatchColor.greenComponent > 0.9 && swatchColor.blueComponent > 0.9
    }

    private func refresh(animated: Bool = false) {
        guard let layer else { return }
        let apply = {
            layer.cornerRadius = self.bounds.width / 2
            layer.backgroundColor = self.swatchColor.cgColor
            if self.isSelectedSwatch {
                layer.borderColor = MoliDesign.accent.cgColor
                layer.borderWidth = 2
            } else if self.isWhiteish {
                // Hairline so a white swatch doesn't vanish into the toolbar.
                layer.borderColor = MoliDesign.hairline.cgColor
                layer.borderWidth = 1
            } else {
                layer.borderWidth = 0
            }
        }
        if animated && !MoliDesign.reduceMotion {
            CATransaction.begin()
            CATransaction.setAnimationDuration(MoliMotion.micro)
            CATransaction.setAnimationTimingFunction(MoliMotion.easeOut)
            apply()
            CATransaction.commit()
            if isSelectedSwatch {
                layer.animateCenteredScale(from: 0.9, to: 1, duration: MoliMotion.micro, timingFunction: MoliMotion.easeOut)
            }
        } else {
            apply()
        }
    }
}

/// Transient HUD toast: a translucent capsule that fades in near the bottom of
/// a host view, then fades out. Replaces status-bar-only transient messages so
/// feedback appears where the user is looking.
final class MoliToast {
    private static var current: NSView?
    private static var dismissWorkItem: DispatchWorkItem?

    static func show(_ message: String, in host: NSView, duration: TimeInterval = 2.2) {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        current?.removeFromSuperview()

        let effect = MoliGlassBackground(cornerRadius: 14, fallbackMaterial: .hudWindow)

        let label = NSTextField(labelWithString: message)
        label.font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        label.textColor = .labelColor
        label.alignment = .center
        label.lineBreakMode = .byTruncatingMiddle
        label.translatesAutoresizingMaskIntoConstraints = false
        effect.addSubview(label)

        host.addSubview(effect)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: effect.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: effect.trailingAnchor, constant: -14),
            label.topAnchor.constraint(equalTo: effect.topAnchor, constant: 7),
            label.bottomAnchor.constraint(equalTo: effect.bottomAnchor, constant: -7),
            effect.centerXAnchor.constraint(equalTo: host.centerXAnchor),
            effect.bottomAnchor.constraint(equalTo: host.bottomAnchor, constant: -28),
            effect.widthAnchor.constraint(lessThanOrEqualTo: host.widthAnchor, constant: -40),
        ])
        host.layoutSubtreeIfNeeded()  // final bounds so the scale anchors correctly

        current = effect
        if MoliDesign.reduceMotion {
            effect.alphaValue = 1
        } else {
            effect.alphaValue = 0
            effect.layer?.animateCenteredScale(from: 0.96, to: 1, duration: MoliMotion.quick, timingFunction: MoliMotion.easeOut)
            MoliMotion.run(duration: MoliMotion.quick, curve: MoliMotion.easeOut) {
                effect.animator().alphaValue = 1
            }
        }

        let work = DispatchWorkItem { [weak effect] in
            guard let effect, effect === current else { return }
            if MoliDesign.reduceMotion {
                current = nil
                effect.removeFromSuperview()
                return
            }
            effect.layer?.animateCenteredScale(from: 1, to: 0.97, duration: MoliMotion.quick, timingFunction: MoliMotion.easeIn)
            MoliMotion.run(duration: MoliMotion.quick, curve: MoliMotion.easeIn, animations: {
                effect.animator().alphaValue = 0
            }, completion: {
                if effect === current { current = nil }
                effect.removeFromSuperview()
            })
        }
        dismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + duration, execute: work)
    }

    static func dismiss() {
        dismissWorkItem?.cancel()
        dismissWorkItem = nil
        current?.removeFromSuperview()
        current = nil
    }
}

extension CALayer {
    /// Transient scale animation anchored at the layer's centre, independent of
    /// anchorPoint: the built transform is T(c)·S·T(-c), which keeps the centre
    /// fixed no matter what the layer's anchorPoint is.
    func animateCenteredScale(from start: CGFloat, to end: CGFloat, duration: CFTimeInterval, curve: CAMediaTimingFunctionName) {
        animateCenteredScale(from: start, to: end, duration: duration, timingFunction: CAMediaTimingFunction(name: curve))
    }

    func animateCenteredScale(from start: CGFloat, to end: CGFloat, duration: CFTimeInterval, timingFunction: CAMediaTimingFunction) {
        let c = CGPoint(x: bounds.midX, y: bounds.midY)
        func centered(_ s: CGFloat) -> CATransform3D {
            CATransform3DTranslate(
                CATransform3DScale(CATransform3DMakeTranslation(-c.x, -c.y, 0), s, s, 1),
                c.x, c.y, 0)
        }
        let anim = CABasicAnimation(keyPath: "transform")
        anim.fromValue = NSValue(caTransform3D: centered(start))
        anim.toValue = NSValue(caTransform3D: centered(end))
        anim.duration = duration
        anim.timingFunction = timingFunction
        add(anim, forKey: "moliToastScale")
    }
}

/// Liquid Glass backdrop for floating chrome (toolbar, pills, hover bars).
///
/// macOS 26+ renders a real `NSGlassEffectView`; older systems fall back to
/// the given visual-effect material, so the deployment target (macOS 14) is
/// unaffected. Usage: add content as a sibling ON TOP of this view (it pins
/// itself to its superview via the caller's constraints); the glass only ever
/// draws the backdrop, so no content ever risks ending up under the refraction.
final class MoliGlassBackground: NSView {
    init(cornerRadius: CGFloat, fallbackMaterial: NSVisualEffectView.Material) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        if #available(macOS 26, *) {
            let glass = NSGlassEffectView()
            glass.cornerRadius = cornerRadius
            glass.translatesAutoresizingMaskIntoConstraints = false
            addSubview(glass)
            NSLayoutConstraint.activate([
                glass.topAnchor.constraint(equalTo: topAnchor),
                glass.leadingAnchor.constraint(equalTo: leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: trailingAnchor),
                glass.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        } else {
            let effect = NSVisualEffectView()
            effect.material = fallbackMaterial
            effect.blendingMode = .withinWindow
            effect.state = .active
            effect.translatesAutoresizingMaskIntoConstraints = false
            effect.wantsLayer = true
            effect.layer?.cornerRadius = cornerRadius
            effect.layer?.masksToBounds = cornerRadius > 0
            addSubview(effect)
            NSLayoutConstraint.activate([
                effect.topAnchor.constraint(equalTo: topAnchor),
                effect.leadingAnchor.constraint(equalTo: leadingAnchor),
                effect.trailingAnchor.constraint(equalTo: trailingAnchor),
                effect.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
    }

    required init?(coder: NSCoder) { fatalError() }
}

class MoliCardView: NSView {
    var fillColor: NSColor
    var borderColor: NSColor?
    var cornerRadius: CGFloat

    init(
        frame frameRect: NSRect = .zero,
        fillColor: NSColor = MoliDesign.card,
        borderColor: NSColor? = nil,
        cornerRadius: CGFloat = 10
    ) {
        self.fillColor = fillColor
        self.borderColor = borderColor
        self.cornerRadius = cornerRadius
        super.init(frame: frameRect)
        wantsLayer = true
        applyStyle()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyStyle()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyStyle()
    }

    func applyStyle() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = fillColor.cgColor
            layer?.cornerRadius = cornerRadius
            layer?.borderWidth = borderColor == nil ? 0 : 1
            layer?.borderColor = borderColor?.cgColor
            layer?.masksToBounds = cornerRadius > 0
        }
    }
}

extension CGRect {
    func flipped(in container: CGRect) -> CGRect {
        CGRect(x: origin.x, y: container.height - origin.y - height, width: width, height: height)
    }
}

extension Collection where Element == NSScreen {
    var desktopBounds: CGRect {
        reduce(into: CGRect.null) { partialResult, screen in
            partialResult = partialResult.union(screen.frame)
        }
    }
}

extension Notification.Name {
    static let appLanguageDidChange = Notification.Name("AppLanguageDidChangeNotification")
}

enum AppLanguage: String, CaseIterable {
    case system
    case english
    case simplifiedChinese

    var displayName: String {
        switch self {
        case .system: return L10n.text(.languageSystem)
        case .english: return "English"
        case .simplifiedChinese: return "简体中文"
        }
    }
}

enum L10nKey {
    case languageSystem
    case captureArea
    case captureFullScreen
    case scrollingScreenshot
    case colorPicker
    case ruler
    case screenColorPicker
    case onScreenRuler
    case history
    case preferences
    case about
    case quit
    case editor
    case select
    case arrow
    case rectangle
    case ellipse
    case line
    case pen
    case text
    case number
    case blur
    case pixelate
    case highlight
    case crop
    case undo
    case redo
    case clear
    case fit
    case ocr
    case pin
    case copy
    case save
    case upload
    case copiedToClipboard
    case pastedAnnotation
    case duplicatedAnnotation
    case saved
    case saveFailed
    case uploaded
    case uploadFailed
    case annotations
    case hotkeys
    case permissions
    case screenRecording
    case accessibility
    case screenRecordingPermission
    case accessibilityPermission
    case accessibilityPermissionHint
    case secureInputWarning
    case openAccessibilitySettings
    case permissionRequestHint
    case requestAccessibilityPermission
    case hotkeyRegistrationMode
    case hotkeyRegistrationModeEventTap
    case hotkeyRegistrationModeFallback
    case accessibilityCaptureNoticeTitle
    case accessibilityCaptureNoticeMessage
    case continueWithoutAccessibility
    case granted
    case notGranted
    case openScreenRecordingSettings
    case showInFinder
    case saveDirectory
    case choose
    case open
    case resetToDesktop
    case general
    case storage
    case saveFormat
    case jpegQuality
    case pngFormat
    case jpegFormat
    case autoStart
    case language
    case launchAtLogin
    case launchAtLoginFailed
    case historyRetention
    case keepRecentScreenshots
    case pressShortcut
    case recordShortcut
    case clearShortcut
    case hotkeyRecorderHint
    case noScreenshotsYet
    case delete
    case ocrResult
    case ocrEditorHint
    case ocrFind
    case ocrSmallerText
    case ocrLargerText
    case ocrEditing
    case ocrReady
    case noTextDetected
    case ocrInProgress
    case ocrFailed
    case ocrCopiedToClipboard
    case ocrCopied
    case ocrAutomaticallyCopied
    case ocrCopyFailed
    case ocrImageUnavailable
    case uploadInProgress
    case cropApplied
    case editingCancelled
    case selectionCancelled
    case textInputPlaceholder
    case textEditingHint
    case textSelectedHint
    case undoApplied
    case redoApplied
    case nothingToUndo
    case nothingToRedo
    case clearedAnnotations
    case pinCreated
    case scrollInstruction
    case scrollCaptureFailedTitle
    case scrollCaptureStartFailed
    case scrollCaptureNoScrollDetected
    case scrollCaptureUnstableOverlap
    case scrollCaptureFailedMessage
    case scrollCaptureFrameUnavailable
    case apply
    case more
    case done
    case cancel
    case close
    case expand
    case collapse
    case ocrCharacterCount
    case capturedScrollProgress
    case rulerHint
    case strokeWidth
    case opacity
    case fontSize
    case effectStrength
    case zoomIn
    case zoomOut
    case actualSize
    case fileMenu
    case editMenu
    case viewMenu
    case windowMenu
    case helpMenu
    case cut
    case paste
    case minimize
    case zoomWindow
    case bringAllToFront
    case newAreaScreenshot
    case molishotHelp
}

enum L10n {
    private static let languageKey = "app.language"

    static var selectedLanguage: AppLanguage {
        get {
            guard
                let raw = UserDefaults.standard.string(forKey: languageKey),
                let language = AppLanguage(rawValue: raw)
            else {
                return .system
            }
            return language
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: languageKey)
            NotificationCenter.default.post(name: .appLanguageDidChange, object: nil)
        }
    }

    static var isChinese: Bool {
        switch selectedLanguage {
        case .simplifiedChinese:
            return true
        case .english:
            return false
        case .system:
            return Locale.preferredLanguages.first?.hasPrefix("zh") == true
        }
    }

    static func text(_ key: L10nKey) -> String {
        isChinese ? zh(key) : en(key)
    }

    static func text(_ key: L10nKey, _ value: String) -> String {
        switch key {
        case .saved:
            return isChinese ? "已保存：\(value)" : "Saved: \(value)"
        case .saveFailed:
            return isChinese ? "保存失败：\(value)" : "Save failed: \(value)"
        case .uploaded:
            return isChinese ? "已上传：\(value)" : "Uploaded: \(value)"
        case .uploadFailed:
            return isChinese ? "上传失败：\(value)" : "Upload failed: \(value)"
        case .capturedScrollProgress:
            return isChinese ? "已捕获 \(value) px。滚动后点完成。" : "Captured \(value) px. Scroll + Done."
        case .ocrCharacterCount:
            return isChinese ? "\(value) 个字符" : "\(value) characters"
        case .scrollCaptureFailedMessage:
            return isChinese ? "滚动截图已停止：\(value)" : "Scrolling capture stopped: \(value)"
        default:
            return text(key)
        }
    }

    private static func en(_ key: L10nKey) -> String {
        switch key {
        case .languageSystem: return "System"
        case .captureArea: return "Capture Area"
        case .captureFullScreen: return "Capture Current Display"
        case .scrollingScreenshot: return "Scrolling Screenshot"
        case .colorPicker: return "Color Picker"
        case .ruler: return "Ruler"
        case .screenColorPicker: return "Screen Color Picker"
        case .onScreenRuler: return "On-screen Ruler"
        case .history: return "History"
        case .preferences: return "Preferences"
        case .about: return "About MoliShot"
        case .quit: return "Quit"
        case .editor: return "Editor"
        case .select: return "Select"
        case .arrow: return "Arrow"
        case .rectangle: return "Rectangle"
        case .ellipse: return "Ellipse"
        case .line: return "Line"
        case .pen: return "Pen"
        case .text: return "Text"
        case .number: return "Number"
        case .blur: return "Blur"
        case .pixelate: return "Pixelate"
        case .highlight: return "Highlight"
        case .crop: return "Crop"
        case .undo: return "Undo"
        case .redo: return "Redo"
        case .clear: return "Clear"
        case .fit: return "Fit"
        case .ocr: return "OCR"
        case .pin: return "Pin"
        case .copy: return "Copy"
        case .save: return "Save"
        case .upload: return "Upload"
        case .copiedToClipboard: return "Copied to clipboard"
        case .pastedAnnotation: return "Annotation pasted"
        case .duplicatedAnnotation: return "Annotation duplicated"
        case .saved: return "Saved"
        case .saveFailed: return "Save failed"
        case .uploaded: return "Uploaded"
        case .uploadFailed: return "Upload failed"
        case .annotations: return "annotations"
        case .hotkeys: return "Hotkeys"
        case .permissions: return "Permissions"
        case .screenRecording: return "Screen Recording"
        case .accessibility: return "Accessibility"
        case .screenRecordingPermission: return "Screen Recording Permission"
        case .accessibilityPermission: return "Accessibility Permission"
        case .accessibilityPermissionHint: return "Needed to keep menus and popovers open while starting a capture."
        case .secureInputWarning: return "Secure Input is active — password areas will appear black in the capture"
        case .openAccessibilitySettings: return "Open Accessibility Settings"
        case .permissionRequestHint: return "Request access, then enable MoliShot in System Settings. If no prompt appears, use Open Settings. If macOS asks you to quit and reopen the app, follow that instruction."
        case .requestAccessibilityPermission: return "Request Access"
        case .hotkeyRegistrationMode: return "Hotkey Capture Mode"
        case .hotkeyRegistrationModeEventTap: return "Keep-open mode active"
        case .hotkeyRegistrationModeFallback: return "Fallback mode"
        case .accessibilityCaptureNoticeTitle: return "Accessibility Access Improves Capture Start"
        case .accessibilityCaptureNoticeMessage: return "Grant Accessibility access if you want screenshot hotkeys to open the overlay without closing menus or popovers first. You can continue without it, but that behavior becomes best effort only."
        case .continueWithoutAccessibility: return "Continue Without Access"
        case .granted: return "Granted"
        case .notGranted: return "Not granted"
        case .openScreenRecordingSettings: return "Open Screen Recording Settings"
        case .showInFinder: return "Show in Finder"
        case .saveDirectory: return "Save Directory"
        case .saveFormat: return "Save Format"
        case .jpegQuality: return "JPEG Quality"
        case .pngFormat: return "PNG"
        case .jpegFormat: return "JPEG"
        case .choose: return "Choose..."
        case .open: return "Open"
        case .resetToDesktop: return "Reset to Desktop"
        case .general: return "General"
        case .storage: return "Storage"
        case .autoStart: return "Autostart"
        case .language: return "Language"
        case .launchAtLogin: return "Launch at Login"
        case .launchAtLoginFailed: return "Could not update Launch at Login"
        case .historyRetention: return "History Retention"
        case .keepRecentScreenshots: return "Keep recent screenshots"
        case .pressShortcut: return "Press shortcut"
        case .recordShortcut: return "Record shortcut"
        case .clearShortcut: return "Clear shortcut"
        case .hotkeyRecorderHint: return "Click, then press a new shortcut. ⎋ cancels, ⌫ clears."
        case .noScreenshotsYet: return "No screenshots yet."
        case .delete: return "Delete"
        case .ocrResult: return "OCR Result"
        case .ocrEditorHint: return "Review, edit, and copy the text you captured."
        case .ocrFind: return "Find in text (⌘F)"
        case .ocrSmallerText: return "Smaller text"
        case .ocrLargerText: return "Larger text"
        case .ocrEditing: return "Edited · copy to update clipboard"
        case .ocrReady: return "⌘↩ Copy all text"
        case .noTextDetected: return "(no text detected)"
        case .ocrInProgress: return "Recognizing text..."
        case .ocrFailed: return "OCR failed"
        case .ocrCopiedToClipboard: return "Recognized text copied to clipboard"
        case .ocrCopied: return "Copied"
        case .ocrAutomaticallyCopied: return "Automatically copied"
        case .ocrCopyFailed: return "Copy failed. Please try again."
        case .ocrImageUnavailable: return "Could not read the captured image."
        case .uploadInProgress: return "Uploading image..."
        case .cropApplied: return "Crop applied"
        case .editingCancelled: return "Text editing cancelled"
        case .selectionCancelled: return "Selection cancelled"
        case .textInputPlaceholder: return "Type text…"
        case .textEditingHint: return "Return to finish · ⇧Return new line · ⎋ Cancel"
        case .textSelectedHint: return "Double-click or Return to edit"
        case .undoApplied: return "Undo applied"
        case .redoApplied: return "Redo applied"
        case .nothingToUndo: return "Nothing to undo"
        case .nothingToRedo: return "Nothing to redo"
        case .clearedAnnotations: return "Annotations cleared (⌘Z to undo)"
        case .pinCreated: return "Pinned image created"
        case .scrollInstruction: return "Scroll the content manually, then click Done."
        case .scrollCaptureFailedTitle: return "Scrolling Capture Failed"
        case .scrollCaptureStartFailed: return "Could not capture the initial frame for scrolling capture."
        case .scrollCaptureNoScrollDetected: return "No usable scroll movement was detected. Scroll the content, then click Done."
        case .scrollCaptureUnstableOverlap: return "Frames did not overlap reliably enough to stitch. Try slower, steadier scrolling."
        case .scrollCaptureFailedMessage: return "Scrolling capture stopped."
        case .scrollCaptureFrameUnavailable: return "A captured frame could not be read."
        case .apply: return "Apply"
        case .more: return "More"
        case .done: return "Done"
        case .cancel: return "Cancel"
        case .close: return "Close"
        case .expand: return "Expand"
        case .collapse: return "Collapse"
        case .ocrCharacterCount: return "characters"
        case .capturedScrollProgress: return "Captured"
        case .rulerHint: return "Drag to measure. Click again to restart. ESC exits."
        case .strokeWidth: return "Stroke Width"
        case .opacity: return "Opacity"
        case .fontSize: return "Font Size"
        case .effectStrength: return "Effect Strength"
        case .zoomIn: return "Zoom In"
        case .zoomOut: return "Zoom Out"
        case .actualSize: return "Actual Size"
        case .fileMenu: return "File"
        case .editMenu: return "Edit"
        case .viewMenu: return "View"
        case .windowMenu: return "Window"
        case .helpMenu: return "Help"
        case .cut: return "Cut"
        case .paste: return "Paste"
        case .minimize: return "Minimize"
        case .zoomWindow: return "Zoom"
        case .bringAllToFront: return "Bring All to Front"
        case .newAreaScreenshot: return "New Area Screenshot"
        case .molishotHelp: return "MoliShot Help"
        }
    }

    private static func zh(_ key: L10nKey) -> String {
        switch key {
        case .languageSystem: return "跟随系统"
        case .captureArea: return "区域截图"
        case .captureFullScreen: return "当前显示器截图"
        case .scrollingScreenshot: return "滚动截图"
        case .colorPicker: return "取色器"
        case .ruler: return "标尺"
        case .screenColorPicker: return "屏幕取色器"
        case .onScreenRuler: return "屏幕标尺"
        case .history: return "历史记录"
        case .preferences: return "偏好设置"
        case .about: return "关于 MoliShot"
        case .quit: return "退出"
        case .editor: return "编辑器"
        case .select: return "选择"
        case .arrow: return "箭头"
        case .rectangle: return "矩形"
        case .ellipse: return "椭圆"
        case .line: return "直线"
        case .pen: return "画笔"
        case .text: return "文字"
        case .number: return "序号"
        case .blur: return "模糊"
        case .pixelate: return "马赛克"
        case .highlight: return "高亮"
        case .crop: return "裁剪"
        case .undo: return "撤销"
        case .redo: return "重做"
        case .clear: return "清空"
        case .fit: return "适合窗口"
        case .ocr: return "识别文字"
        case .pin: return "贴图"
        case .copy: return "复制"
        case .save: return "保存"
        case .upload: return "上传"
        case .copiedToClipboard: return "已复制到剪贴板"
        case .pastedAnnotation: return "已粘贴标注"
        case .duplicatedAnnotation: return "已复制标注"
        case .saved: return "已保存"
        case .saveFailed: return "保存失败"
        case .uploaded: return "已上传"
        case .uploadFailed: return "上传失败"
        case .annotations: return "个标注"
        case .hotkeys: return "快捷键"
        case .permissions: return "权限"
        case .screenRecording: return "屏幕录制"
        case .accessibility: return "辅助功能"
        case .screenRecordingPermission: return "屏幕录制权限"
        case .accessibilityPermission: return "辅助功能权限"
        case .accessibilityPermissionHint: return "用于在截图热键触发时尽量保持菜单和弹窗不被提前关闭。"
        case .secureInputWarning: return "当前处于安全输入状态，密码区域在截图中会显示为黑色"
        case .openAccessibilitySettings: return "打开辅助功能设置"
        case .permissionRequestHint: return "请求授权后，请在系统设置中开启 MoliShot。若没有弹出提示，可直接打开对应设置；如系统要求退出并重新打开 App，请按提示操作。"
        case .requestAccessibilityPermission: return "请求授权"
        case .hotkeyRegistrationMode: return "快捷键捕获模式"
        case .hotkeyRegistrationModeEventTap: return "保持菜单模式已启用"
        case .hotkeyRegistrationModeFallback: return "回退模式"
        case .accessibilityCaptureNoticeTitle: return "辅助功能权限可改善截图启动"
        case .accessibilityCaptureNoticeMessage: return "如果你希望截图热键弹出 Overlay 时尽量不关闭菜单或 Popover，请授予辅助功能权限。没有该权限时仍可截图，但这项行为只能尽力而为。"
        case .continueWithoutAccessibility: return "继续但不授权"
        case .granted: return "已授权"
        case .notGranted: return "未授权"
        case .openScreenRecordingSettings: return "打开屏幕录制设置"
        case .showInFinder: return "在访达中显示"
        case .saveDirectory: return "保存目录"
        case .saveFormat: return "保存格式"
        case .jpegQuality: return "JPEG 质量"
        case .pngFormat: return "PNG"
        case .jpegFormat: return "JPEG"
        case .choose: return "选择..."
        case .open: return "打开"
        case .resetToDesktop: return "重置到桌面"
        case .general: return "通用"
        case .storage: return "存储"
        case .autoStart: return "自动启动"
        case .language: return "语言"
        case .launchAtLogin: return "跟随系统启动"
        case .launchAtLoginFailed: return "无法更新开机启动设置"
        case .historyRetention: return "历史保留数量"
        case .keepRecentScreenshots: return "保留最近截图"
        case .pressShortcut: return "按下快捷键"
        case .recordShortcut: return "录制快捷键"
        case .clearShortcut: return "清除快捷键"
        case .hotkeyRecorderHint: return "点击后按下新快捷键；⎋ 取消，⌫ 清除"
        case .noScreenshotsYet: return "还没有截图。"
        case .delete: return "删除"
        case .ocrResult: return "文字识别结果"
        case .ocrEditorHint: return "校对、编辑，让捕捉的文字即刻可用。"
        case .ocrFind: return "查找文字 (⌘F)"
        case .ocrSmallerText: return "缩小字号"
        case .ocrLargerText: return "放大字号"
        case .ocrEditing: return "已编辑 · 复制以更新剪贴板"
        case .ocrReady: return "⌘↩ 复制全部文字"
        case .noTextDetected: return "（未识别到文字）"
        case .ocrInProgress: return "正在识别文字..."
        case .ocrFailed: return "文字识别失败"
        case .ocrCopiedToClipboard: return "识别结果已复制到剪贴板"
        case .ocrCopied: return "已复制"
        case .ocrAutomaticallyCopied: return "已自动复制"
        case .ocrCopyFailed: return "复制失败，请重试"
        case .ocrImageUnavailable: return "无法读取当前截图。"
        case .uploadInProgress: return "正在上传图片..."
        case .cropApplied: return "已应用裁剪"
        case .editingCancelled: return "已取消文字编辑"
        case .selectionCancelled: return "已取消当前操作"
        case .textInputPlaceholder: return "输入文字…"
        case .textEditingHint: return "回车完成 · ⇧回车换行 · ⎋ 取消"
        case .textSelectedHint: return "双击或按回车编辑"
        case .undoApplied: return "已撤销"
        case .redoApplied: return "已重做"
        case .nothingToUndo: return "没有可撤销的内容"
        case .nothingToRedo: return "没有可重做的内容"
        case .clearedAnnotations: return "已清空标注（⌘Z 可撤销）"
        case .pinCreated: return "已创建贴图窗口"
        case .scrollInstruction: return "手动滚动内容，然后点击完成。"
        case .scrollCaptureFailedTitle: return "滚动截图失败"
        case .scrollCaptureStartFailed: return "无法获取滚动截图的初始画面。"
        case .scrollCaptureNoScrollDetected: return "没有检测到可用的滚动位移。请滚动内容后再点击完成。"
        case .scrollCaptureUnstableOverlap: return "连续帧重叠不稳定，无法可靠拼接。请尝试更慢、更平稳地滚动。"
        case .scrollCaptureFailedMessage: return "滚动截图已停止。"
        case .scrollCaptureFrameUnavailable: return "某一帧截图无法读取。"
        case .apply: return "应用"
        case .more: return "更多"
        case .done: return "完成"
        case .cancel: return "取消"
        case .close: return "关闭"
        case .expand: return "展开"
        case .collapse: return "收起"
        case .ocrCharacterCount: return "个字符"
        case .capturedScrollProgress: return "已捕获"
        case .rulerHint: return "拖动以测量。再次点击可重新开始。按 ESC 退出。"
        case .strokeWidth: return "线条粗细"
        case .opacity: return "不透明度"
        case .fontSize: return "字号"
        case .effectStrength: return "效果强度"
        case .zoomIn: return "放大"
        case .zoomOut: return "缩小"
        case .actualSize: return "实际大小"
        case .fileMenu: return "文件"
        case .editMenu: return "编辑"
        case .viewMenu: return "显示"
        case .windowMenu: return "窗口"
        case .helpMenu: return "帮助"
        case .cut: return "剪切"
        case .paste: return "粘贴"
        case .minimize: return "最小化"
        case .zoomWindow: return "缩放"
        case .bringAllToFront: return "前置全部窗口"
        case .newAreaScreenshot: return "新建区域截图"
        case .molishotHelp: return "MoliShot 帮助"
        }
    }
}
