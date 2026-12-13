import AVeryPersonalPainterCore
import AppKit
import SwiftUI

// MARK: - Ergonomic Sculpted Artist Kidney Palette Silhouette

/// Smooth C1-continuous ergonomic painter's kidney palette silhouette with a lush rounded upper lobe,
/// sweeping convex outer arc, gentle inward waist concavity on the lower-left, and softly rounded
/// lower lobe. Implements `InsettableShape` so `.strokeBorder` and `.glassEffect` hug the exact
/// perimeter without distortion.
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

        // P2 -> P3: Lower base curving smoothly up into lower-left lobe (vertical tangent)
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

// MARK: - AQUA • Atelier Crystal-Clear Sculpted Liquid Glass Kidney Palette

/// The single studio palette. Folded, it shows up to 7 pigment wells. Unfolded (`P` or a tap on the centre), the
/// pigments move to `PhysicalPaletteView`, attached to the sidebar, and the kidney keeps the active mixture,
/// the water jar (`W`) and the pin, so no pigment is ever shown twice.
///
/// Crystal-clear transparent sculpted Liquid Glass painter's kidney palette crowning the AQUA • Atelier sidebar:
/// - Native macOS 26 `.glassEffect(.clear, in: ArtistKidneyPaletteShape())` (smoked crystal in Dark Mode)
///   with multi-layered thick refractive outer/inner bevel rims and a curved top-left specular skylight ribbon
/// - Organic, feathered translucent watercolor tendrils & capillary blooms flowing seamlessly inward from
///   each carved concave well into the transparent central mixing terrace (tap center to toggle the `672×672`
///   Porcelain Physical Palette)
/// - Up to 7 deeply carved concave clear-glass watercolor dishes holding wet liquid Display P3 pools
///   (translucent watery outer wash + rich organic scalloped pigment heart + delicate wet glass rim glints)
/// - Calm, uncluttered resting silhouette with a delicate floating glass hover capsule (`• <Active pigment> · Paleta (P)`)
///   appearing strictly on pointer hover over the crystal kidney without shifting layout height
struct AquaKidneyPaletteView: View {
    @Bindable var model: StudioModel
    private let onRight: Bool
    private let paletteNamespace: Namespace.ID?

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var _hoveredPigmentID = SwiftUI.State<Int?>(initialValue: nil)
    private var _isHoveringCenterTerrace = SwiftUI.State<Bool>(initialValue: false)
    private var _isHoveringPlate = SwiftUI.State<Bool>(initialValue: false)
    private var _isHoveringCapsule = SwiftUI.State<Bool>(initialValue: false)
    private var _ripplePigmentColor = SwiftUI.State<Color?>(initialValue: nil)
    private var _ripplePigmentHighlight = SwiftUI.State<Color?>(initialValue: nil)
    private var _rippleOrigin = SwiftUI.State<CGPoint>(initialValue: .zero)
    private var _rippleInwardUnit = SwiftUI.State<CGVector>(initialValue: .zero)
    private var _rippleProgress = SwiftUI.State<CGFloat>(initialValue: 0)
    private var _rippleVisible = SwiftUI.State<Bool>(initialValue: false)
    private var _rippleGeneration = SwiftUI.State<Int>(initialValue: 0)

    private var hoveredPigmentID: Int? {
        get { _hoveredPigmentID.wrappedValue }
        nonmutating set { _hoveredPigmentID.wrappedValue = newValue }
    }

    private var isHoveringCenterTerrace: Bool {
        get { _isHoveringCenterTerrace.wrappedValue }
        nonmutating set { _isHoveringCenterTerrace.wrappedValue = newValue }
    }

    private var isHoveringPlate: Bool {
        get { _isHoveringPlate.wrappedValue }
        nonmutating set { _isHoveringPlate.wrappedValue = newValue }
    }

    private var isHoveringCapsule: Bool {
        get { _isHoveringCapsule.wrappedValue }
        nonmutating set { _isHoveringCapsule.wrappedValue = newValue }
    }

    private var ripplePigmentColor: Color? {
        get { _ripplePigmentColor.wrappedValue }
        nonmutating set { _ripplePigmentColor.wrappedValue = newValue }
    }

    private var ripplePigmentHighlight: Color? {
        get { _ripplePigmentHighlight.wrappedValue }
        nonmutating set { _ripplePigmentHighlight.wrappedValue = newValue }
    }

    private var rippleOrigin: CGPoint {
        get { _rippleOrigin.wrappedValue }
        nonmutating set { _rippleOrigin.wrappedValue = newValue }
    }

    private var rippleInwardUnit: CGVector {
        get { _rippleInwardUnit.wrappedValue }
        nonmutating set { _rippleInwardUnit.wrappedValue = newValue }
    }

    private var rippleProgress: CGFloat {
        get { _rippleProgress.wrappedValue }
        nonmutating set { _rippleProgress.wrappedValue = newValue }
    }

    private var rippleVisible: Bool {
        get { _rippleVisible.wrappedValue }
        nonmutating set { _rippleVisible.wrappedValue = newValue }
    }

    private var rippleGeneration: Int {
        get { _rippleGeneration.wrappedValue }
        nonmutating set { _rippleGeneration.wrappedValue = newValue }
    }

    init(model: StudioModel, onRight: Bool = true, paletteNamespace: Namespace.ID? = nil) {
        self.model = model
        self.onRight = onRight
        self.paletteNamespace = paletteNamespace
    }

    private static let plateWidth: CGFloat = 226
    private static let plateHeight: CGFloat = 238
    private static let wellDiameter: CGFloat = 33.0
    private static let bowlDiameter: CGFloat = 39.5

    /// Graceful outer arc anchors normalized inside `(226 × 238)` with generous thick-glass rim
    /// clearance, clean inter-bowl crystal spacing, and an open clear mixing terrace.
    private static let arcAnchors: [CGPoint] = [
        CGPoint(x: 0.205, y: 0.275),
        CGPoint(x: 0.425, y: 0.155),
        CGPoint(x: 0.665, y: 0.195),
        CGPoint(x: 0.815, y: 0.360),
        CGPoint(x: 0.815, y: 0.560),
        CGPoint(x: 0.705, y: 0.745),
        CGPoint(x: 0.505, y: 0.840),
    ]

    /// Chromatic priority sweep matching the AQUA • Atelier reference arc:
    /// cobalt/sky blue -> ultramarine -> alizarin/rose -> golden yellow -> viridian -> burnt sienna -> violet/slate.
    private static let chromaticPriorityGroups: [[Int]] = [
        [7, 8],
        [0],
        [6, 5],
        [1, 3, 4],
        [9],
        [10, 2],
        [12, 11],
    ]

    /// Deterministic organic wash & spill variations per well so inward watercolor plumes and
    /// capillary puddles look genuinely hand-bled and fluid without flickering across redraws.
    private struct OrganicWashRecipe: Sendable {
        let neckReach: CGFloat
        let neckLateral: CGFloat
        let neckWidth: CGFloat
        let primaryReach: CGFloat
        let primaryLateral: CGFloat
        let primaryTiltDeg: CGFloat
        let primarySize: CGSize
        let tendrilReach: CGFloat
        let tendrilLateral: CGFloat
        let tendrilTiltDeg: CGFloat
        let tendrilSize: CGSize
        let sideReach: CGFloat
        let sideLateral: CGFloat
        let sideSize: CGSize
        let poolPhase: Double
    }

    private static let washRecipes: [OrganicWashRecipe] = [
        OrganicWashRecipe(
            neckReach: 0.27, neckLateral: 2.5, neckWidth: 16,
            primaryReach: 0.42, primaryLateral: 5.0, primaryTiltDeg: 14, primarySize: CGSize(width: 44, height: 29),
            tendrilReach: 0.63, tendrilLateral: -6.0, tendrilTiltDeg: -16, tendrilSize: CGSize(width: 48, height: 24),
            sideReach: 0.32, sideLateral: -9.5, sideSize: CGSize(width: 26, height: 20),
            poolPhase: 0.25
        ),
        OrganicWashRecipe(
            neckReach: 0.26, neckLateral: -2.0, neckWidth: 15,
            primaryReach: 0.40, primaryLateral: -4.0, primaryTiltDeg: -11, primarySize: CGSize(width: 42, height: 27),
            tendrilReach: 0.60, tendrilLateral: 5.5, tendrilTiltDeg: 15, tendrilSize: CGSize(width: 46, height: 23),
            sideReach: 0.30, sideLateral: 8.5, sideSize: CGSize(width: 25, height: 19),
            poolPhase: 1.15
        ),
        OrganicWashRecipe(
            neckReach: 0.28, neckLateral: 3.0, neckWidth: 17,
            primaryReach: 0.44, primaryLateral: 5.5, primaryTiltDeg: 16, primarySize: CGSize(width: 46, height: 30),
            tendrilReach: 0.65, tendrilLateral: -4.5, tendrilTiltDeg: -12, tendrilSize: CGSize(width: 50, height: 25),
            sideReach: 0.31, sideLateral: -8.5, sideSize: CGSize(width: 28, height: 21),
            poolPhase: 2.10
        ),
        OrganicWashRecipe(
            neckReach: 0.26, neckLateral: -2.5, neckWidth: 16,
            primaryReach: 0.41, primaryLateral: -5.0, primaryTiltDeg: -13, primarySize: CGSize(width: 43, height: 28),
            tendrilReach: 0.61, tendrilLateral: 5.0, tendrilTiltDeg: 12, tendrilSize: CGSize(width: 47, height: 23),
            sideReach: 0.29, sideLateral: 9.0, sideSize: CGSize(width: 26, height: 20),
            poolPhase: 3.05
        ),
        OrganicWashRecipe(
            neckReach: 0.28, neckLateral: 2.0, neckWidth: 16,
            primaryReach: 0.43, primaryLateral: 4.5, primaryTiltDeg: 11, primarySize: CGSize(width: 45, height: 29),
            tendrilReach: 0.64, tendrilLateral: -6.5, tendrilTiltDeg: -14, tendrilSize: CGSize(width: 49, height: 24),
            sideReach: 0.30, sideLateral: -9.0, sideSize: CGSize(width: 27, height: 21),
            poolPhase: 4.00
        ),
        OrganicWashRecipe(
            neckReach: 0.25, neckLateral: -2.5, neckWidth: 15,
            primaryReach: 0.39, primaryLateral: -4.5, primaryTiltDeg: -15, primarySize: CGSize(width: 41, height: 26),
            tendrilReach: 0.58, tendrilLateral: 4.5, tendrilTiltDeg: 13, tendrilSize: CGSize(width: 44, height: 22),
            sideReach: 0.28, sideLateral: 8.0, sideSize: CGSize(width: 25, height: 19),
            poolPhase: 4.95
        ),
        OrganicWashRecipe(
            neckReach: 0.26, neckLateral: 2.0, neckWidth: 15,
            primaryReach: 0.40, primaryLateral: 4.0, primaryTiltDeg: 13, primarySize: CGSize(width: 43, height: 27),
            tendrilReach: 0.60, tendrilLateral: -5.0, tendrilTiltDeg: -11, tendrilSize: CGSize(width: 45, height: 23),
            sideReach: 0.29, sideLateral: -8.5, sideSize: CGSize(width: 26, height: 20),
            poolPhase: 5.75
        ),
    ]

    private struct PositionedWell: Identifiable {
        let index: Int
        let pigment: PigmentMetadata
        let center: CGPoint
        let inwardUnit: CGVector

        var id: Int { pigment.id }
    }

    private var increaseContrast: Bool {
        colorSchemeContrast == .increased
    }

    private var isShowingHoverCapsule: Bool {
        isHoveringPlate || isHoveringCapsule
    }

    private var activeDominantSlot: Int? {
        model.activeRecipe.isCleanWater ? nil : model.activeRecipe.dominantSlot
    }

    private var terraceCenter: CGPoint {
        CGPoint(x: Self.plateWidth * 0.475, y: Self.plateHeight * 0.500)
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
        let center = terraceCenter
        return zip(pigments.enumerated(), indices).map { entry, anchorIndex in
            let normalized = Self.arcAnchors[anchorIndex]
            let pt = CGPoint(
                x: normalized.x * Self.plateWidth,
                y: normalized.y * Self.plateHeight
            )
            let dx = center.x - pt.x
            let dy = center.y - pt.y
            let dist = max(hypot(dx, dy), 1)
            return PositionedWell(
                index: entry.offset,
                pigment: entry.element,
                center: pt,
                inwardUnit: CGVector(dx: dx / dist, dy: dy / dist)
            )
        }
    }

    var body: some View {
        kidneyGlassPlate
            .frame(width: Self.plateWidth, height: Self.plateHeight)
            .contentShape(ArtistKidneyPaletteShape())
            .onHover { hovering in
                updateHoverState { isHoveringPlate = hovering }
            }
            .overlay(alignment: .bottom) {
                Group {
                    if !model.isPaletteUnfolded {
                        floatingHoverCapsule
                    } else if let slot = activeDominantSlot {
                        depositCapsule(slot: slot)
                    }
                }
                .offset(y: 11)
                .zIndex(20)
            }
            .overlay(alignment: onRight ? .topTrailing : .topLeading) {
                if model.isPaletteUnfolded {
                    pinButton
                        .padding(.top, 10)
                        .padding(onRight ? .trailing : .leading, 12)
                }
            }
    }

    // MARK: - Crystal-Clear Sculpted Liquid Glass Kidney Plate

    private var kidneyGlassPlate: some View {
        let wells = positionedWells
        let center = terraceCenter

        return ZStack {
            // 1. Crystal-clear transparent Liquid Glass kidney slab (smoked crystal in Dark Mode)
            crystalClearGlassBase

            if !model.isPaletteUnfolded {
                // 2. Organic bleeding translucent watercolor channels, scalloped blooms & tendrils
                //    flowing seamlessly inward from each concave well into the clear center
                watercolorOrganicWashes(wells: wells, terraceCenter: center)
                    .clipShape(ArtistKidneyPaletteShape().inset(by: 5.2))
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // 3. Multi-layered thick refractive crystal outer/inner bevels + curved top-left skylight
            sculptedCrystalBevels
                .allowsHitTesting(false)

            if model.isPaletteUnfolded {
                activeMixtureTerrace
                    .transition(.opacity)
            } else {
                // 4. Interactive central crystal mixing terrace tap area -> unfolds the palette (P)
                centralMixingTerraceButton(at: center)

                // 5. 6–7 deeply carved concave clear-glass dishes holding 100% pure Display P3 wet pools
                //    positioned strictly above glass layers so zero tint or blur alters pigment fidelity
                ForEach(wells) { well in
                    concavePigmentWell(
                        well: well,
                        isSelected: activeDominantSlot == well.pigment.id
                    )
                    .paletteTravel(id: well.pigment.id, in: paletteNamespace)
                    .position(well.center)
                }
            }
        }
        .shadow(
            color: colorScheme == .dark
                ? Color.black.opacity(0.46)
                : LiquidGlassTokens.Ramp.slate240.opacity(0.15),
            radius: colorScheme == .dark ? 14 : 11,
            x: 1.5,
            y: 6.5
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.24 : 0.06),
            radius: 2.8,
            x: 0,
            y: 1.5
        )
    }

    @ViewBuilder
    private var crystalClearGlassBase: some View {
        let shape = ArtistKidneyPaletteShape()
        let dark = colorScheme == .dark

        // Ultra-clear optical base (virtually transparent in Light Mode so frosted sidebar breathes through;
        // translucent smoked obsidian crystal in Dark Mode)
        let crystalGlaze = LinearGradient(
            colors: dark
                ? [
                    LiquidGlassTokens.Ramp.slate240a.opacity(reduceTransparency ? 0.88 : 0.14),
                    LiquidGlassTokens.Ramp.slate110.opacity(reduceTransparency ? 0.92 : 0.10),
                    LiquidGlassTokens.Ramp.slate210.opacity(reduceTransparency ? 0.88 : 0.15),
                ]
                : [
                    Color.white.opacity(reduceTransparency ? 0.88 : 0.05),
                    Color.clear,
                    LiquidGlassTokens.Ramp.slate875.opacity(reduceTransparency ? 0.84 : 0.045),
                ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )

        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            let smokedDarkTint = LiquidGlassTokens.Ramp.slate105.opacity(0.20)
            let resolvedGlass: Glass = dark ? Glass.clear.tint(smokedDarkTint) : .clear

            shape
                .fill(crystalGlaze)
                .glassEffect(resolvedGlass, in: shape)
        } else {
            ZStack {
                if !reduceTransparency {
                    shape.fill(.ultraThinMaterial).opacity(dark ? 0.65 : 0.45)
                }
                shape.fill(crystalGlaze)
            }
        }
        #else
        ZStack {
            if !reduceTransparency {
                shape.fill(.ultraThinMaterial).opacity(dark ? 0.65 : 0.45)
            }
            shape.fill(crystalGlaze)
        }
        #endif
    }

    // MARK: - Organic Bleeding Translucent Watercolor Washes & Capillary Blooms

    private func watercolorOrganicWashes(wells: [PositionedWell], terraceCenter: CGPoint) -> some View {
        let dark = colorScheme == .dark
        let activeColor = model.activeDisplayRecipeColor
        let hasActivePigment = !model.activeRecipe.isCleanWater

        return ZStack {
            // Static Layers A+B rasterized into one Display P3 offscreen Metal surface so SwiftUI
            // does not re-evaluate 14 organic bezier washes + 2 Gaussian blurs on every hover/ripple frame.
            ZStack {
                // Layer A: Soft gossamer outer watercolor clouds overlapping delicately in the clear center
                Canvas { context, size in
                    guard size.width > 1, size.height > 1 else { return }

                    for well in wells {
                        let recipe = Self.washRecipes[well.index % Self.washRecipes.count]
                        let dx = terraceCenter.x - well.center.x
                        let dy = terraceCenter.y - well.center.y
                        let dist = max(hypot(dx, dy), 1)
                        let vx = well.inwardUnit.dx
                        let vy = well.inwardUnit.dy
                        let px = -vy
                        let py = vx
                        let baseAngle = atan2(vy, vx)

                        // Gossamer feathered tendril reaching into the central clear glass
                        let tCenter = CGPoint(
                            x: well.center.x + vx * (dist * recipe.tendrilReach) + px * recipe.tendrilLateral,
                            y: well.center.y + vy * (dist * recipe.tendrilReach) + py * recipe.tendrilLateral
                        )
                        drawFeatheredEllipse(
                            in: context,
                            center: tCenter,
                            width: recipe.tendrilSize.width,
                            height: recipe.tendrilSize.height,
                            angle: baseAngle + recipe.tendrilTiltDeg * .pi / 180.0,
                            stops: [
                                .init(color: well.pigment.swatchColor.opacity(dark ? 0.34 : 0.27), location: 0.0),
                                .init(color: well.pigment.swatchHighlight.opacity(dark ? 0.16 : 0.13), location: 0.54),
                                .init(color: Color.clear, location: 1.0),
                            ]
                        )

                        // Organic satellite capillary wash lobe breaking circular symmetry
                        let sCenter = CGPoint(
                            x: well.center.x + vx * (dist * recipe.sideReach) + px * recipe.sideLateral,
                            y: well.center.y + vy * (dist * recipe.sideReach) + py * recipe.sideLateral
                        )
                        drawFeatheredEllipse(
                            in: context,
                            center: sCenter,
                            width: recipe.sideSize.width,
                            height: recipe.sideSize.height,
                            angle: baseAngle - recipe.primaryTiltDeg * 0.75 * .pi / 180.0,
                            stops: [
                                .init(color: well.pigment.swatchColor.opacity(dark ? 0.32 : 0.26), location: 0.0),
                                .init(color: well.pigment.swatchHighlight.opacity(dark ? 0.13 : 0.10), location: 0.58),
                                .init(color: Color.clear, location: 1.0),
                            ]
                        )
                    }
                }
                .blur(radius: 3.1)

                // Layer B: Crisp-feathered organic wet watercolor puddles & liquid spill channels
                //          flowing directly out of each carved well with delicate capillary water edges
                Canvas { context, size in
                    guard size.width > 1, size.height > 1 else { return }

                    for well in wells {
                        let recipe = Self.washRecipes[well.index % Self.washRecipes.count]
                        let dx = terraceCenter.x - well.center.x
                        let dy = terraceCenter.y - well.center.y
                        let dist = max(hypot(dx, dy), 1)
                        let vx = well.inwardUnit.dx
                        let vy = well.inwardUnit.dy
                        let px = -vy
                        let py = vx
                        let baseAngle = atan2(vy, vx)

                        // 1. Soft organic liquid flare bleeding across the inner concave bowl lip
                        let neckCenter = CGPoint(
                            x: well.center.x + vx * (dist * (recipe.neckReach * 0.88)) + px * recipe.neckLateral,
                            y: well.center.y + vy * (dist * (recipe.neckReach * 0.88)) + py * recipe.neckLateral
                        )
                        drawOrganicWatercolorBlob(
                            in: context,
                            center: neckCenter,
                            radiusX: dist * 0.175,
                            radiusY: recipe.neckWidth * 0.68,
                            angle: baseAngle + recipe.primaryTiltDeg * 0.85 * .pi / 180.0,
                            phase: recipe.poolPhase,
                            fillStops: [
                                .init(color: well.pigment.swatchColor.opacity(dark ? 0.48 : 0.38), location: 0.0),
                                .init(color: well.pigment.swatchHighlight.opacity(dark ? 0.28 : 0.22), location: 0.62),
                                .init(color: well.pigment.swatchHighlight.opacity(0.0), location: 1.0),
                            ],
                            capillaryStrokeColor: well.pigment.swatchDeep.opacity(dark ? 0.14 : 0.10)
                        )

                        // 2. Wider irregular feathered watercolor bloom mingling organically in the clear center
                        let bloomCenter = CGPoint(
                            x: well.center.x + vx * (dist * recipe.primaryReach) + px * (recipe.primaryLateral * 1.25),
                            y: well.center.y + vy * (dist * recipe.primaryReach) + py * (recipe.primaryLateral * 1.25)
                        )
                        drawOrganicWatercolorBlob(
                            in: context,
                            center: bloomCenter,
                            radiusX: recipe.primarySize.width * 0.56,
                            radiusY: recipe.primarySize.height * 0.58,
                            angle: baseAngle + recipe.primaryTiltDeg * 1.35 * .pi / 180.0,
                            phase: recipe.poolPhase + 1.4,
                            fillStops: [
                                .init(color: well.pigment.swatchHighlight.opacity(dark ? 0.32 : 0.26), location: 0.0),
                                .init(color: well.pigment.swatchColor.opacity(dark ? 0.26 : 0.21), location: 0.58),
                                .init(color: well.pigment.swatchColor.opacity(0.0), location: 1.0),
                            ],
                            capillaryStrokeColor: well.pigment.swatchColor.opacity(dark ? 0.15 : 0.11)
                        )
                    }
                }
                .blur(radius: 1.95)
            }
            .drawingGroup(opaque: false, colorMode: .extendedLinear)

            // Layer C: Subtle living active-recipe watercolor shimmer blooming in the transparent center
            if hasActivePigment {
                ZStack {
                    Ellipse()
                        .fill(
                            RadialGradient(
                                colors: [
                                    activeColor.opacity(dark ? 0.22 : 0.16),
                                    activeColor.opacity(dark ? 0.08 : 0.06),
                                    Color.clear,
                                ],
                                center: .center,
                                startRadius: 2,
                                endRadius: 30
                            )
                        )
                        .frame(width: 60, height: 42)
                        .rotationEffect(.degrees(-22))
                        .position(x: terraceCenter.x - 5, y: terraceCenter.y - 3)

                    Ellipse()
                        .fill(
                            RadialGradient(
                                colors: [
                                    activeColor.opacity(dark ? 0.17 : 0.12),
                                    Color.clear,
                                ],
                                center: .center,
                                startRadius: 1,
                                endRadius: 24
                            )
                        )
                        .frame(width: 48, height: 32)
                        .rotationEffect(.degrees(26))
                        .position(x: terraceCenter.x + 6, y: terraceCenter.y + 5)
                }
                .blur(radius: 3.6)
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 0.32),
                    value: model.activeRecipe
                )
            }

            // Layer D: Live wet selection ripple — gentle inward translucent pigment shimmer
            //          flowing from the tapped well into the central watercolor wash
            if rippleVisible, let pulseColor = ripplePigmentColor, let pulseHighlight = ripplePigmentHighlight {
                InwardPigmentShimmerRipple(
                    progress: rippleProgress,
                    origin: rippleOrigin,
                    terraceCenter: terraceCenter,
                    inwardUnit: rippleInwardUnit,
                    pigmentColor: pulseColor,
                    pigmentHighlight: pulseHighlight,
                    isDark: dark,
                    reduceMotion: reduceMotion
                )
                .allowsHitTesting(false)
            }
        }
    }

    private func drawFeatheredEllipse(
        in context: GraphicsContext,
        center: CGPoint,
        width: CGFloat,
        height: CGFloat,
        angle: CGFloat,
        stops: [Gradient.Stop]
    ) {
        var ctx = context
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: Angle(radians: Double(angle)))
        let scaleY = height / max(width, 1)
        ctx.scaleBy(x: 1.0, y: scaleY)
        let r = width * 0.5
        let circleRect = CGRect(x: -r, y: -r, width: width, height: width)
        ctx.fill(
            Path(ellipseIn: circleRect),
            with: .radialGradient(
                Gradient(stops: stops),
                center: .zero,
                startRadius: 0.5,
                endRadius: r
            )
        )
    }

    /// Draws a smooth, organically scalloped liquid watercolor puddle with optional subtle capillary edge.
    private func drawOrganicWatercolorBlob(
        in context: GraphicsContext,
        center: CGPoint,
        radiusX: CGFloat,
        radiusY: CGFloat,
        angle: CGFloat,
        phase: Double,
        fillStops: [Gradient.Stop],
        capillaryStrokeColor: Color?
    ) {
        var ctx = context
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: Angle(radians: Double(angle)))

        let path = organicPuddlePath(radiusX: radiusX, radiusY: radiusY, phase: phase)
        let maxR = max(radiusX, radiusY) * 1.15
        ctx.fill(
            path,
            with: .radialGradient(
                Gradient(stops: fillStops),
                center: CGPoint(x: -radiusX * 0.12, y: -radiusY * 0.08),
                startRadius: 0.5,
                endRadius: maxR
            )
        )

        if let capillaryStrokeColor {
            ctx.stroke(
                path,
                with: .color(capillaryStrokeColor),
                style: StrokeStyle(lineWidth: 0.85, lineJoin: .round)
            )
        }
    }

    /// Generates a closed C1-smooth organic watercolor blob using deterministic low-frequency harmonics
    /// (zero randomness, zero polygon facets).
    private func organicPuddlePath(
        radiusX: CGFloat,
        radiusY: CGFloat,
        phase: Double
    ) -> Path {
        let count = 14
        var pts: [CGPoint] = []
        pts.reserveCapacity(count)

        for i in 0..<count {
            let theta = (Double(i) / Double(count)) * (.pi * 2.0)
            let wobble = 1.0
                + 0.14 * sin(theta * 2.0 + phase)
                + 0.09 * cos(theta * 3.0 - phase * 1.3)
                + 0.05 * sin(theta * 5.0 + phase * 0.7)
            let x = CGFloat(cos(theta) * wobble) * radiusX
            let y = CGFloat(sin(theta) * wobble) * radiusY
            pts.append(CGPoint(x: x, y: y))
        }

        var path = Path()
        guard pts.count >= 3 else { return path }

        let firstMid = CGPoint(
            x: (pts[count - 1].x + pts[0].x) * 0.5,
            y: (pts[count - 1].y + pts[0].y) * 0.5
        )
        path.move(to: firstMid)
        for i in 0..<count {
            let current = pts[i]
            let next = pts[(i + 1) % count]
            let mid = CGPoint(x: (current.x + next.x) * 0.5, y: (current.y + next.y) * 0.5)
            path.addQuadCurve(to: mid, control: current)
        }
        path.closeSubpath()
        return path
    }

    // MARK: - Thick Refractive Crystal Rim Bevels & Skylight Ribbon

    private var sculptedCrystalBevels: some View {
        let shape = ArtistKidneyPaletteShape()
        let midWallShape = ArtistKidneyPaletteShape(insetAmount: 1.9)
        let innerWallShape = ArtistKidneyPaletteShape(insetAmount: 4.9)
        let dark = colorScheme == .dark

        return ZStack {
            // 1. Thick translucent optical glass rim body (Fresnel total internal reflection along curved edges)
            shape
                .inset(by: 0.9)
                .strokeBorder(
                    LinearGradient(
                        colors: dark
                            ? [
                                Color.white.opacity(0.28),
                                LiquidGlassTokens.Ramp.cerulean775b.opacity(0.24),
                                LiquidGlassTokens.Ramp.slate340.opacity(0.18),
                                LiquidGlassTokens.Ramp.cerulean820a.opacity(0.30),
                            ]
                            : [
                                Color.white.opacity(0.72),
                                LiquidGlassTokens.Ramp.slate770.opacity(0.36),
                                LiquidGlassTokens.Ramp.slate510.opacity(0.24),
                                LiquidGlassTokens.Ramp.slate840.opacity(0.50),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 4.8
                )

            // 2. Sculpted inner crystal wall shoulder defining thick hand-blown slab depth
            innerWallShape
                .strokeBorder(
                    LinearGradient(
                        colors: dark
                            ? [
                                Color.white.opacity(0.38),
                                Color.white.opacity(0.09),
                                Color.black.opacity(0.30),
                                LiquidGlassTokens.Ramp.cerulean840.opacity(0.42),
                            ]
                            : [
                                LiquidGlassTokens.Ramp.slate450.opacity(0.32),
                                Color.white.opacity(0.56),
                                LiquidGlassTokens.Ramp.slate430.opacity(0.22),
                                Color.white.opacity(0.92),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.05
                )

            // 3. Gleaming pure-white & cool sky-silver internal refraction rim
            midWallShape
                .strokeBorder(
                    LinearGradient(
                        colors: dark
                            ? [
                                Color.white.opacity(0.62),
                                LiquidGlassTokens.Ramp.cerulean770a.opacity(0.42),
                                Color.white.opacity(0.12),
                                LiquidGlassTokens.Ramp.cerulean830.opacity(0.48),
                            ]
                            : [
                                Color.white.opacity(0.98),
                                LiquidGlassTokens.Ramp.cerulean790a.opacity(0.52),
                                LiquidGlassTokens.Ramp.slate480.opacity(0.28),
                                Color.white.opacity(0.95),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.25
                )

            // 4. Razor-sharp outer glass-refraction contour defining clear crystal cleanly against light & dark studio
            shape
                .strokeBorder(
                    LinearGradient(
                        colors: dark
                            ? [
                                Color.white.opacity(increaseContrast ? 0.82 : 0.66),
                                LiquidGlassTokens.Ramp.cerulean830a.opacity(0.42),
                                Color.white.opacity(0.22),
                                LiquidGlassTokens.Ramp.slate860b.opacity(0.52),
                            ]
                            : [
                                LiquidGlassTokens.Ramp.slate580.opacity(increaseContrast ? 0.64 : 0.42),
                                LiquidGlassTokens.Ramp.slate400.opacity(increaseContrast ? 0.68 : 0.46),
                                LiquidGlassTokens.Ramp.slate430.opacity(increaseContrast ? 0.62 : 0.42),
                                LiquidGlassTokens.Ramp.slate650.opacity(increaseContrast ? 0.64 : 0.44),
                            ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: increaseContrast ? 2.0 : 1.5
                )

            // 5. Delicate curved top-left specular skylight ribbon, waist glint & lower crystal bounce
            Canvas { context, size in
                let w = size.width
                let h = size.height
                guard w > 1, h > 1 else { return }

                // Upper-left sweeping glass skylight ribbon
                var upperRibbon = Path()
                upperRibbon.move(to: CGPoint(x: w * 0.080, y: h * 0.335))
                upperRibbon.addCurve(
                    to: CGPoint(x: w * 0.455, y: h * 0.048),
                    control1: CGPoint(x: w * 0.068, y: h * 0.145),
                    control2: CGPoint(x: w * 0.225, y: h * 0.050)
                )

                context.stroke(
                    upperRibbon,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color.white.opacity(0.0),
                            Color.white.opacity(dark ? 0.26 : 0.58),
                            Color.white.opacity(dark ? 0.18 : 0.42),
                            Color.white.opacity(0.0),
                        ]),
                        startPoint: CGPoint(x: w * 0.08, y: h * 0.34),
                        endPoint: CGPoint(x: w * 0.46, y: h * 0.05)
                    ),
                    style: StrokeStyle(lineWidth: 4.4, lineCap: .round)
                )

                context.stroke(
                    upperRibbon,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color.white.opacity(0.0),
                            Color.white.opacity(dark ? 0.72 : 0.98),
                            Color.white.opacity(dark ? 0.48 : 0.84),
                            Color.white.opacity(0.0),
                        ]),
                        startPoint: CGPoint(x: w * 0.08, y: h * 0.34),
                        endPoint: CGPoint(x: w * 0.46, y: h * 0.05)
                    ),
                    style: StrokeStyle(lineWidth: 1.45, lineCap: .round)
                )

                // Graceful lower-left concave waist crystal catchlight
                var waistGlint = Path()
                waistGlint.move(to: CGPoint(x: w * 0.190, y: h * 0.785))
                waistGlint.addCurve(
                    to: CGPoint(x: w * 0.242, y: h * 0.545),
                    control1: CGPoint(x: w * 0.172, y: h * 0.695),
                    control2: CGPoint(x: w * 0.240, y: h * 0.630)
                )
                context.stroke(
                    waistGlint,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color.white.opacity(0.0),
                            Color.white.opacity(dark ? 0.60 : 0.90),
                            Color.white.opacity(0.0),
                        ]),
                        startPoint: CGPoint(x: w * 0.19, y: h * 0.79),
                        endPoint: CGPoint(x: w * 0.24, y: h * 0.54)
                    ),
                    style: StrokeStyle(lineWidth: 1.55, lineCap: .round)
                )

                // Lower-right crystal rim caustic highlight
                var lowerArc = Path()
                lowerArc.move(to: CGPoint(x: w * 0.64, y: h * 0.922))
                lowerArc.addQuadCurve(
                    to: CGPoint(x: w * 0.922, y: h * 0.63),
                    control: CGPoint(x: w * 0.855, y: h * 0.862)
                )
                context.stroke(
                    lowerArc,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color.white.opacity(0.0),
                            (dark ? LiquidGlassTokens.aquaCeruleanLight : Color.white).opacity(dark ? 0.42 : 0.86),
                            Color.white.opacity(0.0),
                        ]),
                        startPoint: CGPoint(x: w * 0.64, y: h * 0.92),
                        endPoint: CGPoint(x: w * 0.92, y: h * 0.63)
                    ),
                    style: StrokeStyle(lineWidth: 1.45, lineCap: .round)
                )
            }
            .clipShape(shape.inset(by: 1.6))
        }
    }

    // MARK: - Interactive Central Crystal Mixing Terrace

    private func centralMixingTerraceButton(at center: CGPoint) -> some View {
        Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            model.togglePalette()
        } label: {
            Circle()
                .fill(
                    Color.white.opacity(
                        isHoveringCenterTerrace
                            ? (colorScheme == .dark ? 0.08 : 0.14)
                            : 0.001
                    )
                )
                .overlay(
                    Circle()
                        .strokeBorder(
                            colorScheme == .dark
                                ? Color.white.opacity(isHoveringCenterTerrace ? 0.28 : 0.0)
                                : Color.white.opacity(isHoveringCenterTerrace ? 0.76 : 0.0),
                            lineWidth: 0.85
                        )
                )
                .frame(width: 78, height: 78)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            updateHoverState { isHoveringCenterTerrace = hovering }
        }
        .position(center)
        .help(StudioL10n.string("Desplegar paleta (P)"))
        .accessibilityLabel(StudioL10n.string("Desplegar paleta (P)"))
    }

    // MARK: - Concave Carved Clear-Glass Dish with Wet Display P3 Watercolor Pool

    /// Deeply carved concave clear-glass cavity filled with wet liquid Display P3 watercolor:
    /// translucent watery outer wash showing carved glass rim depth, rich organic scalloped inner
    /// pigment heart flowing inward toward the center, crisp sculpted glass bowl bevel, and
    /// delicate curved wet meniscus specular reflections (ZERO opaque candy-marble look, ZERO glass tint over pigment).
    private func concavePigmentWell(well: PositionedWell, isSelected: Bool) -> some View {
        let pigment = well.pigment
        let recipe = Self.washRecipes[well.index % Self.washRecipes.count]
        let isHovered = hoveredPigmentID == pigment.id
        let wellSize = Self.wellDiameter
        let bowlSize = Self.bowlDiameter
        let dark = colorScheme == .dark
        let inwardAngle = atan2(well.inwardUnit.dy, well.inwardUnit.dx)

        return Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            model.selectPigmentWell(slot: pigment.id)
            triggerSelectionRipple(for: well)
        } label: {
            ZStack {
                // 1. Refined glowing crystal-refraction halo behind the active carved dish
                if isSelected {
                    Circle()
                        .fill(pigment.swatchColor.opacity(dark ? 0.44 : 0.24))
                        .frame(width: bowlSize + 10, height: bowlSize + 10)
                        .blur(radius: 4.8)

                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(dark ? 0.88 : 0.98),
                                    pigment.swatchHighlight.opacity(dark ? 0.74 : 0.58),
                                    Color.white.opacity(dark ? 0.66 : 0.92),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.3
                        )
                        .frame(width: bowlSize + 3.5, height: bowlSize + 3.5)
                        .shadow(
                            color: pigment.swatchHighlight.opacity(dark ? 0.40 : 0.24),
                            radius: 3.2,
                            y: 0.4
                        )
                }

                // 2. Deeply carved concave clear-glass cavity recess (transparent glass, zero gray sticker)
                Circle()
                    .fill(
                        LinearGradient(
                            colors: dark
                                ? [
                                    Color.black.opacity(0.38),
                                    LiquidGlassTokens.Ramp.slate860c.opacity(0.08),
                                    Color.white.opacity(0.28),
                                ]
                                : [
                                    LiquidGlassTokens.Ramp.slate400.opacity(0.16),
                                    Color.clear,
                                    Color.white.opacity(0.68),
                                ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: bowlSize, height: bowlSize)

                // 3. 100% PURE Display P3 wet liquid watercolor inside the concave glass dish
                //    (translucent diluted outer water wash + rich organic scalloped inner pigment puddle)
                Canvas { context, size in
                    let rect = CGRect(origin: .zero, size: size)
                    let center = CGPoint(x: rect.midX, y: rect.midY)
                    let r = min(size.width, size.height) * 0.5
                    let dishPath = Path(ellipseIn: rect)

                    var clipped = context
                    clipped.clip(to: dishPath)

                    // A. Translucent luminous diluted watercolor wash filling the concave glass bowl
                    //    (keeps the glass dish visibly wet & watery all the way to the carved rim)
                    clipped.fill(
                        dishPath,
                        with: .radialGradient(
                            Gradient(stops: [
                                .init(color: pigment.swatchColor.opacity(dark ? 0.56 : 0.42), location: 0.0),
                                .init(color: pigment.swatchHighlight.opacity(dark ? 0.44 : 0.34), location: 0.62),
                                .init(color: pigment.swatchColor.opacity(dark ? 0.62 : 0.48), location: 0.90),
                                .init(color: pigment.swatchDeep.opacity(dark ? 0.48 : 0.36), location: 1.0),
                            ]),
                            center: CGPoint(
                                x: center.x + well.inwardUnit.dx * (r * 0.10),
                                y: center.y + well.inwardUnit.dy * (r * 0.10)
                            ),
                            startRadius: 0.5,
                            endRadius: r * 1.02
                        )
                    )

                    // B. Rich organic scalloped wet pigment pool settling deeply inside the dish
                    //    and pulling organically toward the inward mixing neck
                    let poolCenter = CGPoint(
                        x: center.x + well.inwardUnit.dx * (r * 0.14),
                        y: center.y + well.inwardUnit.dy * (r * 0.14)
                    )
                    drawOrganicWatercolorBlob(
                        in: clipped,
                        center: poolCenter,
                        radiusX: r * 0.72,
                        radiusY: r * 0.62,
                        angle: inwardAngle,
                        phase: recipe.poolPhase,
                        fillStops: [
                            .init(color: pigment.swatchColor.opacity(0.90), location: 0.0),
                            .init(color: pigment.swatchDeep.opacity(0.95), location: 0.68),
                            .init(color: pigment.swatchDeep.opacity(0.84), location: 0.92),
                            .init(color: pigment.swatchColor.opacity(0.35), location: 1.0),
                        ],
                        capillaryStrokeColor: pigment.swatchDeep.opacity(0.55)
                    )

                    // C. Concentrated deeper pigment heart inside the organic pool
                    let heartCenter = CGPoint(
                        x: center.x + well.inwardUnit.dx * (r * 0.06) - well.inwardUnit.dy * (r * 0.06),
                        y: center.y + well.inwardUnit.dy * (r * 0.06) + well.inwardUnit.dx * (r * 0.06)
                    )
                    drawOrganicWatercolorBlob(
                        in: clipped,
                        center: heartCenter,
                        radiusX: r * 0.46,
                        radiusY: r * 0.38,
                        angle: inwardAngle + 0.55,
                        phase: recipe.poolPhase + 2.1,
                        fillStops: [
                            .init(color: pigment.swatchDeep.opacity(0.94), location: 0.0),
                            .init(color: pigment.swatchColor.opacity(0.72), location: 0.72),
                            .init(color: Color.clear, location: 1.0),
                        ],
                        capillaryStrokeColor: nil
                    )

                    // D. Translucent internal light-through-watercolor glow (off lower-right concave glass floor)
                    clipped.fill(
                        dishPath,
                        with: .radialGradient(
                            Gradient(stops: [
                                .init(color: pigment.swatchHighlight.opacity(dark ? 0.68 : 0.74), location: 0.0),
                                .init(color: pigment.swatchHighlight.opacity(0.18), location: 0.52),
                                .init(color: Color.clear, location: 1.0),
                            ]),
                            center: CGPoint(x: size.width * 0.66, y: size.height * 0.67),
                            startRadius: 0.4,
                            endRadius: r * 0.50
                        )
                    )
                }
                .frame(width: wellSize, height: wellSize)
                .blur(radius: 0.45)

                // 4. Sculpted concave clear-glass dish bevel rim & delicate wet liquid surface glints
                Canvas { context, size in
                    let rect = CGRect(origin: .zero, size: size)
                    let outerInset = rect.insetBy(dx: 0.75, dy: 0.75)

                    // Deeply carved concave glass bowl perimeter: shadowed upper-left recess -> gleaming white bottom-right lip
                    context.stroke(
                        Path(ellipseIn: outerInset),
                        with: .linearGradient(
                            Gradient(colors: dark
                                ? [
                                    Color.black.opacity(0.54),
                                    LiquidGlassTokens.Ramp.cerulean840a.opacity(0.46),
                                    Color.white.opacity(0.82),
                                ]
                                : [
                                    LiquidGlassTokens.Ramp.slate355.opacity(0.44),
                                    LiquidGlassTokens.Ramp.slate680.opacity(0.28),
                                    Color.white.opacity(0.98),
                                ]
                            ),
                            startPoint: .zero,
                            endPoint: CGPoint(x: size.width, y: size.height)
                        ),
                        style: StrokeStyle(lineWidth: 1.45)
                    )

                    // Inner concave glass bowl specular catchlight rim (Murano smoked-crystal gleam in Dark Mode)
                    context.stroke(
                        Path(ellipseIn: rect.insetBy(dx: 2.3, dy: 2.3)),
                        with: .linearGradient(
                            Gradient(colors: dark
                                ? [
                                    Color.white.opacity(0.52),
                                    Color.white.opacity(0.10),
                                    LiquidGlassTokens.Ramp.slate890.opacity(0.58),
                                ]
                                : [
                                    Color.white.opacity(0.76),
                                    Color.clear,
                                    Color.white.opacity(0.84),
                                ]
                            ),
                            startPoint: CGPoint(x: size.width * 0.15, y: size.height * 0.15),
                            endPoint: CGPoint(x: size.width * 0.85, y: size.height * 0.85)
                        ),
                        style: StrokeStyle(lineWidth: dark ? 1.05 : 0.85)
                    )

                    // Delicate curved wet liquid meniscus specular reflection on upper-left surface
                    var meniscusArc = Path()
                    meniscusArc.move(to: CGPoint(x: size.width * 0.22, y: size.height * 0.48))
                    meniscusArc.addQuadCurve(
                        to: CGPoint(x: size.width * 0.50, y: size.height * 0.21),
                        control: CGPoint(x: size.width * 0.24, y: size.height * 0.24)
                    )
                    context.stroke(
                        meniscusArc,
                        with: .color(Color.white.opacity(dark ? 0.92 : 0.84)),
                        style: StrokeStyle(lineWidth: dark ? 1.38 : 1.25, lineCap: .round)
                    )

                    // Delicate lower-right wet concave glass rim bounce in Dark Mode Murano crystal
                    if dark {
                        var lowerBowlGlint = Path()
                        lowerBowlGlint.move(to: CGPoint(x: size.width * 0.56, y: size.height * 0.85))
                        lowerBowlGlint.addQuadCurve(
                            to: CGPoint(x: size.width * 0.85, y: size.height * 0.56),
                            control: CGPoint(x: size.width * 0.80, y: size.height * 0.80)
                        )
                        context.stroke(
                            lowerBowlGlint,
                            with: .linearGradient(
                                Gradient(colors: [
                                    Color.white.opacity(0.0),
                                    Color.white.opacity(0.48),
                                    Color.white.opacity(0.0),
                                ]),
                                startPoint: CGPoint(x: size.width * 0.56, y: size.height * 0.85),
                                endPoint: CGPoint(x: size.width * 0.85, y: size.height * 0.56)
                            ),
                            style: StrokeStyle(lineWidth: 1.05, lineCap: .round)
                        )
                    }

                    // Micro wet crystal sparkle beside the meniscus
                    let sparkR: CGFloat = dark ? 1.05 : 0.9
                    let sparkRect = CGRect(
                        x: size.width * 0.59 - sparkR,
                        y: size.height * 0.22 - sparkR,
                        width: sparkR * 2,
                        height: sparkR * 2
                    )
                    context.fill(Path(ellipseIn: sparkRect), with: .color(Color.white.opacity(dark ? 0.94 : 0.90)))
                }
                .frame(width: bowlSize, height: bowlSize)
                .allowsHitTesting(false)

                // 5. Subtle outer raised crystal shoulder highlight on pointer hover
                if isHovered && !isSelected {
                    Circle()
                        .strokeBorder(
                            Color.white.opacity(dark ? 0.38 : 0.86),
                            lineWidth: 0.9
                        )
                        .frame(width: bowlSize + 2.2, height: bowlSize + 2.2)
                        .allowsHitTesting(false)
                }

                // 6. Colorblind-friendly CI pigment code micro-tag anchored cleanly on the lower rim
                Text(pigment.code)
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .padding(.horizontal, 3.5)
                    .padding(.vertical, 0.8)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.black.opacity(dark ? 0.72 : 0.62))
                    )
                    .offset(y: bowlSize * 0.44)
                    .allowsHitTesting(false)
            }
            .frame(width: bowlSize + 6, height: bowlSize + 6)
            .contentShape(Circle())
            .scaleEffect(
                reduceMotion ? 1.0 : (isSelected ? 1.06 : (isHovered ? 1.045 : 1.0))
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
        .accessibilityLabel(StudioL10n.string("\(pigment.name), código \(pigment.code)"))
        .accessibilityValue(pigment.traitCaption)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    // MARK: - Delicate Floating Hover Capsule (`• <Active pigment> · Paleta (P)`)

    private var floatingHoverCapsule: some View {
        let visible = isShowingHoverCapsule
        let accent = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
        let isOpen = model.isPaletteOpen
        let dark = colorScheme == .dark

        return Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            model.togglePalette()
        } label: {
            HStack(spacing: 5.5) {
                // Pure untouched Display P3 active pigment dot
                Circle()
                    .fill(model.activeDisplayRecipeColor)
                    .frame(width: 8.5, height: 8.5)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                dark ? Color.white.opacity(0.36) : Color.black.opacity(0.16),
                                lineWidth: 0.7
                            )
                    )

                Text(model.activeRecipeTitle)
                    .font(LiquidGlassTokens.Typography.captionSemibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Text("·")
                    .font(LiquidGlassTokens.Typography.captionSemibold)
                    .foregroundStyle(isOpen ? accent.opacity(0.75) : .secondary)

                Text(StudioL10n.string("Paleta (P)"))
                    .font(isOpen ? LiquidGlassTokens.Typography.microSemibold : LiquidGlassTokens.Typography.microMedium)
                    .foregroundStyle(isOpen ? accent : .secondary)
                    .fixedSize()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        dark
                            ? LiquidGlassTokens.Ramp.slate155.opacity(reduceTransparency ? 0.94 : 0.78)
                            : Color.white.opacity(reduceTransparency ? 0.94 : 0.80)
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
                        lineWidth: isOpen ? 1.05 : 0.85
                    )
            )
            .shadow(
                color: Color.black.opacity(dark ? 0.36 : 0.12),
                radius: 7,
                y: 2.5
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.95))
        .onHover { hovering in
            updateHoverState { isHoveringCapsule = hovering }
        }
        .opacity(visible ? 1.0 : 0.0)
        .scaleEffect(visible || reduceMotion ? 1.0 : 0.94)
        .allowsHitTesting(visible)
        .animation(reduceMotion ? .none : .easeOut(duration: 0.16), value: visible)
        .help(StudioL10n.string("Desplegar paleta (P)"))
        .accessibilityLabel(StudioL10n.string("Desplegar paleta — \(model.activeRecipeTitle)"))
    }

    // MARK: - Unfolded State: Active Mixture, Water Jar & Pin

    private var accentForeground: Color {
        LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
    }

    private var activeMixtureComponents: String {
        model.activeRecipe.topComponents.prefix(3).compactMap { component in
            model.pigmentMetadata(forSlot: component.slot).map {
                "\($0.code) \(Int((component.fraction * 100).rounded()))%"
            }
        }
        .joined(separator: " · ")
    }

    private var activeMixtureHelp: String {
        let load = StudioL10n.string(
            "Agua \(Int((model.brushWater * 100).rounded()))% · Carga \(Int((model.brushLoad * 100).rounded()))%"
        )
        let components = model.activeRecipe.topComponents
        var lines = [model.activeRecipeTitle]
        if components.count == 1, !model.activeRecipe.isCleanWater,
           let pigment = model.pigmentMetadata(forSlot: components[0].slot) {
            lines.append(pigment.traitCaption)
        }
        lines.append(load)
        lines.append(StudioL10n.string("Plegar paleta (P)"))
        return lines.joined(separator: "\n")
    }

    /// The kidney's own wet pool: active mixture colour, its recipe and the water jar.
    private var activeMixtureTerrace: some View {
        let isWater = model.activeRecipe.isCleanWater

        return VStack(spacing: 7) {
            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                model.togglePalette()
            } label: {
                VStack(spacing: 6) {
                    // Pure Display P3 active recipe colour, never tinted by the glass
                    Circle()
                        .fill(model.activeDisplayRecipeColor)
                        .frame(width: 66, height: 66)
                        .overlay(
                            Circle().fill(
                                RadialGradient(
                                    colors: [Color.white.opacity(0.32), Color.clear],
                                    center: UnitPoint(x: 0.30, y: 0.25),
                                    startRadius: 1,
                                    endRadius: 30
                                )
                            )
                        )
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.45), lineWidth: 1))
                        .shadow(color: model.activeDisplayRecipeColor.opacity(0.35), radius: 9, y: 2)

                    Text(model.activeRecipeTitle)
                        .font(LiquidGlassTokens.Typography.bodySemibold)
                        .foregroundStyle(.primary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                        .minimumScaleFactor(0.85)

                    if !isWater && !activeMixtureComponents.isEmpty {
                        Text(activeMixtureComponents)
                            .font(LiquidGlassTokens.Typography.monoMicro)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .minimumScaleFactor(0.85)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.97))
            .help(activeMixtureHelp)
            .accessibilityLabel(StudioL10n.string("Plegar paleta — \(model.activeRecipeTitle)"))
            .accessibilityValue(activeMixtureComponents)
            .accessibilityAction(named: Text(StudioL10n.string("Depositar en pocillo"))) {
                depositActiveMixture()
            }
            .accessibilityAction(
                named: Text(
                    model.isPalettePinned
                        ? StudioL10n.string("Desfijar paleta")
                        : StudioL10n.string("Fijar paleta")
                )
            ) {
                model.isPalettePinned.toggle()
            }

            rinseButton
        }
        .frame(width: 140)
        .position(x: Self.plateWidth * 0.575, y: Self.plateHeight * 0.50)
    }

    private var rinseButton: some View {
        let water = LiquidGlassTokens.color(.wet, for: colorScheme, contrast: colorSchemeContrast)

        return Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            model.rinseBrush()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "drop.fill")
                    .font(LiquidGlassTokens.Typography.tinySemibold)
                Text(StudioL10n.string("Enjuagar"))
                    .font(LiquidGlassTokens.Typography.captionSemibold)
                    .fixedSize()
                LiquidGlassKeycap(text: "W", isActive: false, accent: water)
            }
            .foregroundStyle(water)
            .padding(.leading, 10)
            .padding(.trailing, 6)
            .padding(.vertical, 4)
            .background(Capsule().fill(water.opacity(colorScheme == .dark ? 0.20 : 0.10)))
            .overlay(Capsule().strokeBorder(water.opacity(0.45), lineWidth: 0.8))
            .contentShape(Capsule())
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.95))
        .help(StudioL10n.string("Enjuaga el útil con agua limpia (carga 0%)"))
        .accessibilityLabel(StudioL10n.string("Enjuagar"))
    }

    private func depositActiveMixture() {
        guard let slot = activeDominantSlot else { return }
        model.depositPigmentOnTray(slot: slot)
    }

    /// Hover action replacing the folded capsule: drops the dominant pigment onto the mixing table.
    private func depositCapsule(slot: Int) -> some View {
        let visible = isShowingHoverCapsule

        return Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            model.depositPigmentOnTray(slot: slot)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(accentForeground)
                Text(StudioL10n.string("Depositar en pocillo"))
                    .foregroundStyle(.primary)
                    .fixedSize()
            }
            .font(LiquidGlassTokens.Typography.captionSemibold)
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(hoverControlFill, in: Capsule())
            .overlay(Capsule().strokeBorder(LiquidGlassTokens.bezelRim(for: colorScheme), lineWidth: 0.85))
            .shadow(color: Color.black.opacity(colorScheme == .dark ? 0.36 : 0.12), radius: 7, y: 2.5)
            .contentShape(Capsule())
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.95))
        .onHover { hovering in
            updateHoverState { isHoveringCapsule = hovering }
        }
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .help(StudioL10n.string("Deposita una gota fresca de este pigmento directamente en la mesa de mezcla"))
    }

    private var hoverControlFill: Color {
        colorScheme == .dark
            ? LiquidGlassTokens.Ramp.slate155.opacity(reduceTransparency ? 0.96 : 0.88)
            : Color.white.opacity(reduceTransparency ? 0.96 : 0.88)
    }

    /// Stays visible while pinned; otherwise it appears with the pointer over the kidney.
    private var pinButton: some View {
        let pinned = model.isPalettePinned
        let visible = pinned || isShowingHoverCapsule

        return Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            model.isPalettePinned.toggle()
        } label: {
            Image(systemName: pinned ? "pin.fill" : "pin")
                .font(LiquidGlassTokens.Typography.captionSemibold)
                .foregroundStyle(pinned ? accentForeground : .secondary)
                .frame(width: 28, height: 28)
                .background(hoverControlFill, in: Circle())
                .overlay(
                    Circle().strokeBorder(
                        LiquidGlassTokens.bezelRim(for: colorScheme, accent: accentForeground, isSelected: pinned),
                        lineWidth: pinned ? 1.05 : 0.8
                    )
                )
                .contentShape(Circle())
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.92))
        .onHover { hovering in
            updateHoverState { isHoveringCapsule = hovering }
        }
        .opacity(visible ? 1 : 0)
        .allowsHitTesting(visible)
        .help(StudioL10n.string("Mantener la paleta abierta al tocar el soporte"))
        .accessibilityLabel(pinned ? StudioL10n.string("Desfijar paleta") : StudioL10n.string("Fijar paleta"))
        .accessibilityAddTraits(pinned ? .isSelected : [])
    }

    // MARK: - Helpers

    /// Fires a subtle inward translucent pigment shimmer flowing from the tapped concave dish
    /// into the central watercolor mixing terrace (`reduceMotion`-safe).
    private func triggerSelectionRipple(for well: PositionedWell) {
        guard !reduceMotion else {
            rippleVisible = false
            rippleProgress = 0
            return
        }
        let generation = rippleGeneration &+ 1
        rippleGeneration = generation

        ripplePigmentColor = well.pigment.swatchColor
        ripplePigmentHighlight = well.pigment.swatchHighlight
        rippleOrigin = well.center
        rippleInwardUnit = well.inwardUnit
        rippleProgress = 0
        rippleVisible = true

        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, rippleGeneration == generation else { return }

            withAnimation(.timingCurve(0.22, 0.86, 0.36, 1.0, duration: 0.56)) {
                rippleProgress = 1.0
            }
            try? await Task.sleep(for: .milliseconds(580))

            guard !Task.isCancelled, rippleGeneration == generation else { return }
            rippleVisible = false
            rippleProgress = 0
        }
    }

    private func updateHoverState(_ update: () -> Void) {
        if reduceMotion {
            update()
        } else {
            withAnimation(LiquidGlassMotion.hoverEase) {
                update()
            }
        }
    }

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

// MARK: - Live Inward Translucent Watercolor Selection Shimmer Ripple

/// Smooth GPU-interpolated translucent watercolor pulse flowing inward from a tapped pigment well
/// into the central mixing terrace, dissolving gently without obscuring Display P3 pigment accuracy.
private struct InwardPigmentShimmerRipple: View, Animatable {
    var progress: CGFloat
    let origin: CGPoint
    let terraceCenter: CGPoint
    let inwardUnit: CGVector
    let pigmentColor: Color
    let pigmentHighlight: Color
    let isDark: Bool
    let reduceMotion: Bool

    nonisolated var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let t = min(max(progress, 0.0), 1.0)
        // Smooth bell envelope: 0 -> peak (~0.42) -> 0 with zero hard edge snap
        let envelope = sin(Double(t) * .pi)

        if reduceMotion {
            Ellipse()
                .fill(
                    RadialGradient(
                        colors: [
                            pigmentHighlight.opacity((isDark ? 0.30 : 0.22) * envelope),
                            pigmentColor.opacity((isDark ? 0.16 : 0.12) * envelope),
                            Color.clear,
                        ],
                        center: .center,
                        startRadius: 2,
                        endRadius: 34
                    )
                )
                .frame(width: 68, height: 50)
                .position(terraceCenter)
                .blur(radius: 4.0)
        } else {
            let startX = origin.x + inwardUnit.dx * 13
            let startY = origin.y + inwardUnit.dy * 13
            let posX = startX + (terraceCenter.x - startX) * t
            let posY = startY + (terraceCenter.y - startY) * t
            let angle = Angle(radians: Double(atan2(inwardUnit.dy, inwardUnit.dx)))

            let plumeWidth: CGFloat = 34 + 34 * t
            let plumeHeight: CGFloat = 22 + 24 * t

            ZStack {
                Ellipse()
                    .fill(
                        RadialGradient(
                            colors: [
                                pigmentHighlight.opacity((isDark ? 0.42 : 0.32) * envelope),
                                pigmentColor.opacity((isDark ? 0.28 : 0.20) * envelope),
                                Color.clear,
                            ],
                            center: .center,
                            startRadius: 1,
                            endRadius: plumeWidth * 0.55
                        )
                    )
                    .frame(width: plumeWidth, height: plumeHeight)
                    .rotationEffect(angle)
                    .position(x: posX, y: posY)
                    .blur(radius: 3.8)

                Ellipse()
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                Color.white.opacity((isDark ? 0.34 : 0.42) * envelope),
                                pigmentHighlight.opacity((isDark ? 0.38 : 0.28) * envelope),
                                Color.clear,
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        ),
                        lineWidth: 1.15
                    )
                    .frame(width: plumeWidth * 0.84, height: plumeHeight * 0.84)
                    .rotationEffect(angle)
                    .position(x: posX, y: posY)
                    .blur(radius: 1.3)
            }
        }
    }
}
