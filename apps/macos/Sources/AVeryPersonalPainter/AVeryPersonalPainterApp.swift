import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// Safe `NSWindowDelegate` for the single main studio window: intercepts close requests ONCE
/// cleanly via a non-blocking sheet modal when unsaved changes exist, forwards lifecycle events
/// to SwiftUI's original delegate, and prevents fragile close-button target overrides or reentry.
@MainActor
final class MainStudioWindowDelegate: NSObject, NSWindowDelegate {
    private weak var appDelegate: StudioAppDelegate?
    private weak var forwardedDelegate: (any NSWindowDelegate)?
    private var isHandlingClose: Bool = false
    private var allowImmediateClose: Bool = false

    init(appDelegate: StudioAppDelegate, forwarding original: (any NSWindowDelegate)?) {
        self.appDelegate = appDelegate
        if let original, !(original is MainStudioWindowDelegate) {
            self.forwardedDelegate = original
        }
        super.init()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if allowImmediateClose {
            return true
        }
        if isHandlingClose {
            return false
        }
        guard let appDelegate, let model = appDelegate.studioModel else {
            return forwardedDelegate?.windowShouldClose?(sender) ?? true
        }

        if !model.hasUnsavedChanges {
            allowImmediateClose = true
            appDelegate.finalizeCloseOfMainStudioWindow()
            return true
        }

        isHandlingClose = true
        StudioFilePanels.confirmDiscardOrSaveSheet(for: sender, model: model) { [weak self, weak sender, weak appDelegate] shouldClose in
            guard let self, let sender else { return }
            self.isHandlingClose = false
            guard shouldClose else { return }
            self.allowImmediateClose = true
            appDelegate?.studioModel?.hasUnsavedChanges = false
            appDelegate?.finalizeCloseOfMainStudioWindow()
            sender.close()
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        forwardedDelegate?.windowWillClose?(notification)
    }

    func windowDidBecomeKey(_ notification: Notification) {
        forwardedDelegate?.windowDidBecomeKey?(notification)
    }

    func windowDidResignKey(_ notification: Notification) {
        forwardedDelegate?.windowDidResignKey?(notification)
    }

    func windowDidResize(_ notification: Notification) {
        forwardedDelegate?.windowDidResize?(notification)
    }

    func windowDidMove(_ notification: Notification) {
        forwardedDelegate?.windowDidMove?(notification)
    }

    func windowDidEnterFullScreen(_ notification: Notification) {
        forwardedDelegate?.windowDidEnterFullScreen?(notification)
    }

    func windowDidExitFullScreen(_ notification: Notification) {
        forwardedDelegate?.windowDidExitFullScreen?(notification)
    }
}

@MainActor
final class StudioAppDelegate: NSObject, NSApplicationDelegate {
    weak var studioModel: StudioModel? {
        didSet {
            if let model = studioModel {
                if referencePanelController == nil {
                    referencePanelController = ReferencePanelController(model: model)
                }
                if aboutWindowController == nil {
                    aboutWindowController = AboutWindowController(model: model)
                }
            }
            flushEarlyOpenURLsIntoModel()
        }
    }

    /// Explicitly tracks the single main studio window so auxiliary windows ("about*", "reference*")
    /// can never hijack window styling, metadata, or close/save prompts.
    weak var mainStudioWindow: NSWindow?

    /// Dedicated non-activating floating `NSPanel` controller for the Reference Image.
    private var referencePanelController: ReferencePanelController?

    /// Dedicated translucent Liquid Glass `NSWindow` controller for the About window.
    private var aboutWindowController: AboutWindowController?

    /// Retained `NSWindowDelegate` installed once on the main studio window.
    private var mainWindowDelegate: MainStudioWindowDelegate?

    /// Notification observers tracking `NSText` editing focus for smart `⌘Z` / `⇧⌘Z` menu routing.
    private var textBeginObserver: NSObjectProtocol?
    private var textEndObserver: NSObjectProtocol?

    /// Holds `.avpp` URLs only if macOS delivers `application(_:open:)` before `studioModel` is attached.
    private var earlyOpenURLs: [URL] = []

    func isAuxiliaryWindow(_ window: NSWindow) -> Bool {
        if window is NSPanel {
            return true
        }
        guard let raw = window.identifier?.rawValue else { return false }
        return raw.hasPrefix("about") || raw.hasPrefix("reference")
    }

    func registerMainStudioWindow(_ window: NSWindow) {
        guard !isAuxiliaryWindow(window) else { return }
        mainStudioWindow = window
        installMainWindowDelegateIfNeeded(on: window)
        configureMainWindow(theme: studioModel?.studioTheme ?? .lightStone)
    }

    private func installMainWindowDelegateIfNeeded(on window: NSWindow) {
        guard !(window.delegate is MainStudioWindowDelegate) else { return }
        let delegate = MainStudioWindowDelegate(appDelegate: self, forwarding: window.delegate)
        mainWindowDelegate = delegate
        window.delegate = delegate
    }

    private func resolvedMainStudioWindow() -> NSWindow? {
        if let mainStudioWindow, !isAuxiliaryWindow(mainStudioWindow) {
            return mainStudioWindow
        }
        let discovered = NSApplication.shared.windows.first { win in
            !isAuxiliaryWindow(win)
        }
        if let discovered {
            mainStudioWindow = discovered
            installMainWindowDelegateIfNeeded(on: discovered)
        }
        return discovered
    }

    func openReferencePanel() {
        guard let model = studioModel else { return }
        if referencePanelController == nil {
            referencePanelController = ReferencePanelController(model: model)
        }
        referencePanelController?.showOrFront(relativeTo: resolvedMainStudioWindow())
    }

    func openAboutWindow() {
        guard let model = studioModel else { return }
        if aboutWindowController == nil {
            aboutWindowController = AboutWindowController(model: model)
        }
        aboutWindowController?.showOrFront(relativeTo: resolvedMainStudioWindow())
    }

    func finalizeCloseOfMainStudioWindow() {
        studioModel?.prepareForCleanTermination()
        referencePanelController?.close()
        aboutWindowController?.close()
        for aux in NSApplication.shared.windows where isAuxiliaryWindow(aux) {
            aux.close()
        }
    }

    private func flushEarlyOpenURLsIntoModel() {
        guard !earlyOpenURLs.isEmpty, let model = studioModel else { return }
        let queued = earlyOpenURLs
        earlyOpenURLs.removeAll()
        model.enqueueOpenDocumentURLs(queued)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = false
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
        installTextFieldEditingObservers()
        flushEarlyOpenURLsIntoModel()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.configureMainWindow(theme: self.studioModel?.studioTheme ?? .lightStone)
        }
    }

    private func installTextFieldEditingObservers() {
        guard textBeginObserver == nil else { return }
        textBeginObserver = NotificationCenter.default.addObserver(
            forName: NSText.didBeginEditingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.studioModel?.isEditingTextField = true
            }
        }
        textEndObserver = NotificationCenter.default.addObserver(
            forName: NSText.didEndEditingNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.studioModel?.isEditingTextField = false
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let avppURLs = urls.filter { $0.isFileURL && $0.pathExtension.lowercased() == "avpp" }
        guard !avppURLs.isEmpty else { return }

        guard let model = studioModel else {
            earlyOpenURLs.append(contentsOf: avppURLs)
            return
        }

        guard model.engineBridge.isAttached else {
            model.enqueueOpenDocumentURLs(avppURLs)
            return
        }

        // Warm open while engine is already attached: guard unsaved changes with a non-blocking sheet.
        StudioFilePanels.confirmDiscardOrSave(model: model) { shouldProceed in
            guard shouldProceed else { return }
            Task { @MainActor in
                for url in avppURLs {
                    _ = await model.loadDocumentAsync(from: url)
                }
            }
        }
    }

    func configureMainWindow(theme: StudioThemeChoice) {
        referencePanelController?.updateTheme(theme)
        aboutWindowController?.updateTheme(theme)
        guard let window = resolvedMainStudioWindow() else { return }
        if !window.styleMask.contains(.fullSizeContentView) {
            window.styleMask.insert(.fullSizeContentView)
        }
        if window.titleVisibility != .hidden {
            window.titleVisibility = .hidden
        }
        if !window.titlebarAppearsTransparent {
            window.titlebarAppearsTransparent = true
        }
        if window.titlebarSeparatorStyle != .none {
            window.titlebarSeparatorStyle = .none
        }
        if window.isMovableByWindowBackground {
            window.isMovableByWindowBackground = false
        }
        if window.tabbingMode != .disallowed {
            window.tabbingMode = .disallowed
        }
        if window.isOpaque {
            window.isOpaque = false
        }
        if !window.hasShadow {
            window.hasShadow = true
        }
        if window.backgroundColor != .clear {
            window.backgroundColor = .clear
        }
        let targetAppearanceName: NSAppearance.Name = theme == .lightStone ? .aqua : .darkAqua
        if window.appearance?.name != targetAppearanceName {
            window.appearance = NSAppearance(named: targetAppearanceName)
        }
        installMainWindowDelegateIfNeeded(on: window)
        if let model = studioModel {
            updateMainWindowMetadata(
                title: model.documentDisplayTitle,
                isEdited: model.hasUnsavedChanges,
                representedURL: model.currentDocumentURL
            )
        }
        if !window.isKeyWindow && NSApplication.shared.keyWindow == nil {
            window.makeKeyAndOrderFront(nil)
        }
    }

    /// Routes `⌘W` cleanly: closes an auxiliary key window directly ("Acerca de" / "Imagen de referencia"),
    /// or triggers `performClose(nil)` on the main studio window so `MainStudioWindowDelegate` guards it once.
    func performCloseActiveWindow() {
        if let keyWindow = NSApplication.shared.keyWindow, isAuxiliaryWindow(keyWindow) {
            keyWindow.performClose(nil)
            return
        }
        resolvedMainStudioWindow()?.performClose(nil)
    }

    func updateMainWindowMetadata(title: String, isEdited: Bool, representedURL: URL?) {
        guard let window = resolvedMainStudioWindow() else { return }
        if window.title != title {
            window.title = title
        }
        if window.isDocumentEdited != isEdited {
            window.isDocumentEdited = isEdited
        }
        if window.representedURL != representedURL {
            window.representedURL = representedURL
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model = studioModel else {
            return .terminateNow
        }
        guard model.hasUnsavedChanges else {
            finalizeCloseOfMainStudioWindow()
            return .terminateNow
        }
        if let hostWindow = resolvedMainStudioWindow() {
            StudioFilePanels.confirmDiscardOrSaveSheet(for: hostWindow, model: model) { [weak self] shouldQuit in
                if shouldQuit {
                    self?.studioModel?.hasUnsavedChanges = false
                    self?.finalizeCloseOfMainStudioWindow()
                }
                sender.reply(toApplicationShouldTerminate: shouldQuit)
            }
            return .terminateLater
        }
        guard StudioFilePanels.confirmDiscardOrSaveHeadlessIfNeeded(model: model) else {
            return .terminateCancel
        }
        finalizeCloseOfMainStudioWindow()
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let obs = textBeginObserver {
            NotificationCenter.default.removeObserver(obs)
            textBeginObserver = nil
        }
        if let obs = textEndObserver {
            NotificationCenter.default.removeObserver(obs)
            textEndObserver = nil
        }
        studioModel?.prepareForCleanTermination()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

/// Captures the exact AppKit `NSWindow` hosting the main studio view without touching auxiliary windows.
fileprivate struct MainStudioWindowRegistrar: NSViewRepresentable {
    let onWindowAttached: @MainActor (NSWindow) -> Void

    final class RegistrarNSView: NSView {
        var onWindowAttached: (@MainActor (NSWindow) -> Void)?
        private weak var registeredWindow: NSWindow?

        func registerWindowIfNeeded(_ window: NSWindow?) {
            guard let window, window !== registeredWindow else { return }
            registeredWindow = window
            onWindowAttached?(window)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            registerWindowIfNeeded(window)
        }
    }

    func makeNSView(context: Context) -> RegistrarNSView {
        let view = RegistrarNSView(frame: .zero)
        view.onWindowAttached = onWindowAttached
        return view
    }

    func updateNSView(_ nsView: RegistrarNSView, context: Context) {
        nsView.onWindowAttached = onWindowAttached
        nsView.registerWindowIfNeeded(nsView.window)
    }
}

/// Dedicated native AppKit `NSWindow` controller for `Acerca de AVeryPersonalPainter`.
/// Using native `NSWindow` + `NSHostingController` (matching `ReferencePanelController`) guarantees
/// gleaming standard macOS traffic-light close/minimize buttons over translucent Liquid Glass
/// without SwiftUI's secondary-scene titlebar wrapper hiding them, and never touches `mainStudioWindow`.
@MainActor
final class AboutWindowController: NSObject, NSWindowDelegate {
    private let model: StudioModel
    private var window: NSWindow?
    private var hasPositionedInitially: Bool = false

    init(model: StudioModel) {
        self.model = model
        super.init()
    }

    func showOrFront(relativeTo mainWindow: NSWindow? = nil) {
        let targetWindow = ensureWindow()
        syncAppearance(on: targetWindow, theme: model.studioTheme)
        if !hasPositionedInitially {
            positionWindow(targetWindow, centeredOver: mainWindow)
            hasPositionedInitially = true
        }
        targetWindow.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    func close() {
        window?.close()
    }

    func updateTheme(_ theme: StudioThemeChoice) {
        guard let window else { return }
        syncAppearance(on: window, theme: theme)
    }

    private func ensureWindow() -> NSWindow {
        if let existing = window {
            return existing
        }

        let size = NSSize(width: 560, height: 492)
        let styleMask: NSWindow.StyleMask = [
            .titled,
            .closable,
            .miniaturizable,
            .fullSizeContentView,
        ]
        let created = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        created.title = StudioL10n.string("Acerca de AVeryPersonalPainter")
        created.identifier = NSUserInterfaceItemIdentifier("about-window")
        created.titleVisibility = .hidden
        created.titlebarAppearsTransparent = true
        created.titlebarSeparatorStyle = .none
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.isMovableByWindowBackground = true
        created.isRestorable = false
        created.tabbingMode = .disallowed
        created.isReleasedWhenClosed = false
        created.delegate = self

        let hosting = NSHostingController(rootView: AboutView(model: model))
        hosting.sizingOptions = []
        created.contentViewController = hosting
        created.setContentSize(size)
        syncAppearance(on: created, theme: model.studioTheme)
        window = created
        return created
    }

    private func syncAppearance(on targetWindow: NSWindow, theme: StudioThemeChoice) {
        if targetWindow.isOpaque {
            targetWindow.isOpaque = false
        }
        if targetWindow.backgroundColor != .clear {
            targetWindow.backgroundColor = .clear
        }
        if !targetWindow.titlebarAppearsTransparent {
            targetWindow.titlebarAppearsTransparent = true
        }
        if targetWindow.titlebarSeparatorStyle != .none {
            targetWindow.titlebarSeparatorStyle = .none
        }
        if !targetWindow.hasShadow {
            targetWindow.hasShadow = true
        }
        targetWindow.standardWindowButton(.closeButton)?.isHidden = false
        targetWindow.standardWindowButton(.miniaturizeButton)?.isHidden = false
        targetWindow.standardWindowButton(.zoomButton)?.isHidden = false
        let targetAppearanceName: NSAppearance.Name = theme == .lightStone ? .aqua : .darkAqua
        if targetWindow.appearance?.name != targetAppearanceName {
            targetWindow.appearance = NSAppearance(named: targetAppearanceName)
        }
    }

    private func positionWindow(_ targetWindow: NSWindow, centeredOver mainWindow: NSWindow?) {
        let frameSize = targetWindow.frame.size
        let visible = mainWindow?.screen?.visibleFrame ?? NSScreen.main?.visibleFrame
        let anchor = mainWindow?.frame ?? visible

        guard let anchor else {
            targetWindow.center()
            return
        }

        var x = anchor.midX - frameSize.width * 0.5
        var y = anchor.midY - frameSize.height * 0.5
        if let visible {
            let margin: CGFloat = 16
            x = min(max(x, visible.minX + margin), max(visible.minX + margin, visible.maxX - frameSize.width - margin))
            y = min(max(y, visible.minY + margin), max(visible.minY + margin, visible.maxY - frameSize.height - margin))
        }
        targetWindow.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }
}

@main
struct AVeryPersonalPainterApp: App {
    @NSApplicationDelegateAdaptor(StudioAppDelegate.self) private var appDelegate
    private let model: StudioModel

    init() {
        let studioModel = StudioModel(
            userDefaults: .standard,
            recentDocumentsStore: nil,
            autosaveManager: nil,
            toolMemoryDebounceInterval: .milliseconds(275),
            systemRecentDocumentRecorder: nil,
            engineBridge: EngineBridge()
        )
        self.model = studioModel
        appDelegate.studioModel = studioModel
        studioModel.onThemeChanged = { [weak appDelegate] theme in
            appDelegate?.configureMainWindow(theme: theme)
        }
        studioModel.onWindowMetadataChanged = { [weak appDelegate, weak studioModel] title, isEdited in
            appDelegate?.updateMainWindowMetadata(
                title: title,
                isEdited: isEdited,
                representedURL: studioModel?.currentDocumentURL
            )
        }
        studioModel.onOpenReferencePanelRequested = { [weak appDelegate] in
            appDelegate?.openReferencePanel()
        }
        studioModel.onOpenAboutWindow = { [weak appDelegate] in
            appDelegate?.openAboutWindow()
        }
    }

    var body: some Scene {
        Window("AVeryPersonalPainter", id: "studio") {
            StudioView(model: model)
                .background(
                    MainStudioWindowRegistrar { window in
                        appDelegate.registerMainStudioWindow(window)
                    }
                    .frame(width: 0, height: 0)
                )
                .onAppear {
                    appDelegate.studioModel = model
                    appDelegate.configureMainWindow(theme: model.studioTheme)
                }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .commands {
            AppAndEditingCommands(model: model, appDelegate: appDelegate)
            StudioToolsAndHelpCommands(model: model)
        }
    }
}

fileprivate struct AppAndEditingCommands: Commands {
    let model: StudioModel
    let appDelegate: StudioAppDelegate

    var body: some Commands {
        // MARK: AVeryPersonalPainter (App Menu)
        CommandGroup(replacing: .appInfo) {
            Button(StudioL10n.string("Acerca de AVeryPersonalPainter")) {
                appDelegate.openAboutWindow()
            }
        }

        CommandGroup(replacing: .appSettings) {
            Button(ShortcutsCatalog.entry(for: .preferences).menuTitle) {
                model.openPreferences()
            }
            .studioKeyboardShortcut(.preferences)
        }

        // MARK: Archivo
        CommandGroup(replacing: .newItem) {
            Button(ShortcutsCatalog.entry(for: .newDocument).menuTitle) {
                model.isNewDocumentSheetOpen = true
            }
            .studioKeyboardShortcut(.newDocument)

            Button(ShortcutsCatalog.entry(for: .openDocument).menuTitle) {
                StudioFilePanels.openAvppDocument(model: model)
            }
            .studioKeyboardShortcut(.openDocument)

            Menu(StudioL10n.string("Abrir reciente")) {
                if model.recentDocumentURLs.isEmpty {
                    Button(StudioL10n.string("Sin obras recientes")) {}
                        .disabled(true)
                } else {
                    ForEach(model.recentDocumentURLs, id: \.self) { url in
                        Button(url.deletingPathExtension().lastPathComponent) {
                            StudioFilePanels.openRecentDocument(url: url, model: model)
                        }
                    }
                    Divider()
                    Button(StudioL10n.string("Limpiar recientes")) {
                        model.clearRecentDocuments()
                    }
                }
            }
        }

        CommandGroup(replacing: .saveItem) {
            Button(ShortcutsCatalog.entry(for: .saveDocument).menuTitle) {
                StudioFilePanels.saveAvppDocument(model: model, forceSaveAs: false)
            }
            .studioKeyboardShortcut(.saveDocument)

            Button(ShortcutsCatalog.entry(for: .saveDocumentAs).menuTitle) {
                StudioFilePanels.saveAvppDocument(model: model, forceSaveAs: true)
            }
            .studioKeyboardShortcut(.saveDocumentAs)

            Button(StudioL10n.string("Volver a lo guardado")) {
                StudioFilePanels.revertToSavedDocument(model: model)
            }
            .disabled(model.currentDocumentURL == nil || !model.hasUnsavedChanges)

            Divider()

            Button(ShortcutsCatalog.entry(for: .exportImage).menuTitle) {
                model.isExportImageSheetOpen = true
            }
            .studioKeyboardShortcut(.exportImage)

            Button(ShortcutsCatalog.entry(for: .importImage).menuTitle) {
                StudioFilePanels.importImage(model: model)
            }
            .studioKeyboardShortcut(.importImage)

            Divider()

            Button(ShortcutsCatalog.entry(for: .closeWindow).menuTitle) {
                appDelegate.performCloseActiveWindow()
            }
            .studioKeyboardShortcut(.closeWindow)
        }

        CommandGroup(replacing: .printItem) {
            Button(ShortcutsCatalog.entry(for: .printArtwork).menuTitle) {
                ArtworkPrinting.print(model: model)
            }
            .studioKeyboardShortcut(.printArtwork)
        }

        // MARK: Edición
        CommandGroup(replacing: .undoRedo) {
            Button(ShortcutsCatalog.entry(for: .undo).menuTitle) {
                if let textView = NSApplication.shared.keyWindow?.firstResponder as? NSText {
                    if let um = textView.undoManager, um.canUndo {
                        um.undo()
                    } else {
                        NSApplication.shared.sendAction(Selector(("undo:")), to: nil, from: nil)
                    }
                } else {
                    model.undo()
                }
            }
            .studioKeyboardShortcut(.undo)
            .disabled(!model.canUndo && !model.isEditingTextField)

            Button(ShortcutsCatalog.entry(for: .redo).menuTitle) {
                if let textView = NSApplication.shared.keyWindow?.firstResponder as? NSText {
                    if let um = textView.undoManager, um.canRedo {
                        um.redo()
                    } else {
                        NSApplication.shared.sendAction(Selector(("redo:")), to: nil, from: nil)
                    }
                } else {
                    model.redo()
                }
            }
            .studioKeyboardShortcut(.redo)
            .disabled(!model.canRedo && !model.isEditingTextField)
        }

        CommandGroup(after: .undoRedo) {
            Divider()

            Button(StudioL10n.string("Limpiar capa activa")) {
                model.clearCanvas()
            }

            Divider()

            Button(ShortcutsCatalog.entry(for: .selectRegion).menuTitle) {
                model.beginSelection(.rectangle)
            }
            .studioKeyboardShortcut(.selectRegion)

            Button(StudioL10n.string("Selección con lazo")) {
                model.beginSelection(.lasso)
            }

            Button(StudioL10n.string("Seleccionar todo el pliego")) {
                model.selectWholeSheet()
            }

            Button(StudioL10n.string("Pegar imagen en una capa")) {
                StudioFilePanels.pasteImage(model: model)
            }

            Button(StudioL10n.string("Añadir papel alrededor…")) {
                StudioFilePanels.extendSheet(model: model)
            }
        }

        // MARK: Visualización (Native macOS View Menu — Zero Duplicate "Vista")
        CommandGroup(after: .toolbar) {
            Button(ShortcutsCatalog.entry(for: .zoomIn).menuTitle) {
                model.zoomIn()
            }
            .studioKeyboardShortcut(.zoomIn)

            Button(ShortcutsCatalog.entry(for: .zoomOut).menuTitle) {
                model.zoomOut()
            }
            .studioKeyboardShortcut(.zoomOut)

            Button(ShortcutsCatalog.entry(for: .fitToWindow).menuTitle) {
                model.resetCamera()
            }
            .studioKeyboardShortcut(.fitToWindow)

            Button(ShortcutsCatalog.entry(for: .actualSize).menuTitle) {
                model.zoomToActualSize()
            }
            .studioKeyboardShortcut(.actualSize)

            Divider()

            Button(ShortcutsCatalog.entry(for: .rotateLeft15).menuTitle) {
                model.rotateBy(degrees: -15.0)
            }
            .studioKeyboardShortcut(.rotateLeft15)

            Button(ShortcutsCatalog.entry(for: .rotateRight15).menuTitle) {
                model.rotateBy(degrees: 15.0)
            }
            .studioKeyboardShortcut(.rotateRight15)

            Button(ShortcutsCatalog.entry(for: .resetRotation).menuTitle) {
                model.resetRotation()
            }
            .studioKeyboardShortcut(.resetRotation)

            Button(ShortcutsCatalog.entry(for: .toggleFlipX).menuTitle) {
                model.toggleFlipX()
            }
            .studioKeyboardShortcut(.toggleFlipX)

            Divider()

            Menu(StudioL10n.string("Tema del estudio")) {
                ForEach(StudioThemeChoice.allCases) { theme in
                    ThemeMenuToggle(theme: theme, model: model)
                }
            }

            Menu(StudioL10n.string("Disposición del estudio")) {
                Toggle(StudioL10n.string("Diestro (útiles izq. · estudio der.)"), isOn: Binding(
                    get: { model.handedness == .rightHanded },
                    set: { if $0 { model.handedness = .rightHanded } }
                ))
                Toggle(StudioL10n.string("Zurdo (estudio izq. · útiles der.)"), isOn: Binding(
                    get: { model.handedness == .leftHanded },
                    set: { if $0 { model.handedness = .leftHanded } }
                ))
            }

            Toggle(StudioL10n.string("Mapa de humedad"), isOn: Binding(
                get: { model.renderMoistureMap },
                set: { model.renderMoistureMap = $0 }
            ))

            Divider()

            Button(ShortcutsCatalog.entry(for: .referenceImagePanel).menuTitle) {
                model.openReferencePanel()
            }
            .studioKeyboardShortcut(.referenceImagePanel)

            Toggle(ShortcutsCatalog.entry(for: .toggleFocusMode).menuTitle, isOn: Binding(
                get: { model.isFocusMode },
                set: { _ in model.toggleFocusMode() }
            ))
            .studioKeyboardShortcut(.toggleFocusMode)

            Toggle(StudioL10n.string("Barra inferior"), isOn: Binding(
                get: { model.chrome.showBottomRibbon },
                set: { model.chrome.showBottomRibbon = $0 }
            ))

            Toggle(StudioL10n.string("HUD de telemetría"), isOn: Binding(
                get: { model.showTelemetryHUD },
                set: { model.showTelemetryHUD = $0 }
            ))
        }
    }
}

fileprivate struct StudioToolsAndHelpCommands: Commands {
    let model: StudioModel

    var body: some Commands {
        // MARK: Ayudas (on-screen guides, never painted)
        CommandMenu(StudioL10n.string("Ayudas")) {
            Picker(StudioL10n.string("Simetría"), selection: Binding(
                get: { model.drawingAids.symmetry },
                set: { model.drawingAids.symmetry = $0 }
            )) {
                ForEach(StrokeSymmetryChoice.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu)

            Picker(StudioL10n.string("Perspectiva"), selection: Binding(
                get: { model.drawingAids.perspective },
                set: { model.drawingAids.perspective = $0 }
            )) {
                ForEach(PerspectiveGuideChoice.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.menu)

            Toggle(StudioL10n.string("Mover puntos de fuga"), isOn: Binding(
                get: { model.drawingAids.isEditingPerspective },
                set: { model.drawingAids.isEditingPerspective = $0 }
            ))
            .disabled(model.drawingAids.perspective == .off)

            Button(StudioL10n.string("Restablecer puntos de fuga")) {
                model.drawingAids.resetVanishingPoints()
            }
            .disabled(model.drawingAids.perspective == .off)
        }

        // MARK: Capas
        CommandMenu(StudioL10n.string("Capas")) {
            Button(ShortcutsCatalog.entry(for: .newLayer).menuTitle) {
                model.addLayer()
            }
            .studioKeyboardShortcut(.newLayer)

            Button(ShortcutsCatalog.entry(for: .duplicateLayer).menuTitle) {
                model.duplicateActiveLayer()
            }
            .studioKeyboardShortcut(.duplicateLayer)
            .disabled(model.layers.isEmpty)

            Button(StudioL10n.string("Eliminar capa activa")) {
                model.deleteActiveLayer()
            }
            .disabled(model.layers.count <= 1)

            Button(ShortcutsCatalog.entry(for: .mergeLayerDown).menuTitle) {
                model.mergeActiveLayerDown()
            }
            .studioKeyboardShortcut(.mergeLayerDown)
            .disabled(model.activeLayerIndex <= 0)

            Divider()

            Button(StudioL10n.string("Subir capa")) {
                model.moveActiveLayer(delta: 1)
            }
            .disabled(model.activeLayerIndex >= model.layers.count - 1)

            Button(StudioL10n.string("Bajar capa")) {
                model.moveActiveLayer(delta: -1)
            }
            .disabled(model.activeLayerIndex <= 0)

            Divider()

            Button(model.activeLayer?.visible == false ? StudioL10n.string("Mostrar capa activa") : StudioL10n.string("Ocultar capa activa")) {
                model.toggleActiveLayerVisibility()
            }
            .disabled(model.activeLayer == nil)

            Button(model.activeLayer?.locked == true ? StudioL10n.string("Desbloquear capa activa") : StudioL10n.string("Bloquear capa activa")) {
                model.toggleActiveLayerLock()
            }
            .disabled(model.activeLayer == nil)

            Divider()

            Button(ShortcutsCatalog.entry(for: .dryInstantly).menuTitle) {
                model.dryInstantly()
            }
            .studioKeyboardShortcut(.dryInstantly)

            Button(StudioL10n.string("Humedecer toda la capa")) {
                model.wetEntireSupport()
            }
        }

        // MARK: Útiles (20 Curated Physical Studio Instruments)
        CommandMenu(StudioL10n.string("Útiles")) {
            Button(ShortcutsCatalog.entry(for: .toggleBrushGallery).menuTitle) {
                model.toggleBrushGallery()
            }

            Button(StudioL10n.string("Dinámica del útil…")) {
                if model.isFocusMode {
                    model.isFocusMode = false
                }
                model.isBrushDynamicsPopoverOpen = true
            }

            Divider()

            Button(StudioL10n.string("Guardar pincel actual…")) {
                StudioFilePanels.saveCurrentBrush(model: model)
            }

            Menu(StudioL10n.string("Mis pinceles")) {
                ForEach(model.brushSettings.customBrushes) { brush in
                    Button(brush.name) { model.brushSettings.applyCustomBrush(brush) }
                }
                Divider()
                Menu(StudioL10n.string("Eliminar pincel")) {
                    ForEach(model.brushSettings.customBrushes) { brush in
                        Button(brush.name) { model.brushSettings.deleteCustomBrush(id: brush.id) }
                    }
                }
            }
            .disabled(model.brushSettings.customBrushes.isEmpty)

            Divider()

            Menu(StudioL10n.string("Acuarela · \(ToolChoice.watercolorTools.count)")) {
                ForEach(ToolChoice.watercolorTools) { tool in
                    ToolMenuToggle(tool: tool, model: model)
                }
            }

            Menu(StudioL10n.string("Gouache y Tinta · \(ToolChoice.gouacheInkTools.count)")) {
                ForEach(ToolChoice.gouacheInkTools) { tool in
                    ToolMenuToggle(tool: tool, model: model)
                }
            }

            Menu(StudioL10n.string("Grafito y Secos · \(ToolChoice.dryMediaTools.count)")) {
                ForEach(ToolChoice.dryMediaTools) { tool in
                    ToolMenuToggle(tool: tool, model: model)
                }
            }

            Menu(StudioL10n.string("Reserva · \(ToolChoice.maskingTools.count)")) {
                ForEach(ToolChoice.maskingTools) { tool in
                    ToolMenuToggle(tool: tool, model: model)
                }
            }

            Divider()

            Button(ShortcutsCatalog.entry(for: .increaseBrushSize).menuTitle) {
                model.adjustBrushSize(byMultiplier: 1.15)
            }

            Button(ShortcutsCatalog.entry(for: .decreaseBrushSize).menuTitle) {
                model.adjustBrushSize(byMultiplier: 1.0 / 1.15)
            }

            Button(ShortcutsCatalog.entry(for: .sampleCanvasPhysical).menuTitle) {
                model.requestPhysicalCanvasSample()
            }
            .studioKeyboardShortcut(.sampleCanvasPhysical)

            Divider()

            Menu(StudioL10n.string("Estabilización")) {
                Toggle(StudioL10n.string("Directo 1€"), isOn: Binding(
                    get: { model.stabilization == .directOneEuro },
                    set: { if $0 { model.stabilization = .directOneEuro } }
                ))
                Toggle(StudioL10n.string("Suave circular"), isOn: Binding(
                    get: { model.stabilization == .smoothCircular },
                    set: { if $0 { model.stabilization = .smoothCircular } }
                ))
            }
        }

        // MARK: Paleta
        CommandMenu(StudioL10n.string("Paleta")) {
            Button(model.isPaletteUnfolded ? StudioL10n.string("Plegar paleta (P)") : StudioL10n.string("Desplegar paleta (P)")) {
                model.togglePalette()
            }

            Toggle(StudioL10n.string("Fijar paleta"), isOn: Binding(
                get: { model.isPalettePinned },
                set: { model.isPalettePinned = $0 }
            ))

            Menu(StudioL10n.string("Estuche de pigmentos")) {
                ForEach(PigmentSetChoice.allCases) { set in
                    PigmentSetMenuToggle(pigmentSet: set, model: model)
                }
            }

            Divider()

            Button(ShortcutsCatalog.entry(for: .rinseBrush).menuTitle) {
                model.rinseBrush()
            }

            Divider()

            Menu(StudioL10n.string("Modo de mesa de mezcla")) {
                ForEach(MixingTrayModeChoice.allCases) { mode in
                    MixingTrayModeMenuToggle(mode: mode, model: model)
                }
            }

            Button(StudioL10n.string("Limpiar mesa de mezcla")) {
                model.clearMixingTray()
            }
        }

        // MARK: Soporte
        CommandMenu(StudioL10n.string("Soporte")) {
            Menu(StudioL10n.string("Papel de algodón")) {
                ForEach(SupportKindChoice.allCases) { kind in
                    SupportMenuToggle(kind: kind, model: model)
                }
            }

            Divider()

            Toggle(StudioL10n.string("Pausar secado"), isOn: Binding(
                get: { model.dryingPaused },
                set: { model.dryingPaused = $0 }
            ))

            Button(StudioL10n.string("Restablecer inclinación 0°")) {
                model.resetGravity()
            }
        }

        // MARK: Ayuda
        CommandGroup(replacing: .help) {
            Button(ShortcutsCatalog.entry(for: .shortcutsGuide).menuTitle) {
                model.isShortcutsGuideOpen = true
            }
            .studioKeyboardShortcut(.shortcutsGuide)

            Button(StudioL10n.string("Bienvenida al estudio")) {
                model.showWelcome()
            }
        }
    }
}

fileprivate struct ToolMenuToggle: View {
    let tool: ToolChoice
    let model: StudioModel

    var body: some View {
        Toggle(tool.name, isOn: Binding(
            get: { model.selectedTool == tool },
            set: { if $0 { model.selectTool(tool) } }
        ))
    }
}

fileprivate struct ThemeMenuToggle: View {
    let theme: StudioThemeChoice
    let model: StudioModel

    var body: some View {
        Toggle(theme.label, isOn: Binding(
            get: { model.studioTheme == theme },
            set: { if $0 { model.studioTheme = theme } }
        ))
    }
}

fileprivate struct PigmentSetMenuToggle: View {
    let pigmentSet: PigmentSetChoice
    let model: StudioModel

    var body: some View {
        Toggle(pigmentSet.shortLabel, isOn: Binding(
            get: { model.selectedPigmentSet == pigmentSet },
            set: { if $0 { model.selectedPigmentSet = pigmentSet } }
        ))
    }
}

fileprivate struct MixingTrayModeMenuToggle: View {
    let mode: MixingTrayModeChoice
    let model: StudioModel

    var body: some View {
        Toggle(mode.menuLabel, isOn: Binding(
            get: { model.mixingTrayMode == mode },
            set: { if $0 { model.mixingTrayMode = mode } }
        ))
    }
}

fileprivate struct SupportMenuToggle: View {
    let kind: SupportKindChoice
    let model: StudioModel

    var body: some View {
        Toggle(kind.label, isOn: Binding(
            get: { model.supportKind == kind },
            set: { if $0 { model.setSupport(kind: kind) } }
        ))
    }
}
