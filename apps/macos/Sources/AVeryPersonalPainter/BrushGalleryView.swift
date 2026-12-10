import AVeryPersonalPainterCore
import AppKit
import SwiftUI

// MARK: - Real GPU Brushstroke Preview Strip (with Expressive Procedural Fallback)

/// Displays the live Retina (`420×96`, `scale: 2.0`) GPU-rendered stroke strip from
/// `engine_render_brush_preview_rgba8` inside a warm cotton-paper frame, falling back gracefully
/// to a characteristic procedural stroke before the Metal engine attaches.
struct BrushStrokePreviewStrip: View {
    let tool: ToolChoice
    let previewImage: CGImage?
    let accentColor: Color
    var height: CGFloat = 44
    var cornerRadius: CGFloat = 9

    var body: some View {
        ZStack {
            // Warm cotton paper frame base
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
                let ink = Color(.displayP3, red: 0.11, green: 0.11, blue: 0.12, opacity: 0.92)
                ctx.stroke(basePath, with: .color(ink), style: StrokeStyle(lineWidth: h * 0.26, lineCap: .round))
                let tail = basePath.applying(CGAffineTransform(translationX: 4, y: 1.5))
                ctx.stroke(tail, with: .color(ink.opacity(0.40)), style: StrokeStyle(lineWidth: 2.0, dash: [10, 4]))

            case .dipPenInk:
                let ink = Color(.displayP3, red: 0.10, green: 0.10, blue: 0.13, opacity: 0.94)
                ctx.stroke(basePath, with: .color(ink), style: StrokeStyle(lineWidth: 1.7, lineCap: .round))

            case .graphite2H:
                let lead = Color(.displayP3, red: 0.48, green: 0.47, blue: 0.46, opacity: 0.68)
                ctx.stroke(basePath, with: .color(lead), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))

            case .graphite2B:
                let lead = Color(.displayP3, red: 0.30, green: 0.30, blue: 0.31, opacity: 0.84)
                ctx.stroke(basePath, with: .color(lead), style: StrokeStyle(lineWidth: 3.4, lineCap: .round))

            case .graphite6B:
                let lead = Color(.displayP3, red: 0.18, green: 0.18, blue: 0.19, opacity: 0.92)
                ctx.stroke(basePath, with: .color(lead), style: StrokeStyle(lineWidth: 6.2, lineCap: .round))

            case .willowCharcoal:
                let charcoal = Color(.displayP3, red: 0.10, green: 0.10, blue: 0.10, opacity: 0.90)
                ctx.stroke(basePath, with: .color(charcoal.opacity(0.45)), style: StrokeStyle(lineWidth: 11.0, lineCap: .round))
                ctx.stroke(basePath, with: .color(charcoal), style: StrokeStyle(lineWidth: 6.5, lineCap: .round, dash: [6, 1.5]))

            case .kneadedEraser:
                let shade = Color(.displayP3, red: 0.36, green: 0.36, blue: 0.37, opacity: 0.25)
                ctx.stroke(basePath, with: .color(shade), style: StrokeStyle(lineWidth: h * 0.56, lineCap: .round))
                ctx.stroke(basePath, with: .color(AtelierPalette.cottonPaperFrame), style: StrokeStyle(lineWidth: h * 0.26, lineCap: .round))
            }
        }
    }
}

// MARK: - Visual 18-Brush Atelier Gallery

/// Museum-grade 484 pt visual Brush Gallery organizing all 18 curated real-media instruments into
/// 3 tabs (*Acuarela · 10*, *Gouache y Tinta · 3*, *Grafito y Secos · 5*) with Retina GPU stroke
/// strips, adaptive row-aligned height (never chopping rows in half), and 1-click favorite pinning.
struct BrushGalleryView: View {
    @Bindable var model: StudioModel
    var maxAvailableHeight: CGFloat = 760
    @Environment(\.colorScheme) private var colorScheme

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
    ]

    private var gridMaxScrollHeight: CGFloat {
        // Reserve clean headroom for header + category tabs + padding (~128 pt)
        max(maxAvailableHeight - 134, 240)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            headerBar
            categoryTabBar
            adaptiveGalleryGrid
        }
        .padding(16)
        .frame(width: 484)
        .background(
            ZStack {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(.regularMaterial)
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(AtelierPalette.glassTint(for: colorScheme))
            }
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(AtelierPalette.topEdgeSpecular(for: colorScheme), lineWidth: 0.9)
        )
        .shadow(color: .black.opacity(colorScheme == .dark ? 0.38 : 0.16), radius: 26, y: 12)
        .onAppear {
            model.ensureBrushPreviewsLoaded(for: model.selectedGalleryCategory.tools)
        }
        .onChange(of: model.selectedGalleryCategory) { _, nextCategory in
            model.ensureBrushPreviewsLoaded(for: nextCategory.tools)
        }
    }

    private var headerBar: some View {
        let starTint: Color = colorScheme == .dark
            ? Color(.displayP3, red: 1.0, green: 0.80, blue: 0.30, opacity: 1.0)
            : Color(.displayP3, red: 0.72, green: 0.42, blue: 0.06, opacity: 1.0)

        return HStack(spacing: 10) {
            ToolGlyph(tool: model.selectedTool, size: 18, tint: Color.accentColor)
                .frame(width: 30, height: 30)
                .background(Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.13), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.32), lineWidth: 0.75)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text("GALERÍA DE ÚTILES")
                    .font(.system(size: 10, weight: .semibold))
                    .tracking(0.9)
                    .foregroundStyle(.secondary)
                Text("18 instrumentos físicos · \(model.selectedTool.name)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }

            Spacer()

            HStack(spacing: 3) {
                Image(systemName: "star.fill")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(starTint)
                Text("\(model.favoriteTools.count)/\(StudioModel.maxFavoriteTools)")
                    .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(colorScheme == .dark ? Color.primary.opacity(0.92) : .secondary)
            }
            .padding(.horizontal, 7.5)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(colorScheme == .dark ? Color.white.opacity(0.11) : Color.primary.opacity(0.055))
            )
            .overlay(
                Capsule()
                    .strokeBorder(colorScheme == .dark ? Color.white.opacity(0.18) : Color.primary.opacity(0.09), lineWidth: 0.7)
            )
            .help("Haz clic en la estrella de cualquier útil para fijarlo en los 6 favoritos")

            Text("B")
                .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))

            Button {
                model.toggleBrushGallery()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(Color.primary.opacity(0.06)))
            }
            .buttonStyle(.plain)
            .help("Cerrar galería de útiles (B / Esc)")
        }
    }

    private var categoryTabBar: some View {
        HStack(spacing: 5) {
            ForEach(ToolCategoryChoice.allCases) { category in
                let isSelected = model.selectedGalleryCategory == category
                Button {
                    withAnimation(.snappy(duration: 0.18)) {
                        model.selectedGalleryCategory = category
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: category.symbolName)
                            .font(.system(size: 10, weight: .semibold))
                        Text(category.label)
                            .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                        Text("\(category.tools.count)")
                            .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                            .monospacedDigit()
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                Capsule()
                                    .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.07))
                            )
                            .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6.5)
                    .padding(.horizontal, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(
                                isSelected
                                    ? Color(nsColor: .controlBackgroundColor).opacity(colorScheme == .dark ? 0.90 : 0.96)
                                    : Color.clear
                            )
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(
                                isSelected ? Color.primary.opacity(0.10) : Color.clear,
                                lineWidth: 0.75
                            )
                    )
                    .foregroundStyle(isSelected ? .primary : .secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3.5)
        .background(Color.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }

    private var gridContent: some View {
        LazyVGrid(columns: columns, spacing: 10) {
            ForEach(model.selectedGalleryCategory.tools) { tool in
                brushCard(tool)
            }
        }
        .padding(.vertical, 2)
    }

    private var adaptiveGalleryGrid: some View {
        ViewThatFits(in: .vertical) {
            gridContent
                .fixedSize(horizontal: false, vertical: true)

            ScrollView(.vertical, showsIndicators: true) {
                gridContent
                    .padding(.vertical, 8)
            }
            .frame(maxHeight: gridMaxScrollHeight)
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0.0),
                        .init(color: .black, location: 0.03),
                        .init(color: .black, location: 0.97),
                        .init(color: .clear, location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        .frame(maxHeight: gridMaxScrollHeight, alignment: .top)
    }

    private func brushCard(_ tool: ToolChoice) -> some View {
        let isSelected = model.selectedTool == tool && !model.stylusEraserActive
        let favoriteSlot = model.favoriteSlotNumber(for: tool)
        let isPinned = favoriteSlot != nil
        let strokeAccent = tool.isDryMedia
            ? Color(.displayP3, red: 0.22, green: 0.22, blue: 0.24, opacity: 1.0)
            : (model.activeRecipe.isCleanWater ? AtelierPalette.ceruleanWet : model.activeDisplayRecipeColor)

        return ZStack(alignment: .topTrailing) {
            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                model.selectTool(tool)
            } label: {
                VStack(alignment: .leading, spacing: 7) {
                    BrushStrokePreviewStrip(
                        tool: tool,
                        previewImage: model.brushPreviews[tool],
                        accentColor: strokeAccent,
                        height: 46,
                        cornerRadius: 8.5
                    )

                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 5.5) {
                            ToolGlyph(
                                tool: tool,
                                size: 15,
                                tint: isSelected ? Color.accentColor : nil
                            )
                            .foregroundStyle(isSelected ? Color.accentColor : Color.primary.opacity(0.82))
                            Text(tool.name)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.88)
                            Spacer(minLength: 2)
                            if isSelected {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(Color.accentColor)
                            }
                        }

                        Text(tool.subtitle)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(
                            isSelected
                                ? Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.12)
                                : Color.primary.opacity(colorScheme == .dark ? 0.05 : 0.035)
                        )
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.accentColor.opacity(0.75) : Color.primary.opacity(0.085),
                            lineWidth: isSelected ? 1.35 : 0.75
                        )
                )
            }
            .buttonStyle(.plain)
            .help("\(tool.name) — \(tool.subtitle)")

            // Tactile Favorite Pin / Unpin Star Pill with crisp high-contrast Light & Dark Mode badges
            let pinnedForeground: Color = colorScheme == .dark
                ? Color(.displayP3, red: 1.0, green: 0.80, blue: 0.28, opacity: 1.0)
                : Color(.displayP3, red: 0.72, green: 0.42, blue: 0.05, opacity: 1.0)
            let pinnedBackground: Color = colorScheme == .dark
                ? Color(.displayP3, red: 0.11, green: 0.105, blue: 0.10, opacity: 0.92)
                : Color.white.opacity(0.92)
            let pinnedBorder: Color = colorScheme == .dark
                ? Color(.displayP3, red: 1.0, green: 0.78, blue: 0.28, opacity: 0.76)
                : AtelierPalette.amberUnsaved.opacity(0.52)
            let unpinnedForeground: Color = colorScheme == .dark
                ? Color.white.opacity(0.82)
                : Color.black.opacity(0.52)
            let unpinnedBackground: Color = colorScheme == .dark
                ? Color.black.opacity(0.64)
                : Color.white.opacity(0.84)
            let unpinnedBorder: Color = colorScheme == .dark
                ? Color.white.opacity(0.26)
                : Color.black.opacity(0.14)

            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                model.toggleFavoriteTool(tool)
            } label: {
                HStack(spacing: 2.5) {
                    Image(systemName: isPinned ? "star.fill" : "star")
                        .font(.system(size: 9, weight: .bold))
                    if let slot = favoriteSlot {
                        Text("\(slot)")
                            .font(.system(size: 8.5, weight: .bold, design: .monospaced))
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
            .buttonStyle(.plain)
            .padding(13)
            .help(
                isPinned
                    ? "Quitar \(tool.name) de favoritos"
                    : "Fijar \(tool.name) en los 6 favoritos"
            )
        }
    }
}
