import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension UTType {
    static let avppDocument = UTType(exportedAs: "org.averypersonalpainter.document", conformingTo: .data)
}

// MARK: - Native macOS File Panels (.avpp Open/Save & Image Export)

@MainActor
enum StudioFilePanels {
    static func openAvppDocument(model: StudioModel) {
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

    static func saveAvppDocument(model: StudioModel, forceSaveAs: Bool) {
        if !forceSaveAs, let existing = model.currentDocumentURL {
            model.saveDocument(to: existing)
            return
        }

        let panel = NSSavePanel()
        panel.title = "Guardar obra (.avpp)"
        panel.prompt = "Guardar"
        panel.allowedContentTypes = [.avppDocument]
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = "\(model.documentDisplayTitle).avpp"

        if panel.runModal() == .OK, let url = panel.url {
            model.saveDocument(to: url)
        }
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

// MARK: - New Document Sheet (⌘N)

struct NewDocumentSheet: View {
    @Bindable var model: StudioModel
    @Binding var isPresented: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Nuevo pliego")
                    .font(.system(size: 16, weight: .semibold))
                Text("Elige el formato y el papel de algodón físico para iniciar una nueva obra.")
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
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(kind.swatchTint)
                                    .frame(width: 28, height: 28)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(Color.black.opacity(0.12), lineWidth: 0.7)
                                    )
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
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text("Calidez del papel")
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    Text("\(Int((model.newDocWarmthDraft * 100).rounded()))%")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Slider(
                    value: Binding(
                        get: { Double(model.newDocWarmthDraft) },
                        set: { model.newDocWarmthDraft = Float($0) }
                    ),
                    in: 0.0...1.0
                )
                .controlSize(.small)
            }

            Divider()

            HStack {
                Spacer()
                Button("Cancelar") {
                    isPresented = false
                }
                .keyboardShortcut(.cancelAction)

                Button("Crear pliego") {
                    model.createNewDocument(
                        preset: model.newDocPresetDraft,
                        support: model.newDocSupportDraft,
                        warmth: model.newDocWarmthDraft
                    )
                    isPresented = false
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
        .onAppear {
            model.newDocPresetDraft = model.canvasPreset
            model.newDocSupportDraft = model.supportKind
            model.newDocWarmthDraft = model.supportWarmth
        }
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
