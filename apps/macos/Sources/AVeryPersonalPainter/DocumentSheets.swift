import AVeryPersonalPainterCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let avppDocument = UTType(exportedAs: "org.averypersonalpainter.document", conformingTo: .data)
}

// MARK: - Native macOS Window-Attached File Sheets, Non-Blocking I/O & Structured Error Alerts

@MainActor
enum StudioFilePanels {
    private static var presentedErrorAlertID: UUID?

    static func resolveMainHostWindow() -> NSWindow? {
        NSApplication.shared.windows.first { win in
            guard !(win is NSPanel) else { return false }
            let raw = win.identifier?.rawValue ?? ""
            return !raw.hasPrefix("about") && !raw.hasPrefix("reference")
        } ?? NSApplication.shared.mainWindow ?? NSApplication.shared.keyWindow
    }

    /// Non-blocking document-sheet unsaved-changes confirmation attached cleanly to `hostWindow`
    /// (with graceful headless fallback when no window exists).
    /// Invokes `completion(true)` if the user saved cleanly or chose to discard, or `completion(false)` if cancelled.
    static func confirmDiscardOrSave(
        model: StudioModel,
        informativeText: String? = nil,
        hostWindow: NSWindow? = nil,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        guard model.hasUnsavedChanges else {
            completion(true)
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = StudioL10n.string("¿Quieres guardar los cambios en «\(model.documentDisplayTitle)»?")
        alert.informativeText = informativeText
            ?? StudioL10n.string("Si continúas sin guardar, perderás los cambios realizados desde el último guardado.")
        alert.addButton(withTitle: StudioL10n.string("Guardar"))
        let discardButton = alert.addButton(withTitle: StudioL10n.string("No guardar"))
        discardButton.hasDestructiveAction = true
        alert.addButton(withTitle: StudioL10n.string("Cancelar"))

        let handleResponse: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            switch response {
            case .alertFirstButtonReturn:
                saveAvppDocument(model: model, forceSaveAs: false) { saved in
                    completion(saved)
                }
            case .alertSecondButtonReturn:
                completion(true)
            default:
                completion(false)
            }
        }

        if let window = hostWindow ?? resolveMainHostWindow() {
            alert.beginSheetModal(for: window) { response in
                Task { @MainActor in
                    handleResponse(response)
                }
            }
        } else {
            handleResponse(alert.runModal())
        }
    }

    static func confirmDiscardOrSaveSheet(
        for hostWindow: NSWindow,
        model: StudioModel,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        confirmDiscardOrSave(
            model: model,
            informativeText: StudioL10n.string("Si cierras sin guardar, perderás los cambios realizados desde el último guardado."),
            hostWindow: hostWindow,
            completion: completion
        )
    }

    /// Headless-only synchronous fallback for rare cases where `applicationShouldTerminate` has no window.
    static func confirmDiscardOrSaveHeadlessIfNeeded(model: StudioModel) -> Bool {
        guard model.hasUnsavedChanges else { return true }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = StudioL10n.string("¿Quieres guardar los cambios en «\(model.documentDisplayTitle)»?")
        alert.informativeText = StudioL10n.string("Si cierras sin guardar, perderás los cambios realizados desde el último guardado.")
        alert.addButton(withTitle: StudioL10n.string("Guardar"))
        let discardButton = alert.addButton(withTitle: StudioL10n.string("No guardar"))
        discardButton.hasDestructiveAction = true
        alert.addButton(withTitle: StudioL10n.string("Cancelar"))

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            if let existing = model.currentDocumentURL {
                return model.saveDocument(to: existing)
            }
            let panel = makeSaveAvppPanel(model: model)
            if panel.runModal() == .OK, let url = panel.url {
                return model.saveDocument(to: url)
            }
            return false
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    static func openAvppDocument(model: StudioModel) {
        confirmDiscardOrSave(model: model) { shouldProceed in
            guard shouldProceed else { return }
            let panel = NSOpenPanel()
            panel.title = StudioL10n.string("Abrir documento AVeryPersonalPainter")
            panel.prompt = StudioL10n.string("Abrir")
            panel.allowedContentTypes = [.avppDocument]
            panel.allowsMultipleSelection = false
            panel.canChooseDirectories = false

            let onSelected: @MainActor (NSApplication.ModalResponse) -> Void = { response in
                guard response == .OK, let url = panel.url else { return }
                Task { @MainActor in
                    _ = await model.loadDocumentAsync(from: url)
                }
            }

            if let hostWindow = resolveMainHostWindow() {
                panel.beginSheetModal(for: hostWindow) { response in
                    Task { @MainActor in
                        onSelected(response)
                    }
                }
            } else {
                onSelected(panel.runModal())
            }
        }
    }

    static func openRecentDocument(url: URL, model: StudioModel) {
        confirmDiscardOrSave(model: model) { shouldProceed in
            guard shouldProceed else { return }
            Task { @MainActor in
                _ = await model.loadDocumentAsync(from: url)
            }
        }
    }

    static func revertToSavedDocument(model: StudioModel) {
        guard let url = model.currentDocumentURL, model.hasUnsavedChanges else { return }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = StudioL10n.string("¿Quieres volver a la última versión guardada de «\(model.documentDisplayTitle)»?")
        alert.informativeText = StudioL10n.string("Se perderán todos los cambios realizados desde el último guardado.")
        let destructiveButton = alert.addButton(withTitle: StudioL10n.string("Volver a lo guardado"))
        destructiveButton.hasDestructiveAction = true
        alert.addButton(withTitle: StudioL10n.string("Cancelar"))

        let handleRevert: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            Task { @MainActor in
                _ = await model.loadDocumentAsync(from: url)
            }
        }

        if let hostWindow = resolveMainHostWindow() {
            alert.beginSheetModal(for: hostWindow) { response in
                Task { @MainActor in
                    handleRevert(response)
                }
            }
        } else {
            handleRevert(alert.runModal())
        }
    }

    static func createNewDocument(
        model: StudioModel,
        preset: CanvasPresetChoice,
        support: SupportKindChoice,
        warmth: Float
    ) {
        confirmDiscardOrSave(model: model) { shouldProceed in
            guard shouldProceed else { return }
            model.createNewDocument(preset: preset, support: support, warmth: warmth)
        }
    }

    static func importImage(model: StudioModel) {
        let panel = NSOpenPanel()
        panel.title = StudioL10n.string("Importar imagen")
        panel.prompt = StudioL10n.string("Importar")
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        let onSelected: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            Task { await model.importImage(from: .file(url), name: url.deletingPathExtension().lastPathComponent) }
        }
        if let hostWindow = resolveMainHostWindow() {
            panel.beginSheetModal(for: hostWindow) { response in
                Task { @MainActor in onSelected(response) }
            }
        } else {
            onSelected(panel.runModal())
        }
    }

    static func pasteImage(model: StudioModel) {
        let board = NSPasteboard.general
        if let urls = board.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingContentsConformToTypes: [UTType.image.identifier]]
        ) as? [URL], let url = urls.first(where: \.isFileURL) {
            Task { await model.importImage(from: .file(url), name: url.deletingPathExtension().lastPathComponent) }
        } else if let data = board.data(forType: .png) ?? board.data(forType: .tiff) {
            Task { await model.importImage(from: .data(data), name: StudioL10n.string("Imagen pegada")) }
        } else {
            model.showToast(message: StudioL10n.string("No hay ninguna imagen copiada"), detail: nil)
        }
    }

    static func saveCurrentBrush(model: StudioModel) {
        let alert = NSAlert()
        alert.messageText = StudioL10n.string("Guardar pincel")
        alert.informativeText = StudioL10n.string(
            "Guarda \(model.selectedTool.name) con su tamaño, agua, carga y dinámica actuales."
        )
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.placeholderString = StudioL10n.string("Nombre del pincel")
        field.stringValue = model.selectedTool.name
        alert.accessoryView = field
        alert.addButton(withTitle: StudioL10n.string("Guardar"))
        alert.addButton(withTitle: StudioL10n.string("Cancelar"))
        alert.window.initialFirstResponder = field
        let handle: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            model.brushSettings.saveCurrentBrush(named: field.stringValue)
        }
        if let hostWindow = resolveMainHostWindow() {
            alert.beginSheetModal(for: hostWindow) { response in
                Task { @MainActor in handle(response) }
            }
        } else {
            handle(alert.runModal())
        }
    }

    static func cropSheetToSelection(model: StudioModel) {
        guard let frame = RegionSelection.cropFrame(
            for: model.regionSelection.transformedBounds,
            canvas: model.activeCanvasSize
        ) else { return }
        confirmSheetSize(
            frame, model: model,
            title: StudioL10n.string("¿Recortar el pliego a \(Int(frame.width)) × \(Int(frame.height)) px?"),
            action: StudioL10n.string("Recortar")
        )
    }

    static func extendSheet(model: StudioModel) {
        let frame = CGRect(origin: .zero, size: model.activeCanvasSize).insetBy(dx: -256, dy: -256)
        guard EngineBridge.validateCustomCanvasDimensions(width: Int(frame.width), height: Int(frame.height)) != nil
        else {
            model.showToast(
                message: StudioL10n.string("El pliego no puede crecer más"),
                detail: StudioL10n.string("El máximo es de 8192 px por lado y 16,7 megapíxeles.")
            )
            return
        }
        confirmSheetSize(
            frame, model: model,
            title: StudioL10n.string("¿Ampliar el pliego a \(Int(frame.width)) × \(Int(frame.height)) px?"),
            action: StudioL10n.string("Ampliar")
        )
    }

    private static func confirmSheetSize(_ frame: CGRect, model: StudioModel, title: String, action: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = StudioL10n.string(
            "Los límites se ajustan a pasos de 64 px. Este cambio no se puede deshacer y vacía el historial."
        )
        alert.addButton(withTitle: action)
        alert.addButton(withTitle: StudioL10n.string("Cancelar"))
        let handle: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            Task { await model.cropSheet(to: frame) }
        }
        if let hostWindow = resolveMainHostWindow() {
            alert.beginSheetModal(for: hostWindow) { response in
                Task { @MainActor in handle(response) }
            }
        } else {
            handle(alert.runModal())
        }
    }

    private static func makeSaveAvppPanel(model: StudioModel) -> NSSavePanel {
        let panel = NSSavePanel()
        panel.title = StudioL10n.string("Guardar obra (.avpp)")
        panel.prompt = StudioL10n.string("Guardar")
        panel.allowedContentTypes = [.avppDocument]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(model.documentDisplayTitle).avpp"
        return panel
    }

    static func saveAvppDocument(
        model: StudioModel,
        forceSaveAs: Bool,
        completion: (@MainActor (Bool) -> Void)? = nil
    ) {
        if !forceSaveAs, let existing = model.currentDocumentURL {
            Task { @MainActor in
                let result = await model.saveDocumentAsync(to: existing)
                if case .success = result {
                    completion?(true)
                } else {
                    completion?(false)
                }
            }
            return
        }

        let panel = makeSaveAvppPanel(model: model)
        let onSelected: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else {
                completion?(false)
                return
            }
            Task { @MainActor in
                let result = await model.saveDocumentAsync(to: url)
                if case .success = result {
                    completion?(true)
                } else {
                    completion?(false)
                }
            }
        }

        if let hostWindow = resolveMainHostWindow() {
            panel.beginSheetModal(for: hostWindow) { response in
                Task { @MainActor in
                    onSelected(response)
                }
            }
        } else {
            onSelected(panel.runModal())
        }
    }

    static func exportImage(model: StudioModel, format: ExportFormatChoice) {
        let panel = NSSavePanel()
        panel.title = StudioL10n.string("Exportar imagen (\(format.label))")
        panel.prompt = StudioL10n.string("Exportar")
        panel.allowedContentTypes = switch format {
        case .png8DisplayP3, .png16DisplayP3, .png8Srgb: [.png]
        case .jpegDisplayP3, .jpegSrgb: [.jpeg]
        case .timelapseMovie: [.quickTimeMovie]
        case .openRasterLayers: [UTType(filenameExtension: "ora", conformingTo: .zip) ?? .zip]
        case .photoshopLayers: [UTType(filenameExtension: "psd", conformingTo: .image) ?? .image]
        }
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(model.documentDisplayTitle).\(format.fileExtension)"

        let onSelected: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in
                _ = await model.exportImageAsync(to: url, format: format)
            }
        }

        if let hostWindow = resolveMainHostWindow() {
            panel.beginSheetModal(for: hostWindow) { response in
                Task { @MainActor in
                    onSelected(response)
                }
            }
        } else {
            onSelected(panel.runModal())
        }
    }

    /// Presents a structured window-attached `NSAlert` sheet displaying the real Rust FFI diagnostic
    /// message and concrete recovery buttons («Guardar como…», «Reintentar», «Abrir otro archivo…»,
    /// «Recrear motor gráfico», «Descartar copia dañada»).
    static func presentErrorAlert(_ alertState: StudioErrorAlertState, model: StudioModel) {
        guard presentedErrorAlertID != alertState.id else { return }
        presentedErrorAlertID = alertState.id

        let alert = NSAlert()
        alert.alertStyle = (alertState.error.requiresEngineRecreation || alertState.error.isABIMismatch)
            ? .critical
            : .warning
        alert.messageText = alertState.title
        alert.informativeText = alertState.informativeText

        let actions = alertState.actions
        for action in actions {
            let button = alert.addButton(withTitle: action.localizedButtonTitle)
            if action == .discardRecovery {
                button.hasDestructiveAction = true
            }
        }

        let handleChoice: @MainActor (NSApplication.ModalResponse) -> Void = { response in
            if presentedErrorAlertID == alertState.id {
                presentedErrorAlertID = nil
            }
            if model.pendingErrorAlert?.id == alertState.id {
                model.dismissErrorAlert()
            }

            let buttonIndex = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            guard buttonIndex >= 0, buttonIndex < actions.count else { return }
            let selectedAction = actions[buttonIndex]
            executeRecoveryAction(selectedAction, for: alertState.context, model: model)
        }

        if let hostWindow = resolveMainHostWindow(), hostWindow.attachedSheet == nil {
            alert.beginSheetModal(for: hostWindow) { response in
                Task { @MainActor in
                    handleChoice(response)
                }
            }
        } else {
            handleChoice(alert.runModal())
        }
    }

    private static func executeRecoveryAction(
        _ action: StudioErrorAlertAction,
        for context: StudioErrorAlertContext,
        model: StudioModel
    ) {
        switch action {
        case .saveAs:
            switch context {
            case .save:
                saveAvppDocument(model: model, forceSaveAs: true)
            case .export(_, let format):
                exportImage(model: model, format: format)
            default:
                saveAvppDocument(model: model, forceSaveAs: true)
            }

        case .retry:
            switch context {
            case .save(let url):
                Task { @MainActor in
                    _ = await model.saveDocumentAsync(to: url)
                }
            case .open(let url):
                Task { @MainActor in
                    _ = await model.loadDocumentAsync(from: url)
                }
            case .export(let url, let format):
                Task { @MainActor in
                    _ = await model.exportImageAsync(to: url, format: format)
                }
            case .recovery:
                Task { @MainActor in
                    _ = await model.restoreAutosaveRecoveryAsync()
                }
            case .engineHealth:
                _ = model.recreateGraphicsEngine()
            }

        case .openAnother:
            openAvppDocument(model: model)

        case .recreateEngine:
            _ = model.recreateGraphicsEngine()

        case .discardRecovery:
            model.discardAutosaveRecovery()

        case .cancel:
            break
        }
    }
}

// MARK: - Shared Editorial Sheet Header & Proportional Sheet Silhouette

fileprivate struct SheetHeaderMedallion: View {
    let symbol: String
    let title: String
    let subtitle: String

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let accentForeground = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)

        HStack(alignment: .center, spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.clear)
                    .frame(width: 36, height: 36)
                    .liquidGlassCard(cornerRadius: 11, isSelected: true, accent: accentForeground)
                Image(systemName: symbol)
                    .font(LiquidGlassTokens.Typography.iconLarge)
                    .foregroundStyle(accentForeground)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(LiquidGlassTokens.Typography.sheetTitle)
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(LiquidGlassTokens.Typography.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

fileprivate struct SheetProportionSilhouette: View {
    let preset: CanvasPresetChoice
    let isSelected: Bool
    let accent: Color

    @Environment(\.colorScheme) private var colorScheme

    private var silhouetteSize: CGSize {
        let px = preset.pixelSize
        let maxW: CGFloat = 28
        let maxH: CGFloat = 21
        let rawAspect = max(px.width, 1) / max(px.height, 1)
        let aspect = min(max(rawAspect, 0.35), 2.8)
        let baseScale: CGFloat = preset == .preset2K ? 0.82 : 1.0
        let fittedW: CGFloat
        let fittedH: CGFloat
        if aspect >= maxW / maxH {
            fittedW = maxW * baseScale
            fittedH = fittedW / aspect
        } else {
            fittedH = maxH * baseScale
            fittedW = fittedH * aspect
        }
        return CGSize(width: fittedW, height: fittedH)
    }

    var body: some View {
        let size = silhouetteSize
        let sheetShape = RoundedRectangle(cornerRadius: 2.5, style: .continuous)
        let paperFill = LiquidGlassTokens.Palette.paperSilhouetteFill(for: colorScheme, isSelected: isSelected)

        ZStack {
            sheetShape
                .fill(paperFill)
                .overlay(
                    sheetShape
                        .inset(by: 2.2)
                        .strokeBorder(
                            (isSelected ? accent : Color.black).opacity(isSelected ? 0.24 : 0.08),
                            lineWidth: 0.5
                        )
                )
                .overlay(
                    sheetShape
                        .strokeBorder(
                            isSelected
                                ? accent.opacity(colorScheme == .dark ? 0.92 : 0.82)
                                : (colorScheme == .dark ? Color.white.opacity(0.32) : Color.black.opacity(0.22)),
                            lineWidth: isSelected ? 1.15 : 0.75
                        )
                )
                .frame(width: size.width, height: size.height)
                .shadow(
                    color: isSelected
                        ? accent.opacity(colorScheme == .dark ? 0.34 : 0.20)
                        : Color.black.opacity(colorScheme == .dark ? 0.34 : 0.14),
                    radius: isSelected ? 3.5 : 2.0,
                    y: 1.0
                )
        }
        .frame(width: 30, height: 22, alignment: .center)
    }
}

// MARK: - Liquid Glass New Document Sheet (⌘N) with 1-Click Recents Resume

struct NewDocumentSheet: View {
    @Bindable var model: StudioModel
    @Binding var isPresented: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var _isCustomSelected = SwiftUI.State<Bool>(initialValue: false)
    private var _customWidthText = SwiftUI.State<String>(initialValue: "2048")
    private var _customHeightText = SwiftUI.State<String>(initialValue: "2048")

    private var isCustomSelected: Bool {
        get { _isCustomSelected.wrappedValue }
        nonmutating set { _isCustomSelected.wrappedValue = newValue }
    }

    private var customWidthText: String {
        get { _customWidthText.wrappedValue }
        nonmutating set { _customWidthText.wrappedValue = newValue }
    }

    private var customHeightText: String {
        get { _customHeightText.wrappedValue }
        nonmutating set { _customHeightText.wrappedValue = newValue }
    }

    init(model: StudioModel, isPresented: Binding<Bool>) {
        self.model = model
        self._isPresented = isPresented
    }

    private var accentForeground: Color {
        LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
    }

    private var parsedCustomWidth: Int? {
        Int(customWidthText.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var parsedCustomHeight: Int? {
        Int(customHeightText.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private var validatedCustomDimensions: (width: Int, height: Int)? {
        guard let w = parsedCustomWidth, let h = parsedCustomHeight else { return nil }
        return EngineBridge.validateCustomCanvasDimensions(width: w, height: h)
    }

    private var customPreviewPreset: CanvasPresetChoice {
        if let v = validatedCustomDimensions {
            return .custom(width: v.width, height: v.height)
        }
        let fallbackW = min(max(parsedCustomWidth ?? 2048, 512), 8192)
        let fallbackH = min(max(parsedCustomHeight ?? 2048, 512), 8192)
        return .custom(width: fallbackW, height: fallbackH)
    }

    private var canCreateDocument: Bool {
        !isCustomSelected || validatedCustomDimensions != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetHeaderMedallion(
                symbol: "doc.badge.plus",
                title: StudioL10n.string("Nuevo pliego"),
                subtitle: StudioL10n.string("Elige el formato y el soporte de algodón físico para iniciar una nueva obra.")
            )

            LiquidGlassDivider(.horizontal)

            VStack(alignment: .leading, spacing: 7) {
                Text(StudioL10n.string("FORMATO DEL PLIEGO"))
                    .font(LiquidGlassTokens.Typography.sectionHeader)
                    .tracking(0.7)
                    .foregroundStyle(.secondary)

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 8),
                        GridItem(.flexible(), spacing: 8),
                        GridItem(.flexible(), spacing: 8),
                    ],
                    spacing: 8
                ) {
                    ForEach(CanvasPresetChoice.allCases) { preset in
                        let selected = !isCustomSelected && model.newDocPresetDraft == preset
                        Button {
                            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                            isCustomSelected = false
                            model.newDocPresetDraft = preset
                        } label: {
                            VStack(spacing: 5) {
                                SheetProportionSilhouette(
                                    preset: preset,
                                    isSelected: selected,
                                    accent: accentForeground
                                )

                                VStack(spacing: 2) {
                                    Text(preset.label)
                                        .font(LiquidGlassTokens.Typography.labelSemibold)
                                        .foregroundStyle(selected ? accentForeground : .primary)
                                        .lineLimit(1)
                                    Text(preset.detailLabel)
                                        .font(LiquidGlassTokens.Typography.monoCaption)
                                        .monospacedDigit()
                                        .foregroundStyle((selected && colorScheme == .dark) ? Color.primary.opacity(0.82) : Color.secondary)
                                }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .padding(.horizontal, 6)
                            .liquidGlassCard(cornerRadius: 11, isSelected: selected, accent: accentForeground)
                        }
                        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
                        .accessibilityLabel("\(preset.label), \(preset.detailLabel)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }

                    // 8th Card: Custom Canvas Dimensions (BL-004)
                    Button {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                        isCustomSelected = true
                        if let valid = validatedCustomDimensions {
                            model.newDocPresetDraft = .custom(width: valid.width, height: valid.height)
                        }
                    } label: {
                        let preview = customPreviewPreset
                        VStack(spacing: 5) {
                            SheetProportionSilhouette(
                                preset: preview,
                                isSelected: isCustomSelected,
                                accent: accentForeground
                            )

                            VStack(spacing: 2) {
                                Text(StudioL10n.string("Personalizado"))
                                    .font(LiquidGlassTokens.Typography.labelSemibold)
                                    .foregroundStyle(isCustomSelected ? accentForeground : .primary)
                                    .lineLimit(1)
                                Text(preview.detailLabel)
                                    .font(LiquidGlassTokens.Typography.monoCaption)
                                    .monospacedDigit()
                                    .foregroundStyle((isCustomSelected && colorScheme == .dark) ? Color.primary.opacity(0.82) : Color.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .padding(.horizontal, 6)
                        .liquidGlassCard(cornerRadius: 11, isSelected: isCustomSelected, accent: accentForeground)
                    }
                    .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.96))
                    .accessibilityLabel(StudioL10n.string("Personalizado, \(customPreviewPreset.detailLabel)"))
                    .accessibilityAddTraits(isCustomSelected ? .isSelected : [])
                }

                if isCustomSelected {
                    customDimensionsEditor
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                Text(StudioL10n.string("SOPORTE DE ALGODÓN"))
                    .font(LiquidGlassTokens.Typography.sectionHeader)
                    .tracking(0.7)
                    .foregroundStyle(.secondary)

                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: 8),
                        GridItem(.flexible(), spacing: 8),
                    ],
                    spacing: 8
                ) {
                    ForEach(SupportKindChoice.allCases) { kind in
                        let selected = model.newDocSupportDraft == kind
                        Button {
                            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                            model.newDocSupportDraft = kind
                            model.newDocWarmthDraft = kind.defaultWarmth
                        } label: {
                            HStack(spacing: 9) {
                                CottonPaperSwatchView(
                                    kind: kind,
                                    warmth: selected ? model.newDocWarmthDraft : kind.defaultWarmth,
                                    cornerRadius: 6.5
                                )
                                .frame(width: 34, height: 34)
                                VStack(alignment: .leading, spacing: 1.5) {
                                    Text(kind.label)
                                        .font(LiquidGlassTokens.Typography.labelSemibold)
                                        .foregroundStyle(selected ? accentForeground : .primary)
                                    Text(kind.caption)
                                        .font(LiquidGlassTokens.Typography.micro)
                                        .foregroundStyle((selected && colorScheme == .dark) ? Color.primary.opacity(0.82) : Color.secondary)
                                        .lineLimit(2)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                            .padding(8)
                            .liquidGlassCard(cornerRadius: 11, isSelected: selected, accent: accentForeground)
                        }
                        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.97))
                        .accessibilityLabel("\(kind.label), \(kind.caption)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }

            AtelierSlider(
                title: StudioL10n.string("Calidez del papel"),
                valueText: "\(Int((model.newDocWarmthDraft * 100).rounded()))%",
                value: Binding(
                    get: { Double(model.newDocWarmthDraft) },
                    set: { model.newDocWarmthDraft = Float($0) }
                ),
                range: 0.0...1.0,
                style: .warmth,
                detentValue: Double(model.newDocSupportDraft.defaultWarmth)
            )

            if !model.recentDocumentURLs.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(StudioL10n.string("RECIENTES"))
                            .font(LiquidGlassTokens.Typography.sectionHeader)
                            .tracking(0.7)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button(StudioL10n.string("Limpiar")) {
                            model.clearRecentDocuments()
                        }
                        .buttonStyle(.plain)
                        .font(LiquidGlassTokens.Typography.captionMedium)
                        .foregroundStyle(.secondary)
                    }

                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(spacing: 4.5) {
                            ForEach(model.recentDocumentURLs, id: \.self) { url in
                                recentDocumentRow(url)
                            }
                        }
                    }
                    .frame(maxHeight: 116)
                }
            }

            LiquidGlassDivider(.horizontal)

            HStack {
                Spacer()
                Button(StudioL10n.string("Cancelar")) {
                    isPresented = false
                }
                .liquidGlassNativeButton(prominent: false)
                .keyboardShortcut(.cancelAction)

                Button(StudioL10n.string("Crear pliego")) {
                    let resolvedPreset: CanvasPresetChoice
                    if isCustomSelected {
                        guard let valid = validatedCustomDimensions else { return }
                        resolvedPreset = .custom(width: valid.width, height: valid.height)
                    } else {
                        resolvedPreset = model.newDocPresetDraft
                    }
                    let support = model.newDocSupportDraft
                    let warmth = model.newDocWarmthDraft
                    isPresented = false
                    DispatchQueue.main.async {
                        StudioFilePanels.createNewDocument(
                            model: model,
                            preset: resolvedPreset,
                            support: support,
                            warmth: warmth
                        )
                    }
                }
                .liquidGlassNativeButton(prominent: true)
                .disabled(!canCreateDocument)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 474)
        .liquidGlassPopoverSurface()
        .onAppear {
            model.newDocPresetDraft = model.canvasPreset
            model.newDocSupportDraft = model.supportKind
            model.newDocWarmthDraft = model.supportWarmth
            if case .custom(let width, let height) = model.canvasPreset {
                isCustomSelected = true
                customWidthText = String(width)
                customHeightText = String(height)
            } else {
                isCustomSelected = false
                let px = model.canvasPreset.pixelSize
                customWidthText = String(Int(px.width))
                customHeightText = String(Int(px.height))
            }
            model.refreshRecentDocuments()
        }
    }

    private var customDimensionsEditor: some View {
        let valid = validatedCustomDimensions
        let tiles = valid.map { ($0.width / 64) * ($0.height / 64) }
        let needsSnap = valid.map { $0.width != parsedCustomWidth || $0.height != parsedCustomHeight } ?? false
        let warningColor = LiquidGlassTokens.Palette.destructive(for: colorScheme, contrast: colorSchemeContrast)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(StudioL10n.string("Ancho (px)"))
                        .font(LiquidGlassTokens.Typography.microMedium)
                        .foregroundStyle(.secondary)
                    TextField(StudioL10n.string("Ancho (px)"), text: _customWidthText.projectedValue)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .monospacedDigit()
                        .accessibilityLabel(StudioL10n.string("Ancho personalizado en píxeles"))
                }

                Button {
                    let prevW = customWidthText
                    customWidthText = customHeightText
                    customHeightText = prevW
                } label: {
                    Image(systemName: "arrow.left.and.right")
                        .font(LiquidGlassTokens.Typography.iconSmall)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.92))
                .padding(.top, 14)
                .help(StudioL10n.string("Intercambiar ancho y alto"))
                .accessibilityLabel(StudioL10n.string("Intercambiar ancho y alto"))

                VStack(alignment: .leading, spacing: 2) {
                    Text(StudioL10n.string("Alto (px)"))
                        .font(LiquidGlassTokens.Typography.microMedium)
                        .foregroundStyle(.secondary)
                    TextField(StudioL10n.string("Alto (px)"), text: _customHeightText.projectedValue)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                        .monospacedDigit()
                        .accessibilityLabel(StudioL10n.string("Alto personalizado en píxeles"))
                }
            }

            HStack(spacing: 6) {
                if let valid, let tiles {
                    if needsSnap {
                        Text(StudioL10n.string("Ajuste 64 px: \(valid.width) × \(valid.height) px"))
                            .font(LiquidGlassTokens.Typography.microMedium)
                            .monospacedDigit()
                            .foregroundStyle(accentForeground)
                    } else {
                        Text(StudioL10n.string("Múltiplo de 64 px (512–8192 px)"))
                            .font(LiquidGlassTokens.Typography.micro)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    Text(StudioL10n.string("\(tiles) / 4096 teselas"))
                        .font(LiquidGlassTokens.Typography.monoMicro)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(LiquidGlassTokens.Typography.micro)
                        .foregroundStyle(warningColor)
                    Text(StudioL10n.string("Usa valores entre 512 y 8192 px sin superar 4096 teselas de 64 px."))
                        .font(LiquidGlassTokens.Typography.micro)
                        .foregroundStyle(warningColor)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(9.5)
        .liquidGlassCard(cornerRadius: 10, isSelected: true, accent: accentForeground)
    }

    private func recentDocumentRow(_ url: URL) -> some View {
        let stem = url.deletingPathExtension().lastPathComponent
        let folder = url.deletingLastPathComponent().lastPathComponent
        return Button {
            isPresented = false
            DispatchQueue.main.async {
                StudioFilePanels.openRecentDocument(url: url, model: model)
            }
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "doc.richtext")
                    .font(LiquidGlassTokens.Typography.iconSmall)
                    .foregroundStyle(.secondary)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 1) {
                    Text(stem)
                        .font(LiquidGlassTokens.Typography.labelMedium)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !folder.isEmpty {
                        Text(folder)
                            .font(LiquidGlassTokens.Typography.micro)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                Text(verbatim: ".avpp")
                    .font(LiquidGlassTokens.Typography.monoMicro)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule()
                            .fill(LiquidGlassTokens.Palette.neutralBadgeFill(for: colorScheme))
                    )
            }
            .padding(.horizontal, 9.5)
            .padding(.vertical, 6.5)
            .liquidGlassCard(cornerRadius: 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.98))
        .help(url.path)
    }
}

// MARK: - Liquid Glass Export Image Sheet (⇧⌘E)

struct ExportImageSheet: View {
    @Bindable var model: StudioModel
    @Binding var isPresented: Bool
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var accentForeground: Color {
        LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetHeaderMedallion(
                symbol: "square.and.arrow.up",
                title: StudioL10n.string("Exportar imagen"),
                subtitle: StudioL10n.string("Compone todas las capas visibles sobre el grano del soporte con colorimetría fiel.")
            )

            LiquidGlassDivider(.horizontal)

            VStack(spacing: 7.5) {
                ForEach(ExportFormatChoice.allCases) { format in
                    let selected = model.exportFormatDraft == format
                    Button {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                        model.exportFormatDraft = format
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(LiquidGlassTokens.Typography.iconMedium)
                                .foregroundStyle(selected ? accentForeground : .secondary)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(format.label)
                                    .font(LiquidGlassTokens.Typography.bodySemibold)
                                    .foregroundStyle(selected ? accentForeground : .primary)
                                Text(format.caption)
                                    .font(LiquidGlassTokens.Typography.caption)
                                    .foregroundStyle((selected && colorScheme == .dark) ? Color.primary.opacity(0.82) : Color.secondary)
                            }
                            Spacer()
                            Text(verbatim: ".\(format.fileExtension)")
                                .font(LiquidGlassTokens.Typography.monoBadge)
                                .foregroundStyle(selected ? accentForeground : Color.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(
                                            selected
                                                ? accentForeground.opacity(colorScheme == .dark ? 0.20 : 0.12)
                                                : LiquidGlassTokens.Palette.neutralBadgeFill(for: colorScheme)
                                        )
                                )
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(
                                            selected
                                                ? accentForeground.opacity(colorScheme == .dark ? 0.45 : 0.30)
                                                : Color.clear,
                                            lineWidth: 0.65
                                        )
                                )
                        }
                        .padding(.horizontal, 10.5)
                        .padding(.vertical, 8.5)
                        .liquidGlassCard(cornerRadius: 11, isSelected: selected, accent: accentForeground)
                    }
                    .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.98))
                    .accessibilityLabel("\(format.label), \(format.caption), .\(format.fileExtension)")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }

            LiquidGlassDivider(.horizontal)

            HStack(spacing: 8) {
                let exportFormat = model.exportFormatDraft
                let exportSize = exportFormat.effectiveExportSize(for: model.activeCanvasSize)

                HStack(spacing: 5) {
                    Image(systemName: "viewfinder")
                        .font(LiquidGlassTokens.Typography.iconMicro)
                        .foregroundStyle(accentForeground)
                    Text(verbatim: "\(Int(exportSize.width)) × \(Int(exportSize.height)) px")
                        .font(LiquidGlassTokens.Typography.monoBadge)
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Text(verbatim: "· \(exportFormat.colorProfileLabel)")
                        .font(LiquidGlassTokens.Typography.microMedium)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 9.5)
                .padding(.vertical, 4.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(LiquidGlassTokens.innerCardFill(for: colorScheme))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(LiquidGlassTokens.bezelRim(for: colorScheme), lineWidth: 0.7)
                )

                Spacer()

                Button(StudioL10n.string("Cancelar")) {
                    isPresented = false
                }
                .liquidGlassNativeButton(prominent: false)
                .keyboardShortcut(.cancelAction)

                Button(StudioL10n.string("Elegir destino…")) {
                    let format = model.exportFormatDraft
                    isPresented = false
                    DispatchQueue.main.async {
                        StudioFilePanels.exportImage(model: model, format: format)
                    }
                }
                .liquidGlassNativeButton(prominent: true)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 472)
        .liquidGlassPopoverSurface()
    }
}

// MARK: - Liquid Glass About Window with Bundled LICENSE & NOTICE

private enum AboutDocumentTab: Int, CaseIterable, Identifiable, Hashable {
    case notice = 0
    case license = 1

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .notice: StudioL10n.string("Aviso y créditos (NOTICE)")
        case .license: StudioL10n.string("Licencia Apache-2.0")
        }
    }
}

struct AboutView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var accentForeground: Color {
        LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
    }

    private var selectedTabBinding: Binding<AboutDocumentTab> {
        Binding(
            get: { model.aboutShowsLicense ? .license : .notice },
            set: { model.aboutShowsLicense = ($0 == .license) }
        )
    }

    private var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.2.0-beta.1"
    }

    private static let cachedLicenseText: String = {
        loadBundledText(named: "LICENSE")
            ?? "Licensed under the Apache License, Version 2.0 (http://www.apache.org/licenses/LICENSE-2.0)."
    }()

    private static let cachedNoticeText: String = {
        loadBundledText(named: "NOTICE")
            ?? StudioL10n.string("AVeryPersonalPainter — Estudio pictórico nativo bajo licencia Apache-2.0.")
    }()

    private var licenseText: String { Self.cachedLicenseText }
    private var noticeText: String { Self.cachedNoticeText }

    var body: some View {
        ZStack {
            StudioGlassBackdropView(theme: model.studioTheme, intensity: .utilityPanel)
                .ignoresSafeArea()

            GeometryReader { proxy in
                let resolvedTopPadding = max(36 - proxy.safeAreaInsets.top, 10)

                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .center, spacing: 16) {
                        ZStack {
                            Image(nsImage: NSApplication.shared.applicationIconImage)
                                .resizable()
                                .interpolation(.high)
                                .frame(width: 64, height: 64)
                                .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))

                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .inset(by: 0.9)
                                .strokeBorder(
                                    LiquidGlassTokens.innerBevelCatchlight(for: colorScheme),
                                    lineWidth: 0.85
                                )
                                .allowsHitTesting(false)

                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .strokeBorder(
                                    LiquidGlassTokens.bezelRim(for: colorScheme),
                                    lineWidth: 1.15
                                )
                                .allowsHitTesting(false)
                        }
                        .frame(width: 64, height: 64)
                        .shadow(
                            color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.18),
                            radius: 10,
                            y: 4
                        )

                        VStack(alignment: .leading, spacing: 4.5) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(verbatim: "AVeryPersonalPainter")
                                    .font(LiquidGlassTokens.Typography.aboutTitle)
                                    .tracking(-0.2)
                                    .foregroundStyle(.primary)

                                Text(verbatim: "v\(appVersion)")
                                    .font(LiquidGlassTokens.Typography.monoBadge)
                                    .monospacedDigit()
                                    .foregroundStyle(accentForeground)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(accentForeground.opacity(colorScheme == .dark ? 0.18 : 0.11))
                                    )
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .strokeBorder(
                                                accentForeground.opacity(colorScheme == .dark ? 0.42 : 0.30),
                                                lineWidth: 0.65
                                            )
                                    )
                            }

                            Text(verbatim: "macOS Apple Silicon · Metal · Display P3")
                                .font(LiquidGlassTokens.Typography.labelMedium)
                                .foregroundStyle(.secondary)

                            Text(StudioL10n.string("Estudio pictórico nativo de acuarela física (8 bandas Kubelka-Munk) y grafito seco, bajo licencia Apache-2.0."))
                                .font(LiquidGlassTokens.Typography.label)
                                .foregroundStyle(.primary.opacity(colorScheme == .dark ? 0.80 : 0.75))
                                .lineSpacing(1.5)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    LiquidGlassDivider(.horizontal)

                    LiquidGlassSegmentedControl(
                        options: Array(AboutDocumentTab.allCases),
                        selection: selectedTabBinding,
                        cornerRadius: 8.5,
                        padding: 3,
                        spacing: 3
                    ) { tab, selected in
                        Text(tab.label)
                            .font(selected ? LiquidGlassTokens.Typography.labelSemibold : LiquidGlassTokens.Typography.labelMedium)
                            .foregroundStyle(selected ? .primary : .secondary)
                            .padding(.vertical, 5)
                    }

                    ScrollView {
                        Text(model.aboutShowsLicense ? licenseText : noticeText)
                            .font(LiquidGlassTokens.Typography.monoBody)
                            .foregroundStyle(.primary.opacity(colorScheme == .dark ? 0.90 : 0.88))
                            .lineSpacing(2.0)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(13)
                    }
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(
                                colorScheme == .dark
                                    ? Color.black.opacity(0.16)
                                    : Color.white.opacity(0.36)
                            )
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .liquidGlassWell(cornerRadius: 12)
                }
                .padding(.horizontal, 20)
                .padding(.top, resolvedTopPadding)
                .padding(.bottom, 20)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

            LiquidGlassWindowBezel(cornerRadiusOverride: 14)
                .ignoresSafeArea()
                .allowsHitTesting(false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .preferredColorScheme(model.studioTheme.colorScheme)
    }

    private static func loadBundledText(named resourceName: String) -> String? {
        if let url = Bundle.main.url(forResource: resourceName, withExtension: nil),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        return nil
    }
}
