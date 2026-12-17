import AppKit

/// Popover content for picking a backdrop: a 4-column grid of live previews
/// rendered from the current annotated screenshot. Selecting a tile updates
/// the editor's export backdrop without closing the popover, so styles can be
/// compared in place.
final class BackdropPickerViewController: NSViewController {

    private let sourceImage: NSImage
    private var selected: BackdropPreset
    private let onSelect: (BackdropPreset) -> Void
    private var tiles: [BackdropTileView] = []

    init(sourceImage: NSImage, selected: BackdropPreset, onSelect: @escaping (BackdropPreset) -> Void) {
        self.sourceImage = sourceImage
        self.selected = selected
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let title = NSTextField(labelWithString: BackdropText.title)
        title.font = .systemFont(ofSize: 13, weight: .semibold)

        let hint = NSTextField(labelWithString: BackdropText.hint)
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = MoliDesign.secondaryText
        hint.lineBreakMode = .byWordWrapping
        hint.maximumNumberOfLines = 2

        let header = NSStackView(views: [title, hint])
        header.orientation = .vertical
        header.alignment = .leading
        header.spacing = 3

        let column = NSStackView()
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 10
        column.translatesAutoresizingMaskIntoConstraints = false
        column.addArrangedSubview(header)

        let presets = BackdropPreset.allCases
        let columns = 4
        let previewSource = BackgroundRenderer.previewImage(from: sourceImage)
        for rowStart in stride(from: 0, to: presets.count, by: columns) {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .top
            row.spacing = 10
            for preset in presets[rowStart..<min(rowStart + columns, presets.count)] {
                let preview = BackgroundRenderer.render(image: previewSource, preset: preset)
                let tile = BackdropTileView(preset: preset, preview: preview,
                                            isSelected: preset == selected)
                tile.onClick = { [weak self] in self?.select(preset) }
                tiles.append(tile)
                row.addArrangedSubview(tile)
            }
            column.addArrangedSubview(row)
        }

        let root = NSView()
        root.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: root.topAnchor, constant: 14),
            column.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 14),
            column.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -14),
        ])
        column.layoutSubtreeIfNeeded()
        let size = NSSize(width: 458, height: ceil(column.fittingSize.height) + 28)
        root.frame = NSRect(origin: .zero, size: size)
        preferredContentSize = size
        self.view = root
    }

    private func select(_ preset: BackdropPreset) {
        guard preset != selected else { return }
        selected = preset
        for tile in tiles {
            tile.isSelected = tile.preset == preset
        }
        onSelect(preset)
    }
}

/// A single selectable backdrop card: live preview thumbnail + title.
private final class BackdropTileView: NSView {
    let preset: BackdropPreset
    var onClick: (() -> Void)?

    var isSelected: Bool {
        didSet { updateSelection() }
    }

    private let previewView = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private let badge = NSView()
    private let check = NSImageView()
    private var isHovered = false

    init(preset: BackdropPreset, preview: NSImage, isSelected: Bool) {
        self.preset = preset
        self.isSelected = isSelected
        super.init(frame: NSRect(x: 0, y: 0, width: 100, height: 86))
        translatesAutoresizingMaskIntoConstraints = false

        previewView.image = preview
        previewView.imageScaling = .scaleProportionallyUpOrDown
        previewView.wantsLayer = true
        previewView.layer?.cornerRadius = 8
        previewView.layer?.masksToBounds = true
        previewView.layer?.backgroundColor = MoliDesign.cardElevated.cgColor
        previewView.layer?.borderWidth = 2
        previewView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(previewView)

        badge.wantsLayer = true
        badge.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
        badge.layer?.cornerRadius = 10
        badge.layer?.borderWidth = 1.5
        badge.layer?.borderColor = NSColor.white.withAlphaComponent(0.92).cgColor
        badge.translatesAutoresizingMaskIntoConstraints = false
        addSubview(badge)

        check.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 10, weight: .bold))
        check.contentTintColor = .white
        check.translatesAutoresizingMaskIntoConstraints = false
        badge.addSubview(check)

        label.stringValue = preset.title
        label.alignment = .center
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 100),
            heightAnchor.constraint(equalToConstant: 86),

            previewView.topAnchor.constraint(equalTo: topAnchor),
            previewView.leadingAnchor.constraint(equalTo: leadingAnchor),
            previewView.trailingAnchor.constraint(equalTo: trailingAnchor),
            previewView.heightAnchor.constraint(equalToConstant: 66),

            badge.topAnchor.constraint(equalTo: previewView.topAnchor, constant: 5),
            badge.trailingAnchor.constraint(equalTo: previewView.trailingAnchor, constant: -5),
            badge.widthAnchor.constraint(equalToConstant: 20),
            badge.heightAnchor.constraint(equalToConstant: 20),
            check.centerXAnchor.constraint(equalTo: badge.centerXAnchor),
            check.centerYAnchor.constraint(equalTo: badge.centerYAnchor),

            label.topAnchor.constraint(equalTo: previewView.bottomAnchor, constant: 5),
            label.leadingAnchor.constraint(equalTo: leadingAnchor),
            label.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])

        setAccessibilityRole(.button)
        setAccessibilityLabel(preset.title)
        updateSelection()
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
        updateSelection()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateSelection()
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        previewView.layer?.backgroundColor = MoliDesign.cardElevated.cgColor
        badge.layer?.backgroundColor = NSColor.controlAccentColor.cgColor
    }

    private func updateSelection() {
        let border: NSColor
        if isSelected {
            border = .controlAccentColor
        } else if isHovered {
            border = MoliDesign.accent.withAlphaComponent(0.45)
        } else {
            border = .clear
        }
        previewView.layer?.borderColor = border.cgColor
        badge.isHidden = !isSelected
        label.font = .systemFont(ofSize: 11, weight: isSelected ? .semibold : .medium)
        label.textColor = isSelected ? MoliDesign.accent : MoliDesign.secondaryText
    }
}
