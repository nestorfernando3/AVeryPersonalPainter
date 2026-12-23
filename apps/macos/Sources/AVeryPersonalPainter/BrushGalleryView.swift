import AVeryPersonalPainterCore
import AppKit
import SwiftUI

// MARK: - Real GPU Brushstroke Preview Strip (100 % Pure Display P3 Cotton Paper Frame)

/// Displays the live Retina (`420×96`, `scale: 2.0`) GPU-rendered stroke strip from
/// `engine_render_brush_preview_rgba8` inside a warm cotton-paper frame, falling back gracefully
/// to a characteristic procedural stroke before the Metal engine attaches.
/// Strictly protected from Liquid Glass tint or refraction to preserve pigment fidelity.
struct BrushStrokePreviewStrip: View {
    let tool: ToolChoice
    let previewImage: CGImage?
    let accentColor: Color
    var height: CGFloat = 44
    var cornerRadius: CGFloat = 9

    var body: some View {
        ZStack {
            // Warm cotton paper frame base (opaque Display P3)
            AtelierPalette.cottonPaperFrame

            if let cgImage = previewImage {
                Image(decorative: cgImage, scale: 2.0, orientation: .up)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
            } else {
                ProceduralBrushStrokeFallback(tool: tool, accentColor: accentColor)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                .strokeBorder(Color.black.opacity(0.11), lineWidth: 0.75)
        )
        .shadow(color: .black.opacity(0.05), radius: 2, y: 1)
    }
}

private struct ProceduralBrushStrokeFallback: View {
    let tool: ToolChoice
    let accentColor: Color

    var body: some View {
        Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let midY = h * 0.52

            var basePath = Path()
            basePath.move(to: CGPoint(x: w * 0.08, y: midY + h * 0.10))
            basePath.addCurve(
                to: CGPoint(x: w * 0.92, y: midY - h * 0.08),
                control1: CGPoint(x: w * 0.34, y: midY - h * 0.34),
                control2: CGPoint(x: w * 0.66, y: midY + h * 0.32)
            )

            switch tool {
            case .watercolorRound:
                ctx.stroke(basePath, with: .color(accentColor.opacity(0.28)), style: StrokeStyle(lineWidth: h * 0.36, lineCap: .round))
                ctx.stroke(basePath, with: .color(accentColor.opacity(0.65)), style: StrokeStyle(lineWidth: h * 0.22, lineCap: .round))

            case .watercolorMop:
                ctx.stroke(basePath, with: .color(accentColor.opacity(0.20)), style: StrokeStyle(lineWidth: h * 0.66, lineCap: .round))
                ctx.stroke(basePath, with: .color(accentColor.opacity(0.36)), style: StrokeStyle(lineWidth: h * 0.44, lineCap: .round))

            case .watercolorFlat:
                ctx.stroke(basePath, with: .color(accentColor.opacity(0.68)), style: StrokeStyle(lineWidth: h * 0.32, lineCap: .butt, lineJoin: .miter))

            case .watercolorLiner:
                ctx.stroke(basePath, with: .color(accentColor.opacity(0.84)), style: StrokeStyle(lineWidth: max(1.6, h * 0.06), lineCap: .round))

            case .watercolorFilbert:
                ctx.stroke(basePath, with: .color(accentColor.opacity(0.26)), style: StrokeStyle(lineWidth: h * 0.44, lineCap: .round))
                ctx.stroke(basePath, with: .color(accentColor.opacity(0.56)), style: StrokeStyle(lineWidth: h * 0.26, lineCap: .round))

            case .watercolorFan:
                for idx in -2...2 {
                    let dy = CGFloat(idx) * (h * 0.085)
                    let shifted = basePath.applying(CGAffineTransform(translationX: 0, y: dy))
                    ctx.stroke(shifted, with: .color(accentColor.opacity(0.56 - abs(Double(idx)) * 0.08)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                }

            case .watercolorDryBristle:
                for idx in -2...2 {
                    let dy = CGFloat(idx) * (h * 0.06)
                    let shifted = basePath.applying(CGAffineTransform(translationX: 0, y: dy))
                    ctx.stroke(shifted, with: .color(accentColor.opacity(0.62)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round, dash: [8, 3.5, 4, 2.5]))
                }

            case .watercolorSplatter:
                let drops: [(CGFloat, CGFloat, CGFloat)] = [
                    (0.16, 0.56, 4.5), (0.28, 0.34, 7.0), (0.37, 0.66, 3.5),
                    (0.48, 0.48, 9.0), (0.58, 0.28, 4.0), (0.67, 0.60, 6.5),
                    (0.76, 0.42, 5.0), (0.85, 0.54, 3.0), (0.43, 0.32, 2.6),
                ]
                for (rx, ry, r) in drops {
                    let rect = CGRect(x: w * rx - r, y: h * ry - r, width: r * 2, height: r * 2)
                    ctx.fill(Path(ellipseIn: rect), with: .color(accentColor.opacity(0.54)))
                }

            case .waterBrush:
                ctx.stroke(basePath, with: .color(AtelierPalette.ceruleanLight.opacity(0.32)), style: StrokeStyle(lineWidth: h * 0.44, lineCap: .round))
                ctx.stroke(basePath, with: .color(AtelierPalette.ceruleanWet.opacity(0.45)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round, dash: [4, 3]))

            case .absorbentSponge:
                ctx.stroke(basePath, with: .color(accentColor.opacity(0.24)), style: StrokeStyle(lineWidth: h * 0.56, lineCap: .round))
                ctx.stroke(basePath, with: .color(AtelierPalette.cottonPaperFrame.opacity(0.92)), style: StrokeStyle(lineWidth: h * 0.28, lineCap: .round, dash: [6, 5]))

            case .gouacheOpaque:
                ctx.stroke(basePath, with: .color(accentColor.opacity(0.96)), style: StrokeStyle(lineWidth: h * 0.34, lineCap: .round))

            case .sumiCalligraphy:
                let ink = LiquidGlassTokens.MediaPreview.sumiInk
                ctx.stroke(basePath, with: .color(ink), style: StrokeStyle(lineWidth: h * 0.26, lineCap: .round))
                let tail = basePath.applying(CGAffineTransform(translationX: 4, y: 1.5))
                ctx.stroke(tail, with: .color(ink.opacity(0.40)), style: StrokeStyle(lineWidth: 2.0, dash: [10, 4]))

            case .dipPenInk:
                let ink = LiquidGlassTokens.MediaPreview.dipPenInk
                ctx.stroke(basePath, with: .color(ink), style: StrokeStyle(lineWidth: 1.7, lineCap: .round))

            case .graphite2H:
                let lead = LiquidGlassTokens.MediaPreview.graphite2H
                ctx.stroke(basePath, with: .color(lead), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))

            case .graphite2B:
                let lead = LiquidGlassTokens.MediaPreview.graphite2B
                ctx.stroke(basePath, with: .color(lead), style: StrokeStyle(lineWidth: 3.4, lineCap: .round))

            case .graphite6B:
                let lead = LiquidGlassTokens.MediaPreview.graphite6B
                ctx.stroke(basePath, with: .color(lead), style: StrokeStyle(lineWidth: 6.2, lineCap: .round))

            case .willowCharcoal:
                let charcoal = LiquidGlassTokens.MediaPreview.willowCharcoal
                ctx.stroke(basePath, with: .color(charcoal.opacity(0.45)), style: StrokeStyle(lineWidth: 11.0, lineCap: .round))
                ctx.stroke(basePath, with: .color(charcoal), style: StrokeStyle(lineWidth: 6.5, lineCap: .round, dash: [6, 1.5]))

            case .kneadedEraser:
                let shade = LiquidGlassTokens.MediaPreview.kneadedEraserShade
                ctx.stroke(basePath, with: .color(shade), style: StrokeStyle(lineWidth: h * 0.56, lineCap: .round))
                ctx.stroke(basePath, with: .color(AtelierPalette.cottonPaperFrame), style: StrokeStyle(lineWidth: h * 0.26, lineCap: .round))

            case .maskingFluid:
                let latex = LiquidGlassTokens.MediaPreview.maskingLatex.opacity(0.55)
                ctx.stroke(basePath, with: .color(latex), style: StrokeStyle(lineWidth: h * 0.30, lineCap: .round))
                ctx.stroke(basePath, with: .color(latex.opacity(0.9)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))

            case .maskRemover:
                let latex = LiquidGlassTokens.MediaPreview.maskingLatex.opacity(0.45)
                ctx.stroke(basePath, with: .color(latex), style: StrokeStyle(lineWidth: h * 0.34, lineCap: .round, dash: [h * 0.5, h * 0.35]))
            }
        }
    }
}

// MARK: - Visual 20-Brush Liquid Glass Atelier Gallery

/// Museum-grade 484 pt floating Liquid Glass Brush Gallery organizing all 20 curated real-media
/// instruments into 4 traveling-lens tabs (*Acuarela · 10*, *Gouache y Tinta · 3*,
/// *Grafito y Secos · 5*, *Reserva · 2*) with untouched Retina GPU stroke strips, adaptive row-aligned height,
/// and high-contrast 1-click favorite pinning.
struct BrushGalleryView: View {
    @Bindable var model: StudioModel
    var maxAvailableHeight: CGFloat = 760
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
    ]

    private var accentForeground: Color {
        LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
    }

    private var gridMaxScrollHeight: CGFloat {
        // Reserve clean headroom for header + category tabs + padding and saved brushes (~152 pt)
        max(maxAvailableHeight - 152, 240)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            headerBar
            categoryTabBar
            customBrushRow
            adaptiveGalleryGrid
        }
        .padding(14)
        .frame(width: 484)
        .liquidGlassPanel(cornerRadius: 22, tone: .regular, interactive: false, shadowRadius: 26, shadowY: 12)
        .onAppear {
            model.ensureBrushPreviewsLoaded(for: model.selectedGalleryCategory.tools)
        }
        .onChange(of: model.selectedGalleryCategory) { _, nextCategory in
            model.ensureBrushPreviewsLoaded(for: nextCategory.tools)
        }
    }

    private var headerBar: some View {
        let starTint = LiquidGlassTokens.Palette.studioGold(for: colorScheme, contrast: colorSchemeContrast)

        return HStack(spacing: 10) {
            ToolGlyph(
                tool: model.selectedTool,
                size: 18,
                tint: accentForeground
            )
            .frame(width: 30, height: 30)
            .liquidGlassCard(cornerRadius: 9.5, isSelected: true, accent: accentForeground)

            VStack(alignment: .leading, spacing: 2) {
                Text(StudioL10n.string("GALERÍA DE ÚTILES"))
                    .font(LiquidGlassTokens.Typography.sectionHeader)
                    .tracking(0.9)
                    .foregroundStyle(colorScheme == .dark ? Color.primary.opacity(0.76) : Color.secondary)
                Text(StudioL10n.string("20 instrumentos físicos · \(model.selectedTool.name)"))
                    .font(LiquidGlassTokens.Typography.controlTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }

            Spacer()

            HStack(spacing: 3) {
                Image(systemName: "star.fill")
                    .font(LiquidGlassTokens.Typography.nano)
                    .foregroundStyle(starTint)
                Text(verbatim: "\(model.favoriteTools.count)/\(StudioModel.maxFavoriteTools)")
                    .font(LiquidGlassTokens.Typography.monoCaptionSemibold)
                    .monospacedDigit()
                    .foregroundStyle(colorScheme == .dark ? Color.primary.opacity(0.94) : .secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .background(
                Capsule()
                    .fill(LiquidGlassTokens.innerCardFill(for: colorScheme))
            )
            .overlay(
                Capsule()
                    .strokeBorder(LiquidGlassTokens.bezelRim(for: colorScheme), lineWidth: 0.7)
            )
            .help(StudioL10n.string("Haz clic en la estrella de cualquier útil para fijarlo en los 6 favoritos"))
            .accessibilityElement(children: .combine)
            .accessibilityLabel(StudioL10n.string("Útiles favoritos: \(model.favoriteTools.count) de \(StudioModel.maxFavoriteTools)"))

            LiquidGlassKeycap(text: ShortcutsCatalog.entry(for: .toggleBrushGallery).displayKeys)
                .accessibilityHidden(true)

            Button {
                model.toggleBrushGallery()
            } label: {
                Image(systemName: "xmark")
                    .font(LiquidGlassTokens.Typography.captionSemibold)
                    .foregroundStyle(colorScheme == .dark ? Color.primary.opacity(0.80) : Color.secondary)
                    .frame(width: 24, height: 24)
                    .background(
                        Circle()
                            .fill(LiquidGlassTokens.innerCardFill(for: colorScheme))
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(LiquidGlassTokens.bezelRim(for: colorScheme), lineWidth: 0.7)
                    )
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.92))
            .help(StudioL10n.string("Cerrar galería de útiles (B / Esc)"))
            .accessibilityLabel(StudioL10n.string("Cerrar galería de útiles"))
        }
    }

    private var categoryTabBar: some View {
        LiquidGlassSegmentedControl(
            options: Array(ToolCategoryChoice.allCases),
            selection: $model.selectedGalleryCategory,
            cornerRadius: 10,
            padding: 3.5,
            spacing: 5
        ) { category, isSelected in
            let dark = colorScheme == .dark
            let activeBadgeText: Color = dark
                ? LiquidGlassTokens.aquaCeruleanLight
                : accentForeground
            let activeBadgeFill: Color = dark
                ? accentForeground.opacity(0.24)
                : accentForeground.opacity(0.16)
            let inactiveBadgeFill: Color = dark
                ? Color.black.opacity(0.28)
                : Color.primary.opacity(0.09)

            HStack(spacing: 5) {
                Image(systemName: category.symbolName)
                    .font(LiquidGlassTokens.Typography.captionSemibold)
                Text(category.label)
                    .font(isSelected ? LiquidGlassTokens.Typography.labelSemibold : LiquidGlassTokens.Typography.labelMedium)
                    .lineLimit(1)
                Text(verbatim: "\(category.tools.count)")
                    .font(LiquidGlassTokens.Typography.monoCaptionSemibold)
                    .monospacedDigit()
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule()
                            .fill(isSelected ? activeBadgeFill : inactiveBadgeFill)
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                accentForeground.opacity(dark && isSelected ? 0.56 : 0.0),
                                lineWidth: 0.65
                            )
                    )
                    .foregroundStyle(
                        isSelected
                            ? activeBadgeText
                            : (dark ? Color.primary.opacity(0.76) : Color.secondary)
                    )
            }
            .padding(.vertical, 6.5)
            .padding(.horizontal, 6)
            .foregroundStyle(
                isSelected
                    ? Color.primary
                    : (dark ? Color.primary.opacity(0.78) : Color.secondary)
            )
        }
    }

    private var customBrushRow: some View {
        HStack(spacing: 8) {
            Button {
                StudioFilePanels.saveCurrentBrush(model: model)
            } label: {
                Label(StudioL10n.string("Guardar pincel"), systemImage: "plus")
            }
            .help(StudioL10n.string("Guarda el útil actual con su tamaño, agua, carga y dinámica"))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(model.brushSettings.customBrushes) { brush in
                        Button(brush.name) { model.brushSettings.applyCustomBrush(brush) }
                            .contextMenu {
                                Button(StudioL10n.string("Eliminar pincel"), role: .destructive) {
                                    model.brushSettings.deleteCustomBrush(id: brush.id)
                                }
                            }
                    }
                }
            }
        }
        .controlSize(.small)
    }

    private var gridContent: some View {
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(model.selectedGalleryCategory.tools) { tool in
                brushCard(tool)
            }
        }
        .padding(.vertical, 2)
    }

    private var adaptiveGalleryGrid: some View {
        AdaptiveVerticalScrollContainer(
            maxHeight: gridMaxScrollHeight,
            showsIndicators: true,
            showOverflowEdgeMask: true
        ) {
            gridContent
        }
        .frame(maxHeight: gridMaxScrollHeight, alignment: .top)
    }

    private func brushCard(_ tool: ToolChoice) -> some View {
        let isSelected = model.selectedTool == tool && !model.stylusEraserActive
        let favoriteSlot = model.favoriteSlotNumber(for: tool)
        let isPinned = favoriteSlot != nil
        let strokeAccent = tool.isMasking
            ? LiquidGlassTokens.MediaPreview.maskingFluidStroke
            : tool.isDryMedia
            ? LiquidGlassTokens.MediaPreview.dryMediaStroke
            : (model.activeRecipe.isCleanWater ? AtelierPalette.ceruleanWet : model.activeDisplayRecipeColor)

        return ZStack(alignment: .topTrailing) {
            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                model.selectTool(tool)
            } label: {
                VStack(alignment: .leading, spacing: 5.5) {
                    // Untouched pure Display P3 GPU stroke strip on cotton paper
                    BrushStrokePreviewStrip(
                        tool: tool,
                        previewImage: model.brushPreviews[tool],
                        accentColor: strokeAccent,
                        height: 42,
                        cornerRadius: 8.5
                    )

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 5.5) {
                            ToolGlyph(
                                tool: tool,
                                size: 15,
                                tint: isSelected ? accentForeground : nil
                            )
                            .foregroundStyle(isSelected ? accentForeground : Color.primary.opacity(0.84))
                            Text(tool.name)
                                .font(LiquidGlassTokens.Typography.bodySemibold)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.88)
                            Spacer(minLength: 2)
                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(LiquidGlassTokens.Typography.body)
                                    .foregroundStyle(accentForeground)
                            }
                        }

                        Text(tool.subtitle)
                            .font(LiquidGlassTokens.Typography.micro)
                            .foregroundStyle(
                                colorScheme == .dark
                                    ? Color.primary.opacity(isSelected ? 0.86 : 0.76)
                                    : Color.secondary
                            )
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(7.5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .liquidGlassCard(cornerRadius: 14, isSelected: isSelected, accent: accentForeground)
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.975))
            .help("\(tool.name) — \(tool.subtitle)")
            .accessibilityLabel("\(tool.name), \(tool.subtitle)")
            .accessibilityValue(
                isSelected
                    ? StudioL10n.string("Seleccionado")
                    : (favoriteSlot.map { StudioL10n.string("Favorito tecla \($0)") } ?? "")
            )
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .accessibilityAction(named: Text(isPinned ? StudioL10n.string("Quitar de favoritos") : StudioL10n.string("Fijar en favoritos"))) {
                model.toggleFavoriteTool(tool)
            }

            // Tactile Favorite Pin / Unpin Star Pill with crisp high-contrast Light & Dark Mode legibility
            let pinnedForeground = LiquidGlassTokens.Palette.studioGold(for: colorScheme, contrast: colorSchemeContrast)
            let pinnedBackground: Color = colorScheme == .dark
                ? Color.black.opacity(0.82)
                : Color.white.opacity(0.94)
            let pinnedBorder: Color = pinnedForeground.opacity(colorScheme == .dark ? 0.76 : 0.54)
            let unpinnedForeground: Color = colorScheme == .dark
                ? Color.white.opacity(0.86)
                : Color.black.opacity(0.56)
            let unpinnedBackground: Color = colorScheme == .dark
                ? Color.black.opacity(0.68)
                : Color.white.opacity(0.88)
            let unpinnedBorder: Color = colorScheme == .dark
                ? Color.white.opacity(0.28)
                : Color.black.opacity(0.14)

            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                model.toggleFavoriteTool(tool)
            } label: {
                HStack(spacing: 2.5) {
                    Image(systemName: isPinned ? "star.fill" : "star")
                        .font(LiquidGlassTokens.Typography.tinySemibold)
                    if let slot = favoriteSlot {
                        Text(verbatim: "\(slot)")
                            .font(LiquidGlassTokens.Typography.monoMicro)
                            .monospacedDigit()
                    }
                }
                .foregroundStyle(isPinned ? pinnedForeground : unpinnedForeground)
                .padding(.horizontal, isPinned ? 6 : 5)
                .padding(.vertical, 3)
                .background(
                    Capsule()
                        .fill(isPinned ? pinnedBackground : unpinnedBackground)
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            isPinned ? pinnedBorder : unpinnedBorder,
                            lineWidth: isPinned ? 0.95 : 0.75
                        )
                )
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.34 : 0.12), radius: 2.5, y: 1)
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.90))
            .padding(11.5)
            .help(
                isPinned
                    ? StudioL10n.string("Quitar \(tool.name) de favoritos")
                    : StudioL10n.string("Fijar \(tool.name) en los 6 favoritos")
            )
            .accessibilityLabel(
                isPinned
                    ? StudioL10n.string("Quitar \(tool.name) de favoritos, tecla \(favoriteSlot ?? 0)")
                    : StudioL10n.string("Fijar \(tool.name) en favoritos")
            )
            .accessibilityAddTraits(isPinned ? .isSelected : [])
        }
    }
}
