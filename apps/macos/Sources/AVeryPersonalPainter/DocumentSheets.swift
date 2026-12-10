import AVeryPersonalPainterCore
import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let avppDocument = UTType(exportedAs: "org.averypersonalpainter.document", conformingTo: .data)
}

// MARK: - Native macOS File Panels (.avpp Open/Save, Unsaved Guard & Image Export)

@MainActor
enum StudioFilePanels {
    static func resolveMainHostWindow() -> NSWindow? {
        NSApplication.shared.windows.first { win in
            guard !(win is NSPanel) else { return false }
            let raw = win.identifier?.rawValue ?? ""
            return !raw.hasPrefix("about") && !raw.hasPrefix("reference")
        } ?? NSApplication.shared.mainWindow ?? NSApplication.shared.keyWindow
    }

    /// Prompts the user to save or discard unsaved changes using a native macOS `NSAlert`.
    /// Returns `true` if the caller may proceed safely, or `false` if the user cancelled or saving failed.
    @discardableResult
    static func confirmDiscardOrSaveIfNeeded(model: StudioModel) -> Bool {
        guard model.hasUnsavedChanges else { return true }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "¿Quieres guardar los cambios en «\(model.documentDisplayTitle)»?"
        alert.informativeText = "Si continúas sin guardar, perderás los cambios realizados desde el último guardado."
        alert.addButton(withTitle: "Guardar")
        let discardButton = alert.addButton(withTitle: "No guardar")
        discardButton.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancelar")

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            return saveAvppDocument(model: model, forceSaveAs: false)
        case .alertSecondButtonReturn:
            return true
        default:
            return false
        }
    }

    /// Non-blocking document-sheet unsaved-changes confirmation attached cleanly to `hostWindow`.
    /// Invokes `completion(true)` if the user saved cleanly or chose to discard, or `completion(false)` if cancelled.
    static func confirmDiscardOrSaveSheet(
        for hostWindow: NSWindow,
        model: StudioModel,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        guard model.hasUnsavedChanges else {
            completion(true)
            return
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "¿Quieres guardar los cambios en «\(model.documentDisplayTitle)»?"
        alert.informativeText = "Si cierras sin guardar, perderás los cambios realizados desde el último guardado."
        alert.addButton(withTitle: "Guardar")
        let discardButton = alert.addButton(withTitle: "No guardar")
        discardButton.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancelar")

        alert.beginSheetModal(for: hostWindow) { response in
            Task { @MainActor in
                switch response {
                case .alertFirstButtonReturn:
                    let saved = saveAvppDocument(model: model, forceSaveAs: false)
                    completion(saved)
                case .alertSecondButtonReturn:
                    completion(true)
                default:
                    completion(false)
                }
            }
        }
    }

    static func openAvppDocument(model: StudioModel) {
        guard confirmDiscardOrSaveIfNeeded(model: model) else { return }

        let panel = NSOpenPanel()
        panel.title = "Abrir documento AVeryPersonalPainter"
        panel.prompt = "Abrir"
        panel.allowedContentTypes = [.avppDocument]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        if panel.runModal() == .OK, let url = panel.url {
            model.loadDocument(from: url)
        }
    }

    static func openRecentDocument(url: URL, model: StudioModel) {
        guard confirmDiscardOrSaveIfNeeded(model: model) else { return }
        model.loadDocument(from: url)
    }

    static func revertToSavedDocument(model: StudioModel) {
        guard let url = model.currentDocumentURL, model.hasUnsavedChanges else { return }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "¿Quieres volver a la última versión guardada de «\(model.documentDisplayTitle)»?"
        alert.informativeText = "Se perderán todos los cambios realizados desde el último guardado."
        let destructiveButton = alert.addButton(withTitle: "Volver a lo guardado")
        destructiveButton.hasDestructiveAction = true
        alert.addButton(withTitle: "Cancelar")

        if let hostWindow = resolveMainHostWindow() {
            alert.beginSheetModal(for: hostWindow) { response in
                guard response == .alertFirstButtonReturn else { return }
                Task { @MainActor in
                    model.loadDocument(from: url)
                }
            }
        } else if alert.runModal() == .alertFirstButtonReturn {
            model.loadDocument(from: url)
        }
    }

    static func createNewDocument(
        model: StudioModel,
        preset: CanvasPresetChoice,
        support: SupportKindChoice,
        warmth: Float
    ) {
        guard confirmDiscardOrSaveIfNeeded(model: model) else { return }
        model.createNewDocument(preset: preset, support: support, warmth: warmth)
    }

    @discardableResult
    static func saveAvppDocument(model: StudioModel, forceSaveAs: Bool) -> Bool {
        if !forceSaveAs, let existing = model.currentDocumentURL {
            return model.saveDocument(to: existing)
        }

        let panel = NSSavePanel()
        panel.title = "Guardar obra (.avpp)"
        panel.prompt = "Guardar"
        panel.allowedContentTypes = [.avppDocument]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(model.documentDisplayTitle).avpp"

        if panel.runModal() == .OK, let url = panel.url {
            return model.saveDocument(to: url)
        }
        return false
    }

    static func exportImage(model: StudioModel, format: ExportFormatChoice) {
        let panel = NSSavePanel()
        panel.title = "Exportar imagen (\(format.label))"
        panel.prompt = "Exportar"
        panel.allowedContentTypes = format.fileExtension == "png" ? [.png] : [.jpeg]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(model.documentDisplayTitle).\(format.fileExtension)"

        if panel.runModal() == .OK, let url = panel.url {
            model.exportImage(to: url, format: format)
        }
    }
}

// MARK: - Shared Editorial Sheet Header & Proportional Sheet Silhouette

private struct SheetHeaderMedallion: View {
    let symbol: String
    let title: String
    let subtitle: String

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let accentForeground = LiquidGlassTokens.accentForeground(for: colorScheme)

        HStack(alignment: .center, spacing: 11) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(Color.clear)
                    .frame(width: 36, height: 36)
                    .liquidGlassCard(cornerRadius: 11, isSelected: true, accent: accentForeground)
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(accentForeground)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct SheetProportionSilhouette: View {
    let preset: CanvasPresetChoice
    let isSelected: Bool
    let accent: Color

    @Environment(\.colorScheme) private var colorScheme

    private var silhouetteSize: CGSize {
        let px = preset.pixelSize
        let maxW: CGFloat = 28
        let maxH: CGFloat = 21
        let aspect = max(px.width, 1) / max(px.height, 1)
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
        let paperFill: LinearGradient = colorScheme == .dark
            ? LinearGradient(
                colors: [
                    Color(.displayP3, red: 0.94, green: 0.93, blue: 0.90, opacity: isSelected ? 0.96 : 0.78),
                    Color(.displayP3, red: 0.86, green: 0.85, blue: 0.81, opacity: isSelected ? 0.92 : 0.70),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            : LinearGradient(
                colors: [
                    Color(.displayP3, red: 0.995, green: 0.992, blue: 0.985, opacity: 1.0),
                    Color(.displayP3, red: 0.945, green: 0.938, blue: 0.920, opacity: 1.0),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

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

    private var accentForeground: Color {
        LiquidGlassTokens.accentForeground(for: colorScheme)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetHeaderMedallion(
                symbol: "doc.badge.plus",
                title: "Nuevo pliego",
                subtitle: "Elige el formato y el soporte de algodón físico para iniciar una nueva obra."
            )

            LiquidGlassDivider(.horizontal)

            // Sheet Format
            VStack(alignment: .leading, spacing: 7) {
                Text("FORMATO DEL PLIEGO")
                    .font(.system(size: 10, weight: .semibold))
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
                        let selected = model.newDocPresetDraft == preset
                        Button {
                            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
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
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(selected ? accentForeground : .primary)
                                        .lineLimit(1)
                                    Text(preset.detailLabel)
                                        .font(.system(size: 9.5, design: .monospaced))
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
                    }
                }
            }

            // Paper Support (pure Display P3 cotton paper swatches preserved untouched)
            VStack(alignment: .leading, spacing: 7) {
                Text("SOPORTE DE ALGODÓN")
                    .font(.system(size: 10, weight: .semibold))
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
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(selected ? accentForeground : .primary)
                                    Text(kind.caption)
                                        .font(.system(size: 9.5))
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
                    }
                }
            }

            // Paper Warmth refractive Liquid Glass slider
            AtelierSlider(
                title: "Calidez del papel",
                valueText: "\(Int((model.newDocWarmthDraft * 100).rounded()))%",
                value: Binding(
                    get: { Double(model.newDocWarmthDraft) },
                    set: { model.newDocWarmthDraft = Float($0) }
                ),
                range: 0.0...1.0,
                style: .warmth,
                detentValue: Double(model.newDocSupportDraft.defaultWarmth)
            )

            // Compact 1-Click Recents Resume Section
            if !model.recentDocumentURLs.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("RECIENTES")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.7)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Limpiar") {
                            model.clearRecentDocuments()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .medium))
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
                Button("Cancelar") {
                    isPresented = false
                }
                .liquidGlassNativeButton(prominent: false)
                .keyboardShortcut(.cancelAction)

                Button("Crear pliego") {
                    let preset = model.newDocPresetDraft
                    let support = model.newDocSupportDraft
                    let warmth = model.newDocWarmthDraft
                    isPresented = false
                    DispatchQueue.main.async {
                        StudioFilePanels.createNewDocument(
                            model: model,
                            preset: preset,
                            support: support,
                            warmth: warmth
                        )
                    }
                }
                .liquidGlassNativeButton(prominent: true)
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
            model.refreshRecentDocuments()
        }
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
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 18)

                VStack(alignment: .leading, spacing: 1) {
                    Text(stem)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !folder.isEmpty {
                        Text(folder)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                Text(".avpp")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5.5)
                    .padding(.vertical, 1.5)
                    .background(
                        Capsule()
                            .fill(colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.055))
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

    private var accentForeground: Color {
        LiquidGlassTokens.accentForeground(for: colorScheme)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SheetHeaderMedallion(
                symbol: "square.and.arrow.up",
                title: "Exportar imagen",
                subtitle: "Compone todas las capas visibles sobre el grano del soporte con colorimetría fiel."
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
                                .font(.system(size: 14))
                                .foregroundStyle(selected ? accentForeground : .secondary)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(format.label)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(selected ? accentForeground : .primary)
                                Text(format.caption)
                                    .font(.system(size: 10))
                                    .foregroundStyle((selected && colorScheme == .dark) ? Color.primary.opacity(0.82) : Color.secondary)
                            }
                            Spacer()
                            Text(".\(format.fileExtension)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(selected ? accentForeground : Color.secondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(
                                            selected
                                                ? accentForeground.opacity(colorScheme == .dark ? 0.20 : 0.12)
                                                : (colorScheme == .dark ? Color.white.opacity(0.09) : Color.black.opacity(0.055))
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
                }
            }

            LiquidGlassDivider(.horizontal)

            HStack(spacing: 8) {
                // Crystal dimensions & Display P3 badge
                HStack(spacing: 5) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(accentForeground)
                    Text(verbatim: "\(Int(model.activeCanvasSize.width)) × \(Int(model.activeCanvasSize.height)) px")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                    Text("· Display P3")
                        .font(.system(size: 9.5, weight: .medium))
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

                Button("Cancelar") {
                    isPresented = false
                }
                .liquidGlassNativeButton(prominent: false)
                .keyboardShortcut(.cancelAction)

                Button("Elegir destino…") {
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
        case .notice: "Aviso y créditos (NOTICE)"
        case .license: "Licencia Apache-2.0"
        }
    }
}

struct AboutView: View {
    @Bindable var model: StudioModel
    @Environment(\.colorScheme) private var colorScheme

    private var accentForeground: Color {
        LiquidGlassTokens.accentForeground(for: colorScheme)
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

    private var licenseText: String {
        loadBundledText(named: "LICENSE")
            ?? "Licensed under the Apache License, Version 2.0 (http://www.apache.org/licenses/LICENSE-2.0)."
    }

    private var noticeText: String {
        loadBundledText(named: "NOTICE")
            ?? "AVeryPersonalPainter — Estudio pictórico nativo bajo licencia Apache-2.0."
    }

    var body: some View {
        ZStack {
            StudioGlassBackdropView(theme: model.studioTheme, intensity: .utilityPanel)
                .ignoresSafeArea()

            GeometryReader { proxy in
                let resolvedTopPadding = max(36 - proxy.safeAreaInsets.top, 10)

                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .center, spacing: 16) {
                        // 64×64 App Icon with subtle crystal specular bevel highlight ring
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
                                Text("AVeryPersonalPainter")
                                    .font(.system(size: 19, weight: .semibold))
                                    .tracking(-0.2)
                                    .foregroundStyle(.primary)

                                Text("v\(appVersion)")
                                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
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

                            Text("macOS Apple Silicon · Metal · Display P3")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)

                            Text("Estudio pictórico nativo de acuarela física (8 bandas Kubelka-Munk) y grafito seco, bajo licencia Apache-2.0.")
                                .font(.system(size: 11))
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
                            .font(.system(size: 11, weight: selected ? .semibold : .medium))
                            .foregroundStyle(selected ? .primary : .secondary)
                            .padding(.vertical, 5)
                    }

                    ScrollView {
                        Text(model.aboutShowsLicense ? licenseText : noticeText)
                            .font(.system(size: 11, design: .monospaced))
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

    private func loadBundledText(named resourceName: String) -> String? {
        if let url = Bundle.main.url(forResource: resourceName, withExtension: nil),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        return nil
    }
}
