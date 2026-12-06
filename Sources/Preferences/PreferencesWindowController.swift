import AppKit
import SwiftUI
import HotKey

// MARK: - Window Controller

final class PreferencesWindowController: NSWindowController, NSWindowDelegate {
    /// System Settings uses a fixed-width window; we match that. The detail
    /// Form scrolls, so the height stays fixed too.
    private static let windowWidth: CGFloat = 720
    private static let windowHeight: CGFloat = 560

    private var hostingController: NSHostingController<PreferencesContentView>?

    private let permissionStatus: PermissionStatusModel
    private var permissionTimer: Timer?

    init(permissionStatus: PermissionStatusModel = PermissionStatusModel()) {
        self.permissionStatus = permissionStatus
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.windowWidth, height: Self.windowHeight),
            styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.text(.preferences)
        window.titlebarAppearsTransparent = true
        super.init(window: window)

        let hosting = NSHostingController(rootView: PreferencesContentView(permissionStatus: permissionStatus))
        window.delegate = self
        window.contentViewController = hosting
        window.setContentSize(NSSize(width: Self.windowWidth, height: Self.windowHeight))
        window.center()
        self.hostingController = hosting

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(languageDidChange),
            name: .appLanguageDidChange,
            object: nil
        )
    }

    override func showWindow(_ sender: Any?) {
        super.showWindow(sender)
        permissionStatus.refresh()
        permissionTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, self.window?.isVisible == true else { return }
            self.permissionStatus.refresh()
        }
        RunLoop.main.add(timer, forMode: .common)
        permissionTimer = timer
    }

    func windowWillClose(_ notification: Notification) {
        permissionTimer?.invalidate()
        permissionTimer = nil
    }

    deinit {
        permissionTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func languageDidChange() {
        // Rebuild the SwiftUI tree; it diffs and only re-renders changed text.
        hostingController?.rootView = PreferencesContentView(permissionStatus: permissionStatus)
        window?.title = L10n.text(.preferences)
    }
}

// MARK: - Preferences Pane

private enum PreferencesPane: String, CaseIterable {
    case general
    case hotkeys
    case storage

    var title: String {
        switch self {
        case .general: return L10n.text(.general)
        case .hotkeys: return L10n.text(.hotkeys)
        case .storage: return L10n.text(.storage)
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .hotkeys: return "keyboard"
        case .storage: return "folder"
        }
    }
}

// MARK: - Main Content View

struct PreferencesContentView: View {
    let permissionStatus: PermissionStatusModel
    @State private var selectedPane: PreferencesPane? = .general

    var body: some View {
        NavigationSplitView {
            List(PreferencesPane.allCases, id: \.self, selection: $selectedPane) { pane in
                Label(pane.title, systemImage: pane.symbol)
            }
            .navigationSplitViewColumnWidth(196)
        } detail: {
            Form {
                switch selectedPane ?? .general {
                case .general:
                    GeneralPane(permissionStatus: permissionStatus)
                case .hotkeys:
                    HotkeysPane()
                case .storage:
                    StoragePane()
                }
            }
            .formStyle(.grouped)
            .navigationTitle((selectedPane ?? .general).title)
        }
    }
}

// MARK: - Permission Badge

/// Status expressed with colour + icon; the pill background the old design drew
/// was a redundant extra layer.
private struct PermissionBadge: View {
    let granted: Bool

    var body: some View {
        Label(
            granted ? L10n.text(.granted) : L10n.text(.notGranted),
            systemImage: granted ? "checkmark.circle.fill" : "xmark.circle.fill"
        )
        .foregroundStyle(granted ? Color.green : Color.red)
        .font(.system(size: 12, weight: .medium))
    }
}

/// Keep both permissions symmetrical, with room for localized action titles.
private struct PermissionRow: View {
    let title: String
    let granted: Bool
    let settingsTitle: String
    let request: () -> Void
    let openSettings: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            LabeledContent(title) { PermissionBadge(granted: granted) }
            HStack {
                Spacer(minLength: 0)
                Button(L10n.text(.requestAccessibilityPermission), action: request)
                    .disabled(granted)
                Button(settingsTitle, action: openSettings)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }
}

// MARK: - General Pane

private struct GeneralPane: View {
    @ObservedObject var permissionStatus: PermissionStatusModel
    @AppStorage("app.language")
    private var languageRaw: String = AppLanguage.system.rawValue

    @State private var launchesAtLogin = AppSettings.launchesAtLogin
    @State private var hotkeyRegistrationMode = HotkeyManager.shared.registrationMode
    @State private var showLaunchError = false
    @State private var launchErrorMessage = ""

    var body: some View {
        Section {
            Picker(L10n.text(.language), selection: $languageRaw) {
                ForEach(AppLanguage.allCases, id: \.rawValue) { lang in
                    Text(lang.displayName).tag(lang.rawValue)
                }
            }
            .onChange(of: languageRaw) { _, newValue in
                if let lang = AppLanguage(rawValue: newValue) {
                    L10n.selectedLanguage = lang
                }
            }

            Toggle(L10n.text(.autoStart), isOn: $launchesAtLogin)
                .onChange(of: launchesAtLogin) { _, newValue in
                    do {
                        try AppSettings.setLaunchesAtLogin(newValue)
                    } catch {
                        launchesAtLogin = AppSettings.launchesAtLogin
                        launchErrorMessage = error.localizedDescription
                        showLaunchError = true
                    }
                }
        }
        .alert(L10n.text(.launchAtLoginFailed), isPresented: $showLaunchError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(launchErrorMessage)
        }

        Section {
            PermissionRow(
                title: L10n.text(.screenRecording),
                granted: permissionStatus.screenCaptureGranted,
                settingsTitle: L10n.text(.openScreenRecordingSettings),
                request: permissionStatus.requestScreenAccess,
                openSettings: Permissions.openScreenRecordingPrivacySettings
            )
            PermissionRow(
                title: L10n.text(.accessibility),
                granted: permissionStatus.accessibilityGranted,
                settingsTitle: L10n.text(.openAccessibilitySettings),
                request: permissionStatus.requestAccessibilityAccess,
                openSettings: Permissions.openAccessibilityPrivacySettings
            )

            LabeledContent(L10n.text(.hotkeyRegistrationMode)) {
                Text(hotkeyModeText)
                    .foregroundStyle(hotkeyRegistrationMode == .eventTap ? Color.green : Color.secondary)
            }
        } header: {
            Text(L10n.text(.permissions))
        } footer: {
            Text(L10n.text(.permissionRequestHint) + "\n" + L10n.text(.accessibilityPermissionHint))
        }
        .onAppear {
            refreshPermissionState()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshPermissionState()
        }
        .onReceive(NotificationCenter.default.publisher(for: .hotkeyRegistrationModeDidChange)) { _ in
            hotkeyRegistrationMode = HotkeyManager.shared.registrationMode
        }
    }

    private var hotkeyModeText: String {
        switch hotkeyRegistrationMode {
        case .eventTap:
            return L10n.text(.hotkeyRegistrationModeEventTap)
        case .fallbackHotKey:
            return L10n.text(.hotkeyRegistrationModeFallback)
        }
    }

    private func refreshPermissionState() {
        permissionStatus.refresh()
        hotkeyRegistrationMode = HotkeyManager.shared.registrationMode
    }
}

// MARK: - Hotkeys Pane

private struct HotkeysPane: View {
    var body: some View {
        Section {
            ForEach(HotkeyAction.allCases, id: \.self) { action in
                HotkeyRecorderRow(action: action)
            }
        }
    }
}

// MARK: - Storage Pane

private struct StoragePane: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var saveDirectoryPath = AppSettings.saveDirectoryURL.path
    @State private var historyLimit = AppSettings.historyLimit
    @State private var saveFormat = AppSettings.saveFormat
    @State private var jpegQuality = AppSettings.jpegQuality
    @State private var showFileImporter = false

    var body: some View {
        Section {
            LabeledContent(L10n.text(.saveDirectory)) {
                HStack(spacing: 8) {
                    Text(saveDirectoryPath)
                        .truncationMode(.middle)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                    Button(L10n.text(.choose)) {
                        showFileImporter = true
                    }
                }
            }

            HStack {
                Spacer()
                Button(L10n.text(.resetToDesktop)) {
                    AppSettings.clearSaveDirectory()
                    saveDirectoryPath = AppSettings.saveDirectoryURL.path
                }
            }
        } header: {
            Text(L10n.text(.saveDirectory))
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.folder],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                guard url.startAccessingSecurityScopedResource() else { return }
                defer { url.stopAccessingSecurityScopedResource() }
                AppSettings.setSaveDirectory(url)
                saveDirectoryPath = AppSettings.saveDirectoryURL.path
            case .failure:
                break
            }
        }

        Section {
            Stepper(value: $historyLimit, in: AppSettings.minHistoryLimit...AppSettings.maxHistoryLimit) {
                LabeledContent(L10n.text(.keepRecentScreenshots)) {
                    Text("\(historyLimit)")
                }
            }
            .onChange(of: historyLimit) { _, newValue in
                applyHistoryLimit(newValue)
            }

            Picker(L10n.text(.saveFormat), selection: $saveFormat) {
                Text(L10n.text(.pngFormat)).tag(AppSettings.SaveFormat.png)
                Text(L10n.text(.jpegFormat)).tag(AppSettings.SaveFormat.jpeg)
            }
            .pickerStyle(.segmented)
            .onChange(of: saveFormat) { _, newValue in
                AppSettings.saveFormat = newValue
            }

            if saveFormat == .jpeg {
                Slider(value: $jpegQuality, in: AppSettings.minJpegQuality...AppSettings.maxJpegQuality) {
                    Text(L10n.text(.jpegQuality))
                } minimumValueLabel: {
                    Text("\(Int((AppSettings.minJpegQuality * 100).rounded()))")
                        .font(.caption)
                } maximumValueLabel: {
                    Text("\(Int((jpegQuality * 100).rounded()))%")
                        .font(.caption)
                        .monospacedDigit()
                }
                .onChange(of: jpegQuality) { _, newValue in
                    AppSettings.jpegQuality = newValue
                }
            }
        } header: {
            Text(L10n.text(.history))
        }
        // Reveal/hide the JPEG quality row with the unified motion rhythm.
        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: saveFormat)
    }

    /// Clamp, persist, and apply the history retention limit. Shared by the
    /// Stepper's onChange so the logic lives in one place.
    private func applyHistoryLimit(_ newValue: Int) {
        let clamped = AppSettings.clampedHistoryLimit(newValue)
        if clamped != newValue {
            historyLimit = clamped
        }
        AppSettings.historyLimit = clamped
        HistoryStore.shared.applyRetentionLimit()
    }
}

// MARK: - Liquid Glass helper

/// Glass pill for the custom hotkey recorder (macOS 26+; identity below).
/// Standard SwiftUI controls (sidebar, Form, Stepper, segmented Picker)
/// already pick up the system glass automatically — only this bespoke
/// AppKit pill needs an explicit treatment.
private extension View {
    @ViewBuilder
    func moliGlassPill(cornerRadius: CGFloat = 6) -> some View {
        if #available(macOS 26, *) {
            self.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            self
        }
    }
}

// MARK: - Hotkey Recorder (NSViewRepresentable wrapping AppKit)

private struct HotkeyRecorderRow: View {
    let action: HotkeyAction
    @State private var combo: KeyCombo?

    init(action: HotkeyAction) {
        self.action = action
        _combo = State(initialValue: HotkeyManager.shared.combo(for: action))
    }

    var body: some View {
        LabeledContent(action.title) {
            HStack {
                HotkeyRecorderView(combo: combo, onCapture: setCombo)
                    .moliGlassPill()
                Button(L10n.text(.clearShortcut)) { setCombo(nil) }
                    .disabled(combo == nil)
                    .accessibilityLabel("\(L10n.text(.clearShortcut)) · \(action.title)")
            }
        }
    }

    private func setCombo(_ combo: KeyCombo?) {
        self.combo = combo
        HotkeyManager.shared.setCombo(combo, for: action)
    }
}

private struct HotkeyRecorderView: NSViewRepresentable {
    let combo: KeyCombo?
    let onCapture: (KeyCombo?) -> Void

    func makeNSView(context: Context) -> HotkeyRecorderButton {
        let button = HotkeyRecorderButton(combo: combo)
        button.onBeginRecording = { HotkeyManager.shared.pauseAll() }
        button.onCancelRecording = { HotkeyManager.shared.resumeAll() }
        return button
    }

    func updateNSView(_ nsView: HotkeyRecorderButton, context: Context) {
        nsView.onCapture = onCapture
        nsView.setCombo(combo)
    }
}

/// AppKit-based hotkey recorder button with visual recording-state feedback.
/// Uses Carbon key codes for HotKey library compatibility. This is a legitimate
/// self-drawn control — AppKit ships no shortcut recorder.
private final class HotkeyRecorderButton: NSButton {
    var onBeginRecording: (() -> Void)?
    var onCapture: ((KeyCombo?) -> Void)?
    var onCancelRecording: (() -> Void)?

    private var combo: KeyCombo?
    private var isRecording = false
    private var widthConstraint: NSLayoutConstraint?

    init(combo: KeyCombo?) {
        self.combo = combo
        super.init(frame: .zero)
        bezelStyle = .regularSquare
        isBordered = false
        wantsLayer = true
        applyBaseStyle()
        toolTip = L10n.text(.hotkeyRecorderHint)

        target = self
        action = #selector(startRecording)

        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: 24).isActive = true

        updateTitle()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBaseStyle()
        if isRecording {
            layer?.borderColor = MoliDesign.accent.cgColor
            layer?.borderWidth = 2
        }
        updateTitle()
    }

    private func applyBaseStyle() {
        layer?.cornerRadius = 6
        if #available(macOS 26, *) {
            // The SwiftUI glass pill behind this button provides the surface;
            // stay clear so the refraction shows through.
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderWidth = 0
        } else {
            layer?.backgroundColor = MoliDesign.cardElevated.cgColor
            layer?.borderWidth = 0.5
            layer?.borderColor = MoliDesign.hairline.cgColor
        }
    }

    @objc private func startRecording() {
        if !isRecording {
            onBeginRecording?()
        }
        isRecording = true
        // Visual feedback: accent border highlight
        layer?.borderColor = MoliDesign.accent.cgColor
        layer?.borderWidth = 2
        updateTitle()
        window?.makeFirstResponder(self)
    }

    override func resignFirstResponder() -> Bool {
        if isRecording {
            isRecording = false
            resetBorder()
            updateTitle()
            onCancelRecording?()
        }
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            super.keyDown(with: event)
            return
        }

        switch event.keyCode {
        case 53: // Escape
            isRecording = false
            resetBorder()
            updateTitle()
            onCancelRecording?()
            return
        case 51, 117: // Delete / Forward Delete
            combo = nil
            isRecording = false
            resetBorder()
            updateTitle()
            onCapture?(nil)
            return
        default:
            break
        }

        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let allowedModifiers = modifiers.intersection([.command, .option, .control, .shift])
        guard !allowedModifiers.isEmpty else {
            NSSound.beep()
            return
        }

        let combo = KeyCombo(carbonKeyCode: UInt32(event.keyCode), carbonModifiers: allowedModifiers.carbonFlags)
        self.combo = combo
        isRecording = false
        resetBorder()
        updateTitle()
        onCapture?(combo)
    }

    private func resetBorder() {
        if #available(macOS 26, *) {
            layer?.borderWidth = 0
        } else {
            layer?.borderColor = MoliDesign.hairline.cgColor
            layer?.borderWidth = 0.5
        }
    }

    private func updateTitle() {
        let text = isRecording ? L10n.text(.pressShortcut) : (combo?.description ?? L10n.text(.recordShortcut))
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center

        let attributedTitle = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 12, weight: .regular),
            .foregroundColor: isRecording ? MoliDesign.accent : MoliDesign.secondaryText,
            .paragraphStyle: paragraph,
        ])
        self.attributedTitle = attributedTitle

        let size = attributedTitle.size()
        widthConstraint?.isActive = false
        widthConstraint = widthAnchor.constraint(equalToConstant: max(60, size.width + 16))
        widthConstraint?.isActive = true
    }

    func setCombo(_ combo: KeyCombo?) {
        guard self.combo != combo else { return }
        self.combo = combo
        if isRecording {
            isRecording = false
            resetBorder()
        }
        updateTitle()
    }
}
