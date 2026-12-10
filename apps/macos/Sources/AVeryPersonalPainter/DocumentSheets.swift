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

// MARK: - New Document Sheet (⌘N) with 1-Click Recents Resume

struct NewDocumentSheet: View {
    @Bindable var model: StudioModel
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Nuevo pliego")
                    .font(.system(size: 16, weight: .semibold))
                Text("Elige el formato y el soporte de algodón físico para iniciar una nueva obra.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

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
                            model.newDocPresetDraft = preset
                        } label: {
                            VStack(spacing: 3) {
                                Text(preset.label)
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Text(preset.detailLabel)
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(
                                        selected ? Color.accentColor : Color.primary.opacity(0.09),
                                        lineWidth: selected ? 1.4 : 0.8
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Paper Support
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
                                        .foregroundStyle(.primary)
                                    Text(kind.caption)
                                        .font(.system(size: 9.5))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(8)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(selected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.04))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(
                                        selected ? Color.accentColor : Color.primary.opacity(0.09),
                                        lineWidth: selected ? 1.4 : 0.8
                                    )
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            // Paper Warmth
            AtelierSlider(
                title: "Calidez del papel",
                valueText: "\(Int((model.newDocWarmthDraft * 100).rounded()))%",
                value: Binding(
                    get: { Double(model.newDocWarmthDraft) },
                    set: { model.newDocWarmthDraft = Float($0) }
                ),
                range: 0.0...1.0,
                style: .warmth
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
                        VStack(spacing: 4) {
                            ForEach(model.recentDocumentURLs, id: \.self) { url in
                                recentDocumentRow(url)
                            }
                        }
                    }
                    .frame(maxHeight: 116)
                }
            }

            Divider()

            HStack {
                Spacer()
                Button("Cancelar") {
                    isPresented = false
                }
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
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 470)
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
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                Text(".avpp")
                    .font(.system(size: 9, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.055), in: Capsule())
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.075), lineWidth: 0.7)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(url.path)
    }
}

// MARK: - Export Image Sheet (⇧⌘E)

struct ExportImageSheet: View {
    @Bindable var model: StudioModel
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Exportar imagen")
                    .font(.system(size: 16, weight: .semibold))
                Text("Compone todas las capas visibles sobre el grano del soporte con colorimetría fiel.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 7) {
                ForEach(ExportFormatChoice.allCases) { format in
                    let selected = model.exportFormatDraft == format
                    Button {
                        model.exportFormatDraft = format
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 14))
                                .foregroundStyle(selected ? Color.accentColor : .secondary)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(format.label)
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(.primary)
                                Text(format.caption)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(".\(format.fileExtension)")
                                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.06), in: Capsule())
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(selected ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.035))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(
                                    selected ? Color.accentColor.opacity(0.75) : Color.primary.opacity(0.08),
                                    lineWidth: selected ? 1.2 : 0.75
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }

            Divider()

            HStack {
                Text("\(Int(model.activeCanvasSize.width)) × \(Int(model.activeCanvasSize.height)) px")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancelar") {
                    isPresented = false
                }
                .keyboardShortcut(.cancelAction)

                Button("Elegir destino…") {
                    let format = model.exportFormatDraft
                    isPresented = false
                    DispatchQueue.main.async {
                        StudioFilePanels.exportImage(model: model, format: format)
                    }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

// MARK: - About Window with Bundled LICENSE & NOTICE

struct AboutView: View {
    @Bindable var model: StudioModel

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
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                Image(nsImage: NSApplication.shared.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .shadow(color: .black.opacity(0.18), radius: 6, y: 2)

                VStack(alignment: .leading, spacing: 4) {
                    Text("AVeryPersonalPainter")
                        .font(.system(size: 18, weight: .semibold))
                    Text("Versión \(appVersion) · macOS Apple Silicon (Metal · Display P3)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                    Text("Estudio pictórico nativo de acuarela física (8 bandas Kubelka-Munk) y grafito seco, bajo licencia Apache-2.0.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Picker("Documentación legal", selection: $model.aboutShowsLicense) {
                Text("Aviso y créditos (NOTICE)").tag(false)
                Text("Licencia Apache-2.0").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            ScrollView {
                Text(model.aboutShowsLicense ? licenseText : noticeText)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.10), lineWidth: 0.75)
            )
        }
        .padding(20)
        .frame(width: 560, height: 480)
    }

    private func loadBundledText(named resourceName: String) -> String? {
        if let url = Bundle.main.url(forResource: resourceName, withExtension: nil),
           let text = try? String(contentsOf: url, encoding: .utf8) {
            return text
        }
        return nil
    }
}
