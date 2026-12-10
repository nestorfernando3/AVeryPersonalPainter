import AVeryPersonalPainterCore
import AppKit
import SwiftUI

// MARK: - Ergonomic Sculpted Artist Kidney Palette Silhouette

/// Smooth C1-continuous ergonomic painter's kidney palette silhouette with a lush rounded upper lobe,
/// sweeping convex outer arc, gentle inward waist concavity on the lower-left, and softly rounded
/// lower thumb lobe. Implements `InsettableShape` so `.strokeBorder` and `.glassEffect` hug the
/// exact perimeter without distortion.
struct ArtistKidneyPaletteShape: InsettableShape {
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> Self {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: insetAmount, dy: insetAmount)
        guard r.width > 1, r.height > 1 else {
            return Path()
        }

        func pt(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
            CGPoint(x: r.minX + nx * r.width, y: r.minY + ny * r.height)
        }

        var path = Path()
        // P0: Top crown (horizontal tangent)
        path.move(to: pt(0.48, 0.025))

        // P0 -> P1: Sweeping upper-right shoulder into right belly (vertical tangent)
        path.addCurve(
            to: pt(0.965, 0.440),
            control1: pt(0.740, 0.025),
            control2: pt(0.965, 0.175)
        )

        // P1 -> P2: Generous lower-right arc to rounded base (horizontal tangent)
        path.addCurve(
            to: pt(0.520, 0.975),
            control1: pt(0.965, 0.705),
            control2: pt(0.810, 0.975)
        )

        // P2 -> P3: Lower base curving smoothly up into lower-left thumb lobe (vertical tangent)
        path.addCurve(
            to: pt(0.145, 0.805),
            control1: pt(0.280, 0.975),
            control2: pt(0.145, 0.915)
        )

        // P3 -> P4: Ergonomic inward kidney waist concavity (vertical tangent)
        path.addCurve(
            to: pt(0.215, 0.555),
            control1: pt(0.145, 0.705),
            control2: pt(0.215, 0.645)
        )

        // P4 -> P5: Waist sweeping outward into plush upper-left cheek (vertical tangent)
        path.addCurve(
            to: pt(0.045, 0.295),
            control1: pt(0.215, 0.465),
            control2: pt(0.045, 0.405)
        )

        // P5 -> P0: Upper-left dome returning smoothly to top crown (horizontal tangent)
        path.addCurve(
            to: pt(0.480, 0.025),
            control1: pt(0.045, 0.115),
            control2: pt(0.220, 0.025)
        )

        path.closeSubpath()
        return path
    }
}

// MARK: - AQUA • Atelier Sculpted Crystal Kidney Palette

/// Sculpted 3D Liquid Glass painter's kidney palette crowning the AQUA • Atelier sidebar:
/// - Native macOS 26 `.glassEffect(.regular, in: ArtistKidneyPaletteShape())` with optical fallback
/// - Bright top-left Fresnel specular bevel, sculpted interior glass thickness rim, and concave
///   crystal thumbhole depression on the lower-left lobe
/// - Translucent living watercolor wash blooming gently inside the central mixing terrace (tap to
///   open the full `672×672` Porcelain Physical Palette)
/// - Up to 7 concave luminous pigment wells arranged along a graceful chromatic arc, rendered in
///   pure untouched Display P3 color with zero glass tint over the swatches
struct AquaKidneyPaletteView: View {
    @Bindable var model: StudioModel

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var _hoveredPigmentID = SwiftUI.State<Int?>(initialValue: nil)
    private var _isHoveringCenterTerrace = SwiftUI.State<Bool>(initialValue: false)

    private var hoveredPigmentID: Int? {
        get { _hoveredPigmentID.wrappedValue }
        nonmutating set { _hoveredPigmentID.wrappedValue = newValue }
    }

    private var isHoveringCenterTerrace: Bool {
        get { _isHoveringCenterTerrace.wrappedValue }
        nonmutating set { _isHoveringCenterTerrace.wrappedValue = newValue }
    }

    init(model: StudioModel) {
        self.model = model
    }

    private static let plateWidth: CGFloat = 214
    private static let plateHeight: CGFloat = 222
    private static let wellDiameter: CGFloat = 31

    /// Graceful outer arc anchors normalized inside `(214 × 222)` with uniform ~11–13 pt glass rim
    /// clearance and generous central watercolor mixing terrace.
    private static let arcAnchors: [CGPoint] = [
        CGPoint(x: 0.195, y: 0.260),
        CGPoint(x: 0.415, y: 0.145),
        CGPoint(x: 0.655, y: 0.180),
        CGPoint(x: 0.822, y: 0.340),
        CGPoint(x: 0.832, y: 0.545),
        CGPoint(x: 0.730, y: 0.740),
        CGPoint(x: 0.530, y: 0.855),
    ]

    /// Chromatic priority sweep matching the AQUA • Atelier reference arc:
    /// sky/cobalt blue -> ultramarine -> crimson/rose -> golden yellow -> viridian -> burnt earth -> violet/slate.
    private static let chromaticPriorityGroups: [[Int]] = [
        [7, 8],
        [0],
        [6, 5],
        [1, 3, 4],
        [9],
        [10, 2],
        [12, 11],
    ]

    private struct PositionedWell: Identifiable {
        let pigment: PigmentMetadata
        let center: CGPoint

        var id: Int { pigment.id }
    }

    private var increaseContrast: Bool {
        colorSchemeContrast == .increased
    }

    private var activeDominantSlot: Int? {
        model.activeRecipe.isCleanWater ? nil : model.activeRecipe.dominantSlot
    }

    private var showcasePigments: [PigmentMetadata] {
        let visible = model.visibleFactoryPigments()
        guard !visible.isEmpty else { return [] }
        if visible.count <= 7 {
            return orderedForChromaticArc(visible)
        }

        let byID = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, $0) })
        var picked: [PigmentMetadata] = []
        var usedIDs: Set<Int> = []

        for group in Self.chromaticPriorityGroups {
            if let matchID = group.first(where: { byID[$0] != nil && !usedIDs.contains($0) }),
               let pigment = byID[matchID] {
                picked.append(pigment)
                usedIDs.insert(matchID)
            }
        }

        if picked.count < 7 {
            for pigment in visible where !usedIDs.contains(pigment.id) {
                picked.append(pigment)
                usedIDs.insert(pigment.id)
                if picked.count == 7 { break }
            }
        }

        return Array(picked.prefix(7))
    }

    private var positionedWells: [PositionedWell] {
        let pigments = showcasePigments
        let indices = anchorIndices(forCount: pigments.count)
        return zip(pigments, indices).map { pigment, anchorIndex in
            let normalized = Self.arcAnchors[anchorIndex]
            return PositionedWell(
                pigment: pigment,
                center: CGPoint(
                    x: normalized.x * Self.plateWidth,
                    y: normalized.y * Self.plateHeight
                )
            )
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            kidneyGlassPlate
                .frame(width: Self.plateWidth, height: Self.plateHeight)

            paletteCaptionBar
        }
    }

    // MARK: - Sculpted 3D Liquid Glass Kidney Plate

    private var kidneyGlassPlate: some View {
        let wells = positionedWells
        let terraceCenter = CGPoint(x: Self.plateWidth * 0.495, y: Self.plateHeight * 0.495)

        return ZStack {
            // 1. Sculpted Liquid Glass kidney slab with native macOS 26 refraction + optical fallback
            sculptedGlassBase

            // 2. Soft living translucent watercolor center bloom gently bleeding inward from wells
            watercolorCenterBloom(wells: wells, terraceCenter: terraceCenter)
                .clipShape(ArtistKidneyPaletteShape().inset(by: 6))
                .allowsHitTesting(false)

            // 3. Sculpted 3D crystal bevel rim, interior glass thickness contour & top-left skylight
            sculptedBevelHighlights
                .allowsHitTesting(false)

            // 4. Interactive central mixing terrace tap area -> opens full 672×672 Porcelain Palette
            centralMixingTerraceButton(at: terraceCenter)

            // 5. Authentic sculpted concave crystal thumbhole depression on the lower-left lobe
            sculptedThumbhole
                .position(
                    x: Self.plateWidth * 0.305,
                    y: Self.plateHeight * 0.775
                )
                .allowsHitTesting(false)

            // 6. 7 concave luminous Display P3 pigment wells sitting strictly above glass layers
            //    so zero glass tint or blur ever alters Display P3 pigment fidelity
            ForEach(wells) { well in
                concavePigmentWell(
                    pigment: well.pigment,
                    isSelected: activeDominantSlot == well.pigment.id
                )
                .position(well.center)
            }
        }
        .shadow(
            color: colorScheme == .dark
                ? Color.black.opacity(0.50)
                : Color(.displayP3, red: 0.16, green: 0.25, blue: 0.35, opacity: 0.18),
            radius: colorScheme == .dark ? 15 : 13,
            x: 1.5,
            y: 7.5
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.30 : 0.07),
            radius: 3,
            x: 0,
            y: 1.5
        )
    }

    @ViewBuilder
    private var sculptedGlassBase: some View {
        let shape = ArtistKidneyPaletteShape()
        let baseGlassSheen = LinearGradient(
            colors: colorScheme == .dark
                ? [
                    Color(.displayP3, red: 0.24, green: 0.28, blue: 0.33, opacity: reduceTransparency ? 0.94 : 0.30),
                    Color(.displayP3, red: 0.12, green: 0.14, blue: 0.17, opacity: reduceTransparency ? 0.96 : 0.42),
                    Color(.displayP3, red: 0.18, green: 0.22, blue: 0.27, opacity: reduceTransparency ? 0.94 : 0.28),
                ]
                : [
                    Color(.displayP3, red: 1.0, green: 1.0, blue: 1.0, opacity: reduceTransparency ? 0.95 : 0.62),
                    Color(.displayP3, red: 0.93, green: 0.96, blue: 0.99, opacity: reduceTransparency ? 0.94 : 0.36),
                    Color(.displayP3, red: 0.87, green: 0.93, blue: 0.98, opacity: reduceTransparency ? 0.92 : 0.44),
                ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        if #available(macOS 26.0, *) {
            let baseGlass: Glass = .regular
            let resolvedGlass: Glass = if let tint = LiquidGlassTokens.darkAdaptiveGlassTint(for: colorScheme) {
                baseGlass.tint(tint)
            } else {
                baseGlass
            }

            shape
                .fill(baseGlassSheen)
                .glassEffect(resolvedGlass, in: shape)
        } else {
            ZStack {
                if !reduceTransparency {
                    shape.fill(.regularMaterial)
                }
                shape.fill(LiquidGlassTokens.fallbackSurfaceWash(for: colorScheme, reduceTransparency: reduceTransparency))
                shape.fill(baseGlassSheen)
            }
        }
    }

    private func watercolorCenterBloom(wells: [PositionedWell], terraceCenter: CGPoint) -> some View {
        let bleedPeakOpacity: Double = colorScheme == .dark ? 0.36 : 0.30
        let bleedMidOpacity: Double = colorScheme == .dark ? 0.15 : 0.13
        let activePeakOpacity: Double = colorScheme == .dark ? 0.34 : 0.24
        let activeMidOpacity: Double = colorScheme == .dark ? 0.12 : 0.09

        return ZStack {
            // Soft radial pastel clouds diffusing inward from each perimeter well
            ForEach(wells) { well in
                let driftX = well.center.x + (terraceCenter.x - well.center.x) * 0.44
                let driftY = well.center.y + (terraceCenter.y - well.center.y) * 0.44

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                well.pigment.swatchColor.opacity(bleedPeakOpacity),
                                well.pigment.swatchHighlight.opacity(bleedMidOpacity),
                                Color.clear,
                            ],
                            center: .center,
                            startRadius: 2,
                            endRadius: 38
                        )
                    )
                    .frame(width: 76, height: 76)
                    .position(x: driftX, y: driftY)
            }

            // Living active-recipe wash softly blooming in the central mixing terrace
            Circle()
                .fill(
                    RadialGradient(
                        colors: [
                            model.activeDisplayRecipeColor.opacity(activePeakOpacity),
                            model.activeDisplayRecipeColor.opacity(activeMidOpacity),
                            Color.clear,
                        ],
                        center: .center,
                        startRadius: 4,
                        endRadius: 48
                    )
                )
                .frame(width: 96, height: 96)
                .position(terraceCenter)
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 0.32),
                    value: model.activeRecipe
                )
        }
        .blur(radius: 10)
    }

    private var sculptedBevelHighlights: some View {
        let shape = ArtistKidneyPaletteShape()
        let innerShape = ArtistKidneyPaletteShape(insetAmount: 3.4)

        return ZStack {
            // Subtle upper-left overhead skylight crystal glaze across plate dome
            shape
                .inset(by: 1.5)
                .fill(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [
                                Color.white.opacity(0.14),
                                Color.white.opacity(0.03),
                                Color.clear,
                                Color(.displayP3, red: 0.56, green: 0.80, blue: 0.98, opacity: 0.06),
                            ]
                            : [
                                Color.white.opacity(0.58),
                                Color.white.opacity(0.14),
                                Color.clear,
                                Color(.displayP3, red: 0.66, green: 0.84, blue: 0.96, opacity: 0.12),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            // Outer thick crystal Fresnel refraction rim
            shape
                .strokeBorder(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [
                                Color.white.opacity(increaseContrast ? 0.64 : 0.44),
                                Color(.displayP3, red: 0.64, green: 0.84, blue: 0.98, opacity: 0.24),
                                Color.white.opacity(0.09),
                                Color(.displayP3, red: 0.72, green: 0.88, blue: 1.0, opacity: 0.30),
                            ]
                            : [
                                Color.white.opacity(0.98),
                                Color(.displayP3, red: 0.82, green: 0.91, blue: 0.98, opacity: 0.76),
                                Color(.displayP3, red: 0.36, green: 0.46, blue: 0.56, opacity: increaseContrast ? 0.44 : 0.24),
                                Color.white.opacity(0.86),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: increaseContrast ? 2.6 : 2.2
                )

            // Interior sculpted glass thickness contour catching caustic light
            innerShape
                .strokeBorder(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [
                                Color.white.opacity(0.24),
                                Color.clear,
                                Color.black.opacity(0.28),
                                Color.white.opacity(0.18),
                            ]
                            : [
                                Color(.displayP3, red: 0.46, green: 0.58, blue: 0.70, opacity: 0.22),
                                Color.white.opacity(0.54),
                                Color(.displayP3, red: 0.38, green: 0.50, blue: 0.62, opacity: 0.16),
                                Color.white.opacity(0.68),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.0
                )
        }
    }

    private func centralMixingTerraceButton(at center: CGPoint) -> some View {
        Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            model.togglePalette()
        } label: {
            Circle()
                .fill(
                    Color.white.opacity(
                        isHoveringCenterTerrace
                            ? (colorScheme == .dark ? 0.08 : 0.18)
                            : 0.001
                    )
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            colorScheme == .dark
                                ? Color.white.opacity(isHoveringCenterTerrace ? 0.26 : 0.0)
                                : Color.white.opacity(isHoveringCenterTerrace ? 0.72 : 0.0),
                            lineWidth: 0.9
                        )
                )
                .frame(width: 78, height: 78)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            if reduceMotion {
                isHoveringCenterTerrace = hovering
            } else {
                withAnimation(.easeOut(duration: 0.16)) {
                    isHoveringCenterTerrace = hovering
                }
            }
        }
        .position(center)
        .help("Abrir paleta física de porcelana (P)")
        .accessibilityLabel("Abrir paleta física de porcelana")
    }

    private var sculptedThumbhole: some View {
        let thumbShape = Ellipse()

        return ZStack {
            // Concave recessed crystal interior (darker upper-left wall, luminous lower-right bounce)
            thumbShape
                .fill(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [
                                Color.black.opacity(0.46),
                                Color(.displayP3, red: 0.16, green: 0.20, blue: 0.25, opacity: 0.30),
                                Color.white.opacity(0.14),
                            ]
                            : [
                                Color(.displayP3, red: 0.50, green: 0.58, blue: 0.67, opacity: 0.30),
                                Color(.displayP3, red: 0.86, green: 0.91, blue: 0.96, opacity: 0.28),
                                Color.white.opacity(0.64),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            // Recessed lip shadow + bright lower-right glass rim catchlight
            thumbShape
                .strokeBorder(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [
                                Color.black.opacity(0.62),
                                Color.white.opacity(0.10),
                                Color.white.opacity(0.42),
                            ]
                            : [
                                Color(.displayP3, red: 0.34, green: 0.44, blue: 0.55, opacity: 0.36),
                                Color.white.opacity(0.30),
                                Color.white.opacity(0.96),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.25
                )

            // Delicate outer bevel sheen around the thumbhole shoulder
            thumbShape
                .inset(by: -1.6)
                .strokeBorder(
                    LinearGradient(
                        colors: colorScheme == .dark
                            ? [Color.white.opacity(0.18), Color.clear]
                            : [Color.white.opacity(0.75), Color.clear],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.75
                )
        }
        .frame(width: 28, height: 22)
        .rotationEffect(.degrees(-22))
    }

    // MARK: - Concave Luminous Display P3 Pigment Well

    /// Renders a single concave pigment well with 100% pure Display P3 pigment color
    /// (`swatchHighlight / swatchColor / swatchDeep`), zero glass tint over the color,
    /// concave crystal bezel rim, wet droplet catchlight, and luminous active selection halo.
    private func concavePigmentWell(pigment: PigmentMetadata, isSelected: Bool) -> some View {
        let isHovered = hoveredPigmentID == pigment.id
        let wellSize = Self.wellDiameter
        let accent = LiquidGlassTokens.accentForeground(for: colorScheme)

        return Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            model.selectPigmentWell(slot: pigment.id)
        } label: {
            ZStack {
                // Luminous ambient selection halo behind the active well
                if isSelected {
                    Circle()
                        .fill(pigment.swatchColor.opacity(colorScheme == .dark ? 0.56 : 0.36))
                        .frame(width: wellSize + 10, height: wellSize + 10)
                        .blur(radius: 3.5)
                }

                // Sculpted concave crystal well recess collar (outside the Display P3 swatch)
                Circle()
                    .fill(
                        LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color.black.opacity(0.45), Color.white.opacity(0.18)]
                                : [Color(.displayP3, red: 0.48, green: 0.56, blue: 0.65, opacity: 0.24), Color.white.opacity(0.86)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: wellSize + 4, height: wellSize + 4)

                // PURE DISPLAY P3 pigment pool — never tinted or blurred by Liquid Glass
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                pigment.swatchHighlight,
                                pigment.swatchColor,
                                pigment.swatchDeep,
                            ],
                            center: UnitPoint(x: 0.34, y: 0.28),
                            startRadius: 1.5,
                            endRadius: wellSize * 0.60
                        )
                    )
                    .frame(width: wellSize - 1, height: wellSize - 1)
                    .overlay(
                        // Crisp concave inner meniscus border
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.black.opacity(colorScheme == .dark ? 0.34 : 0.20),
                                        Color.white.opacity(colorScheme == .dark ? 0.26 : 0.46),
                                    ],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 0.75
                            )
                    )
                    .shadow(
                        color: pigment.swatchDeep.opacity(colorScheme == .dark ? 0.46 : 0.24),
                        radius: 2.2,
                        y: 1.2
                    )

                // Glossy wet watercolor droplet specular pinpoint (upper-left catchlight)
                Ellipse()
                    .fill(Color.white.opacity(0.82))
                    .frame(width: 6.0, height: 3.4)
                    .rotationEffect(.degrees(-32))
                    .offset(x: -5.8, y: -6.8)
                    .allowsHitTesting(false)

                Circle()
                    .fill(Color.white.opacity(0.55))
                    .frame(width: 2.0, height: 2.0)
                    .offset(x: -1.6, y: -9.0)
                    .allowsHitTesting(false)

                // Crisp concave outer crystal bezel rim OR luminous active selection halo ring
                Circle()
                    .strokeBorder(
                        isSelected
                            ? LinearGradient(
                                colors: [
                                    Color.white.opacity(0.98),
                                    accent.opacity(colorScheme == .dark ? 0.92 : 0.85),
                                    Color.white.opacity(0.92),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            : LinearGradient(
                                colors: colorScheme == .dark
                                    ? [Color.black.opacity(0.42), Color.white.opacity(0.32)]
                                    : [Color.black.opacity(0.14), Color.white.opacity(0.95)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                        lineWidth: isSelected ? 2.1 : 1.0
                    )
                    .frame(width: wellSize + (isSelected ? 5.5 : 3.5), height: wellSize + (isSelected ? 5.5 : 3.5))
            }
            .frame(width: wellSize + 8, height: wellSize + 8)
            .contentShape(Circle())
            .scaleEffect(
                reduceMotion ? 1.0 : (isSelected ? 1.06 : (isHovered ? 1.05 : 1.0))
            )
            .animation(
                reduceMotion ? nil : LiquidGlassMotion.pressSpring,
                value: isSelected
            )
            .animation(
                reduceMotion ? nil : LiquidGlassMotion.pressSpring,
                value: isHovered
            )
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.93))
        .onHover { hovering in
            hoveredPigmentID = hovering ? pigment.id : (hoveredPigmentID == pigment.id ? nil : hoveredPigmentID)
        }
        .help("\(pigment.name) (\(pigment.code)) — \(pigment.traitCaption)")
        .accessibilityLabel(pigment.name)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Compact Active Pigment Caption & `Paleta · P` Pill

    private var paletteCaptionBar: some View {
        let accent = LiquidGlassTokens.accentForeground(for: colorScheme)
        let isOpen = model.isPaletteOpen

        return HStack(spacing: 6.5) {
            // Pure untouched Display P3 active pigment color dot
            Circle()
                .fill(model.activeDisplayRecipeColor)
                .frame(width: 10.5, height: 10.5)
                .overlay(
                    Circle()
                        .strokeBorder(
                            colorScheme == .dark
                                ? Color.white.opacity(0.34)
                                : Color.black.opacity(0.16),
                            lineWidth: 0.75
                        )
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.30 : 0.12),
                    radius: 1.5,
                    y: 0.7
                )

            Text(model.activeRecipeTitle)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                model.togglePalette()
            } label: {
                HStack(spacing: 4) {
                    Text("Paleta")
                        .font(.system(size: 10, weight: isOpen ? .semibold : .medium))
                        .foregroundStyle(isOpen ? accent : .primary)
                    Text("·")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(isOpen ? accent.opacity(0.75) : .secondary)
                    Text("P")
                        .font(.system(size: 9.2, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isOpen ? accent : .secondary)
                }
                .fixedSize()
                .padding(.horizontal, 8.5)
                .padding(.vertical, 3.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(
                            LiquidGlassTokens.innerCardFill(
                                for: colorScheme,
                                isSelected: isOpen,
                                accent: accent,
                                reduceTransparency: reduceTransparency
                            )
                        )
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            LiquidGlassTokens.bezelRim(
                                for: colorScheme,
                                accent: accent,
                                isSelected: isOpen,
                                highContrast: increaseContrast
                            ),
                            lineWidth: isOpen ? 1.0 : 0.75
                        )
                )
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.94))
            .help("Abrir o cerrar la paleta física de porcelana (P)")
        }
        .padding(.horizontal, 2)
    }

    // MARK: - Chromatic Ordering Helpers

    private func orderedForChromaticArc(_ pigments: [PigmentMetadata]) -> [PigmentMetadata] {
        let priorityOrder = Self.chromaticPriorityGroups.flatMap { $0 }
        let rankByID = Dictionary(uniqueKeysWithValues: priorityOrder.enumerated().map { ($1, $0) })
        return pigments.sorted { lhs, rhs in
            let lRank = rankByID[lhs.id] ?? (100 + lhs.id)
            let rRank = rankByID[rhs.id] ?? (100 + rhs.id)
            return lRank < rRank
        }
    }

    private func anchorIndices(forCount count: Int) -> [Int] {
        switch count {
        case ...0: []
        case 1: [2]
        case 2: [1, 4]
        case 3: [1, 3, 5]
        case 4: [0, 2, 4, 6]
        case 5: [0, 1, 3, 4, 6]
        case 6: [0, 1, 2, 3, 4, 6]
        default: [0, 1, 2, 3, 4, 5, 6]
        }
    }
}
