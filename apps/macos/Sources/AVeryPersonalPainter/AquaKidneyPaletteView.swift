import AVeryPersonalPainterCore
import AppKit
import CoreGraphics
import SwiftUI

// MARK: - Shared Breakout Kidney Layout Metrics

/// Single source of truth coordinating the cantilevered crystal kidney palette overlay in `StudioView`
/// with the vertical top reservation inside `AquaRightSidebarView`.
enum AquaKidneyPaletteLayout {
    static let sidebarWidth: CGFloat = 274

    struct Metrics: Equatable {
        let plateWidth: CGFloat
        let plateHeight: CGFloat
        let wellDiameter: CGFloat
        let bowlDiameter: CGFloat
        let outerEdgeMargin: CGFloat
        let topPadding: CGFloat
        let showBankBar: Bool
        let bankBarHeight: CGFloat
        let bankBarGap: CGFloat
        let isBreakout: Bool

        /// Distance in points the crystal kidney protrudes past the 274 pt sidebar's inner glass seam.
        var overhangPastSidebar: CGFloat {
            max(plateWidth + outerEdgeMargin - AquaKidneyPaletteLayout.sidebarWidth, 0)
        }

        /// Total horizontal frame allocated in the unclipped overlay for the kidney + outer edge margin.
        var totalOverlayWidth: CGFloat {
            max(AquaKidneyPaletteLayout.sidebarWidth, plateWidth + outerEdgeMargin)
        }

        /// Exact vertical height reserved at the top of `AquaRightSidebarView` below `topPadding`.
        var reservedContentHeight: CGFloat {
            plateHeight + (showBankBar ? (bankBarGap + bankBarHeight) : 0)
        }
    }

    static func metrics(
        onRight: Bool,
        maxAvailableHeight: CGFloat,
        isPaletteUnfolded: Bool,
        isBrushGalleryOpen: Bool
    ) -> Metrics {
        let isCompactWindow = maxAvailableHeight < 780
        let topPadding: CGFloat = if !onRight {
            36
        } else {
            isCompactWindow ? 12 : 16
        }

        if isPaletteUnfolded || isBrushGalleryOpen {
            let showBank = !isPaletteUnfolded
            return Metrics(
                plateWidth: 226,
                plateHeight: 238,
                wellDiameter: 26.0,
                bowlDiameter: 31.5,
                outerEdgeMargin: 24,
                topPadding: topPadding,
                showBankBar: showBank,
                bankBarHeight: 25,
                bankBarGap: 6,
                isBreakout: false
            )
        }

        if isCompactWindow {
            return Metrics(
                plateWidth: 294,
                plateHeight: 244,
                wellDiameter: 27.0,
                bowlDiameter: 32.5,
                outerEdgeMargin: 18,
                topPadding: topPadding,
                showBankBar: true,
                bankBarHeight: 25,
                bankBarGap: 5,
                isBreakout: true
            )
        }

        return Metrics(
            plateWidth: 310,
            plateHeight: 264,
            wellDiameter: 29.5,
            bowlDiameter: 35.5,
            outerEdgeMargin: 20,
            topPadding: topPadding,
            showBankBar: true,
            bankBarHeight: 26,
            bankBarGap: 6,
            isBreakout: true
        )
    }
}

// MARK: - Ergonomic Sculpted Artist Kidney Palette Silhouette

/// Smooth C1-continuous ergonomic painter's kidney palette silhouette with a lush rounded upper lobe,
/// sweeping convex outer arc, gentle inward waist concavity, and softly rounded lower lobe.
/// Supports horizontal mirroring (`mirrored: true`) for Left-Handed mode so the cantilevered cheek
/// and ergonomic waist always reach gracefully outward toward the canvas workspace.
struct ArtistKidneyPaletteShape: InsettableShape {
    var insetAmount: CGFloat = 0
    var mirrored: Bool = false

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
            let mx = mirrored ? (1.0 - nx) : nx
            return CGPoint(x: r.minX + mx * r.width, y: r.minY + ny * r.height)
        }

        var path = Path()
        // P0: Top crown (horizontal tangent)
        path.move(to: pt(0.48, 0.025))

        // P0 -> P1: Sweeping upper-outer shoulder into wide belly (vertical tangent)
        path.addCurve(
            to: pt(0.965, 0.440),
            control1: pt(0.740, 0.025),
            control2: pt(0.965, 0.175)
        )

        // P1 -> P2: Generous lower-outer arc to rounded base (horizontal tangent)
        path.addCurve(
            to: pt(0.520, 0.975),
            control1: pt(0.965, 0.705),
            control2: pt(0.810, 0.975)
        )

        // P2 -> P3: Lower base curving smoothly up into protruding lower lobe (vertical tangent)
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

        // P4 -> P5: Waist sweeping outward into plush protruding upper cheek (vertical tangent)
        path.addCurve(
            to: pt(0.045, 0.295),
            control1: pt(0.215, 0.465),
            control2: pt(0.045, 0.405)
        )

        // P5 -> P0: Upper dome returning smoothly to top crown (horizontal tangent)
        path.addCurve(
            to: pt(0.480, 0.025),
            control1: pt(0.045, 0.115),
            control2: pt(0.220, 0.025)
        )

        path.closeSubpath()
        return path
    }
}

// MARK: - AQUA • Atelier Breakout Sculpted Crystal Kidney Palette

/// The studio's signature sculpted Liquid Glass painter's kidney palette:
/// - **Cantilevered Breakout Presence**: Reaches `~48 pt` past the `274 pt` sidebar's frosted glass seam
///   into the studio workspace (mirroring gracefully to the right in Left-Handed mode), and glides
///   smoothly inward when `PhysicalPaletteView` or `BrushGalleryView` opens.
/// - **Center Press-and-Drag Chromatic Gradient**: Pressing & holding/dragging in the central wet glass
///   mixing pool blooms a `236 pt` optical Display P3 watercolor gradient disc (`Espectro`, `Armonía`,
///   or `Tono`) with a live magnified comparison loupe and real physical Kubelka-Munk pigment recipes.
///   Quick-clicking the center still unfolds the full `PhysicalPaletteView` (`P`).
/// - **4 Instant Palette Banks (9 Wells Each)**:
///   1. `Esencial`: 9 pure split-primary + studio pigments
///   2. `Estudio`: Extended earth, shadow, phthalo, titanium white & custom `+` pigments
///   3. `Mezclas`: 9 classic curated everyday 2–3 pigment watercolor mixtures (swirled wet pools)
///   4. `Mías`: Your 8 persistent saved mixtures + 1-tap quick save (`+`)
/// - **Ergonomic Protruding Waist Dock**: Water Rinse crystal droplet (`W`) + 3 Recent Mix memory pearls,
///   plus `⌥+Click` instant `+35%` dash-mixing on any pigment or mix well.
struct AquaKidneyPaletteView: View {
    @Bindable var model: StudioModel
    private let onRight: Bool
    private let maxAvailableHeight: CGFloat
    private let paletteNamespace: Namespace.ID?
    #if DEBUG
    private let previewBloomOffset: CGPoint?
    #endif

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private enum KidneyAccessoryFocus: Hashable {
        case gradientMode
        case unfoldPalette
        case unfoldOrb
        case saveMixOrb
        case deposit
        case pin
    }

    @FocusState private var focusedAccessoryControl: KidneyAccessoryFocus?

    private var _isHoveringPlate = SwiftUI.State<Bool>(initialValue: false)
    private var _isHoveringCapsule = SwiftUI.State<Bool>(initialValue: false)
    private var _isHoveringCenter = SwiftUI.State<Bool>(initialValue: false)
    private var _isPressingCenter = SwiftUI.State<Bool>(initialValue: false)

    // Live Center Gradient Bloom state
    private var _isGradientBloomOpen = SwiftUI.State<Bool>(initialValue: false)
    private var _gradientPointerOffset = SwiftUI.State<CGPoint>(initialValue: .zero)
    private var _gradientSample = SwiftUI.State<KidneyGradientSample?>(initialValue: nil)
    private var _gradientIsCancelling = SwiftUI.State<Bool>(initialValue: false)
    private var _gradientDilutionOffset = SwiftUI.State<Double>(initialValue: 0.0)
    private var _gradientInitialColor = SwiftUI.State<Color>(initialValue: .blue)
    private var _gradientInitialRecipe = SwiftUI.State<PigmentRecipeModel>(initialValue: .single(slot: 0, water: 0.65, load: 0.72))
    private var _cachedGradientImage = SwiftUI.State<CGImage?>(initialValue: nil)
    private var _cachedGradientSignature = SwiftUI.State<String>(initialValue: "")

    // Inward watercolor ripple animation state
    private var _ripplePigmentColor = SwiftUI.State<Color?>(initialValue: nil)
    private var _ripplePigmentHighlight = SwiftUI.State<Color?>(initialValue: nil)
    private var _rippleOrigin = SwiftUI.State<CGPoint>(initialValue: .zero)
    private var _rippleInwardUnit = SwiftUI.State<CGVector>(initialValue: .zero)
    private var _rippleProgress = SwiftUI.State<CGFloat>(initialValue: 0)
    private var _rippleVisible = SwiftUI.State<Bool>(initialValue: false)
    private var _rippleGeneration = SwiftUI.State<Int>(initialValue: 0)

    private var isHoveringPlate: Bool {
        get { _isHoveringPlate.wrappedValue }
        nonmutating set { _isHoveringPlate.wrappedValue = newValue }
    }
    private var isHoveringCapsule: Bool {
        get { _isHoveringCapsule.wrappedValue }
        nonmutating set { _isHoveringCapsule.wrappedValue = newValue }
    }
    private var isHoveringCenter: Bool {
        get { _isHoveringCenter.wrappedValue }
        nonmutating set { _isHoveringCenter.wrappedValue = newValue }
    }
    private var isPressingCenter: Bool {
        get { _isPressingCenter.wrappedValue }
        nonmutating set { _isPressingCenter.wrappedValue = newValue }
    }
    private var isGradientBloomOpen: Bool {
        get { _isGradientBloomOpen.wrappedValue }
        nonmutating set { _isGradientBloomOpen.wrappedValue = newValue }
    }
    private var gradientPointerOffset: CGPoint {
        get { _gradientPointerOffset.wrappedValue }
        nonmutating set { _gradientPointerOffset.wrappedValue = newValue }
    }
    private var gradientSample: KidneyGradientSample? {
        get { _gradientSample.wrappedValue }
        nonmutating set { _gradientSample.wrappedValue = newValue }
    }
    private var gradientIsCancelling: Bool {
        get { _gradientIsCancelling.wrappedValue }
        nonmutating set { _gradientIsCancelling.wrappedValue = newValue }
    }
    private var gradientDilutionOffset: Double {
        get { _gradientDilutionOffset.wrappedValue }
        nonmutating set { _gradientDilutionOffset.wrappedValue = newValue }
    }
    private var gradientInitialColor: Color {
        get { _gradientInitialColor.wrappedValue }
        nonmutating set { _gradientInitialColor.wrappedValue = newValue }
    }
    private var gradientInitialRecipe: PigmentRecipeModel {
        get { _gradientInitialRecipe.wrappedValue }
        nonmutating set { _gradientInitialRecipe.wrappedValue = newValue }
    }
    private var cachedGradientImage: CGImage? {
        get { _cachedGradientImage.wrappedValue }
        nonmutating set { _cachedGradientImage.wrappedValue = newValue }
    }
    private var cachedGradientSignature: String {
        get { _cachedGradientSignature.wrappedValue }
        nonmutating set { _cachedGradientSignature.wrappedValue = newValue }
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

    #if DEBUG
    init(
        model: StudioModel,
        onRight: Bool = true,
        maxAvailableHeight: CGFloat = 860,
        paletteNamespace: Namespace.ID? = nil,
        previewBloomOffset: CGPoint? = nil
    ) {
        self.model = model
        self.onRight = onRight
        self.maxAvailableHeight = maxAvailableHeight
        self.paletteNamespace = paletteNamespace
        self.previewBloomOffset = previewBloomOffset
    }
    #else
    init(
        model: StudioModel,
        onRight: Bool = true,
        maxAvailableHeight: CGFloat = 860,
        paletteNamespace: Namespace.ID? = nil
    ) {
        self.model = model
        self.onRight = onRight
        self.maxAvailableHeight = maxAvailableHeight
        self.paletteNamespace = paletteNamespace
    }
    #endif

    private static let bloomDiameter: CGFloat = 236
    private static let bloomRadius: CGFloat = bloomDiameter * 0.5
    private static let cancelDistanceMultiplier: CGFloat = 1.58

    /// Generous 9-well sweeping outer arc normalized inside the kidney plate with 49–57 pt spacing
    /// on the full breakout plate and wide open central crystal mixing terrace.
    private static let nineWellArcAnchors: [CGPoint] = [
        CGPoint(x: 0.175, y: 0.295), // 0: Upper protruding cheek
        CGPoint(x: 0.315, y: 0.165), // 1: Upper-left crown
        CGPoint(x: 0.500, y: 0.132), // 2: Top crown
        CGPoint(x: 0.680, y: 0.185), // 3: Upper-right shoulder
        CGPoint(x: 0.818, y: 0.312), // 4: Upper-right belly
        CGPoint(x: 0.862, y: 0.488), // 5: Mid-right belly
        CGPoint(x: 0.815, y: 0.665), // 6: Lower-right belly
        CGPoint(x: 0.685, y: 0.805), // 7: Lower-right base
        CGPoint(x: 0.505, y: 0.865), // 8: Bottom crown
    ]

    /// Protruding ergonomic waist positions for the Water Rinse crystal drop + 3 Recent Mix memory pearls.
    private static let waterDropAnchor = CGPoint(x: 0.245, y: 0.775)
    private static let recentPearlAnchors: [CGPoint] = [
        CGPoint(x: 0.255, y: 0.642),
        CGPoint(x: 0.340, y: 0.742),
        CGPoint(x: 0.365, y: 0.848),
    ]

    /// Deterministic organic wash & spill variations per well so inward watercolor plumes and
    /// capillary puddles look genuinely hand-bled without flickering across redraws.
    fileprivate struct OrganicWashRecipe: Sendable {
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
            neckReach: 0.25, neckLateral: 2.5, neckWidth: 15,
            primaryReach: 0.40, primaryLateral: 4.5, primaryTiltDeg: 14, primarySize: CGSize(width: 42, height: 27),
            tendrilReach: 0.58, tendrilLateral: -5.5, tendrilTiltDeg: -16, tendrilSize: CGSize(width: 46, height: 22),
            sideReach: 0.30, sideLateral: -8.5, sideSize: CGSize(width: 24, height: 18),
            poolPhase: 0.25
        ),
        OrganicWashRecipe(
            neckReach: 0.24, neckLateral: -2.0, neckWidth: 14,
            primaryReach: 0.38, primaryLateral: -4.0, primaryTiltDeg: -11, primarySize: CGSize(width: 40, height: 25),
            tendrilReach: 0.56, tendrilLateral: 5.0, tendrilTiltDeg: 15, tendrilSize: CGSize(width: 44, height: 21),
            sideReach: 0.28, sideLateral: 8.0, sideSize: CGSize(width: 23, height: 18),
            poolPhase: 1.15
        ),
        OrganicWashRecipe(
            neckReach: 0.26, neckLateral: 2.8, neckWidth: 16,
            primaryReach: 0.42, primaryLateral: 5.0, primaryTiltDeg: 16, primarySize: CGSize(width: 44, height: 28),
            tendrilReach: 0.60, tendrilLateral: -4.2, tendrilTiltDeg: -12, tendrilSize: CGSize(width: 48, height: 23),
            sideReach: 0.29, sideLateral: -8.0, sideSize: CGSize(width: 26, height: 19),
            poolPhase: 2.10
        ),
        OrganicWashRecipe(
            neckReach: 0.25, neckLateral: -2.2, neckWidth: 15,
            primaryReach: 0.39, primaryLateral: -4.5, primaryTiltDeg: -13, primarySize: CGSize(width: 41, height: 26),
            tendrilReach: 0.57, tendrilLateral: 4.8, tendrilTiltDeg: 12, tendrilSize: CGSize(width: 45, height: 21),
            sideReach: 0.28, sideLateral: 8.5, sideSize: CGSize(width: 24, height: 18),
            poolPhase: 3.05
        ),
        OrganicWashRecipe(
            neckReach: 0.26, neckLateral: 2.0, neckWidth: 15,
            primaryReach: 0.41, primaryLateral: 4.2, primaryTiltDeg: 11, primarySize: CGSize(width: 43, height: 27),
            tendrilReach: 0.59, tendrilLateral: -6.0, tendrilTiltDeg: -14, tendrilSize: CGSize(width: 46, height: 22),
            sideReach: 0.29, sideLateral: -8.5, sideSize: CGSize(width: 25, height: 19),
            poolPhase: 4.00
        ),
        OrganicWashRecipe(
            neckReach: 0.24, neckLateral: -2.4, neckWidth: 14,
            primaryReach: 0.38, primaryLateral: -4.2, primaryTiltDeg: -15, primarySize: CGSize(width: 40, height: 25),
            tendrilReach: 0.55, tendrilLateral: 4.4, tendrilTiltDeg: 13, tendrilSize: CGSize(width: 43, height: 21),
            sideReach: 0.27, sideLateral: 7.5, sideSize: CGSize(width: 23, height: 18),
            poolPhase: 4.95
        ),
        OrganicWashRecipe(
            neckReach: 0.25, neckLateral: 2.0, neckWidth: 14,
            primaryReach: 0.39, primaryLateral: 3.8, primaryTiltDeg: 13, primarySize: CGSize(width: 41, height: 26),
            tendrilReach: 0.57, tendrilLateral: -4.8, tendrilTiltDeg: -11, tendrilSize: CGSize(width: 44, height: 21),
            sideReach: 0.28, sideLateral: -8.0, sideSize: CGSize(width: 24, height: 18),
            poolPhase: 5.75
        ),
        OrganicWashRecipe(
            neckReach: 0.24, neckLateral: -1.8, neckWidth: 14,
            primaryReach: 0.38, primaryLateral: -3.8, primaryTiltDeg: -12, primarySize: CGSize(width: 40, height: 25),
            tendrilReach: 0.56, tendrilLateral: 4.2, tendrilTiltDeg: 14, tendrilSize: CGSize(width: 43, height: 21),
            sideReach: 0.27, sideLateral: 7.8, sideSize: CGSize(width: 23, height: 18),
            poolPhase: 6.40
        ),
        OrganicWashRecipe(
            neckReach: 0.25, neckLateral: 2.2, neckWidth: 15,
            primaryReach: 0.40, primaryLateral: 4.0, primaryTiltDeg: 12, primarySize: CGSize(width: 42, height: 26),
            tendrilReach: 0.58, tendrilLateral: -4.5, tendrilTiltDeg: -13, tendrilSize: CGSize(width: 45, height: 22),
            sideReach: 0.28, sideLateral: -7.8, sideSize: CGSize(width: 24, height: 18),
            poolPhase: 7.20
        ),
    ]

    // MARK: - Unified Well Descriptor across all 4 Banks

    fileprivate enum WellKind {
        case purePigment(PigmentMetadata)
        case curatedMix(CuratedSimpleMix, primary: Color, secondary: Color, mixed: Color)
        case savedMixture(slotIndex: Int, saved: SavedMixtureSlot?)
        case quickSaveAction
    }

    fileprivate struct PositionedWell: Identifiable {
        let id: String
        let index: Int
        let kind: WellKind
        let center: CGPoint
        let inwardUnit: CGVector
        let angleFromCenter: Double
        let primaryColor: Color
        let highlightColor: Color
        let deepColor: Color
        let secondarySwirlColor: Color?
        let pillLabel: String
        let tooltip: String
        let accessibilityLabel: String
        let accessibilityValue: String
        let travelPigmentID: Int?
        let harmonyRecipe: PigmentRecipeModel?
    }

    private var metrics: AquaKidneyPaletteLayout.Metrics {
        AquaKidneyPaletteLayout.metrics(
            onRight: onRight,
            maxAvailableHeight: maxAvailableHeight,
            isPaletteUnfolded: model.isPaletteUnfolded,
            isBrushGalleryOpen: model.isBrushGalleryOpen
        )
    }

    private var mirrored: Bool { !onRight }

    private var increaseContrast: Bool {
        colorSchemeContrast == .increased
    }

    private var isShowingHoverCapsule: Bool {
        let hasCapsuleFocus = focusedAccessoryControl == .gradientMode
            || focusedAccessoryControl == .unfoldPalette
            || focusedAccessoryControl == .deposit
            || focusedAccessoryControl == .pin
        return (isHoveringPlate || isHoveringCapsule || hasCapsuleFocus) && !isGradientBloomOpen
    }

    private var activeDominantSlot: Int? {
        model.activeRecipe.isCleanWater ? nil : model.activeRecipe.dominantSlot
    }

    private func platePoint(_ normalized: CGPoint, metrics m: AquaKidneyPaletteLayout.Metrics) -> CGPoint {
        let mx = mirrored ? (1.0 - normalized.x) : normalized.x
        return CGPoint(x: mx * m.plateWidth, y: normalized.y * m.plateHeight)
    }

    private func terraceCenter(for m: AquaKidneyPaletteLayout.Metrics) -> CGPoint {
        platePoint(CGPoint(x: 0.480, y: 0.505), metrics: m)
    }

    private func positionedWells(for m: AquaKidneyPaletteLayout.Metrics) -> [PositionedWell] {
        let center = terraceCenter(for: m)
        let catalog = model.factoryPigments

        func makeWell(
            id: String,
            index: Int,
            anchor: CGPoint,
            kind: WellKind,
            primary: Color,
            highlight: Color,
            deep: Color,
            secondarySwirl: Color? = nil,
            pillLabel: String,
            tooltip: String,
            a11yLabel: String,
            a11yValue: String,
            travelID: Int? = nil,
            harmonyRecipe: PigmentRecipeModel? = nil
        ) -> PositionedWell {
            let pt = platePoint(anchor, metrics: m)
            let dx = center.x - pt.x
            let dy = center.y - pt.y
            let dist = max(hypot(dx, dy), 1)
            let angleFromCenter = atan2(Double(pt.y - center.y), Double(pt.x - center.x))
            return PositionedWell(
                id: id,
                index: index,
                kind: kind,
                center: pt,
                inwardUnit: CGVector(dx: dx / dist, dy: dy / dist),
                angleFromCenter: angleFromCenter,
                primaryColor: primary,
                highlightColor: highlight,
                deepColor: deep,
                secondarySwirlColor: secondarySwirl,
                pillLabel: pillLabel,
                tooltip: tooltip,
                accessibilityLabel: a11yLabel,
                accessibilityValue: a11yValue,
                travelPigmentID: travelID,
                harmonyRecipe: harmonyRecipe
            )
        }

        func compactCode(for pigment: PigmentMetadata) -> String {
            if pigment.id == 11 { return "Payne" }
            if pigment.id == 8 { return "PB15" }
            if pigment.isCustom { return pigment.code }
            return pigment.code
        }

        func tintVariants(r: Float, g: Float, b: Float) -> (base: Color, highlight: Color, deep: Color) {
            let base = Color(.displayP3, red: Double(r), green: Double(g), blue: Double(b), opacity: 1.0)
            let hi = Color(
                .displayP3,
                red: Double(min(r * 1.18 + 0.08, 1.0)),
                green: Double(min(g * 1.18 + 0.08, 1.0)),
                blue: Double(min(b * 1.18 + 0.08, 1.0)),
                opacity: 1.0
            )
            let deep = Color(
                .displayP3,
                red: Double(max(r * 0.62, 0.02)),
                green: Double(max(g * 0.62, 0.02)),
                blue: Double(max(b * 0.62, 0.02)),
                opacity: 1.0
            )
            return (base, hi, deep)
        }

        switch model.selectedKidneyBank {
        case .essential:
            let slots = KidneyPaletteBank.essentialSlotOrder
            return slots.enumerated().compactMap { idx, slot in
                guard idx < Self.nineWellArcAnchors.count,
                      let pigment = model.pigmentMetadata(forSlot: slot) else { return nil }
                return makeWell(
                    id: "essential-\(pigment.id)",
                    index: idx,
                    anchor: Self.nineWellArcAnchors[idx],
                    kind: .purePigment(pigment),
                    primary: pigment.swatchColor,
                    highlight: pigment.swatchHighlight,
                    deep: pigment.swatchDeep,
                    pillLabel: compactCode(for: pigment),
                    tooltip: StudioL10n.string("\(pigment.name) (\(pigment.code)) — \(pigment.traitCaption) · ⌥+clic para mezclar toque"),
                    a11yLabel: StudioL10n.string("\(pigment.name), código \(pigment.code)"),
                    a11yValue: pigment.traitCaption,
                    travelID: pigment.id,
                    harmonyRecipe: .single(slot: pigment.id, water: 0.65, load: 0.72)
                )
            }

        case .studio:
            var slots = KidneyPaletteBank.studioSlotOrder
            if model.customPigments[14] != nil {
                slots[8] = 14
            }
            if model.customPigments[15] != nil {
                slots[1] = 15
            }
            return slots.enumerated().compactMap { idx, slot in
                guard idx < Self.nineWellArcAnchors.count,
                      let pigment = model.pigmentMetadata(forSlot: slot) else { return nil }
                return makeWell(
                    id: "studio-\(pigment.id)",
                    index: idx,
                    anchor: Self.nineWellArcAnchors[idx],
                    kind: .purePigment(pigment),
                    primary: pigment.swatchColor,
                    highlight: pigment.swatchHighlight,
                    deep: pigment.swatchDeep,
                    pillLabel: compactCode(for: pigment),
                    tooltip: StudioL10n.string("\(pigment.name) (\(pigment.code)) — \(pigment.traitCaption) · ⌥+clic para mezclar toque"),
                    a11yLabel: StudioL10n.string("\(pigment.name), código \(pigment.code)"),
                    a11yValue: pigment.traitCaption,
                    travelID: pigment.id,
                    harmonyRecipe: .single(slot: pigment.id, water: 0.65, load: 0.72)
                )
            }

        case .mixes:
            let mixes = CuratedSimpleMix.catalog
            // Well colors come from the engine's spectral preview: exactly what the brush will paint.
            let mixColors = model.paintPreviewDisplayP3(for: mixes.map(\.recipe))
            return mixes.enumerated().compactMap { idx, mix in
                guard idx < Self.nineWellArcAnchors.count, idx < mixColors.count else { return nil }
                let p3 = mixColors[idx]
                let colors = tintVariants(r: p3.r, g: p3.g, b: p3.b)
                let parts = mix.componentSwatches(catalog: catalog)
                let formula = mix.formulaCaption(catalog: catalog)
                return makeWell(
                    id: "mix-\(mix.id)",
                    index: idx,
                    anchor: Self.nineWellArcAnchors[idx],
                    kind: .curatedMix(mix, primary: parts.primary, secondary: parts.secondary, mixed: colors.base),
                    primary: colors.base,
                    highlight: colors.highlight,
                    deep: colors.deep,
                    secondarySwirl: parts.secondary,
                    pillLabel: mix.shortName,
                    tooltip: StudioL10n.string("\(mix.fullName) (\(formula)) — \(mix.note) · ⌥+clic para mezclar toque"),
                    a11yLabel: StudioL10n.string("\(mix.fullName), \(formula)"),
                    a11yValue: mix.note,
                    travelID: nil,
                    harmonyRecipe: mix.recipe
                )
            }

        case .saved:
            var list: [PositionedWell] = []
            for idx in 0..<StudioModel.savedMixtureSlotCount {
                guard idx < Self.nineWellArcAnchors.count else { break }
                let saved = idx < model.savedMixtures.count ? model.savedMixtures[idx] : nil
                if let saved {
                    let painted = model.paintPreviewDisplayP3(
                        for: saved.resolvedRecipe(catalog: catalog, customPigments: model.customPigments)
                    )
                    let colors = tintVariants(r: painted.r, g: painted.g, b: painted.b)
                    let shortLabel = KidneyPaletteFormatting.compactSavedWellLabel(
                        name: saved.name,
                        slotIndex: idx
                    )
                    list.append(
                        makeWell(
                            id: "saved-\(idx)",
                            index: idx,
                            anchor: Self.nineWellArcAnchors[idx],
                            kind: .savedMixture(slotIndex: idx, saved: saved),
                            primary: colors.base,
                            highlight: colors.highlight,
                            deep: colors.deep,
                            pillLabel: shortLabel,
                            tooltip: StudioL10n.string("Pocillo \(idx + 1): \(saved.name) — Clic para cargar · ⌥+clic para mezclar toque"),
                            a11yLabel: StudioL10n.string("Pocillo \(idx + 1): \(saved.name)"),
                            a11yValue: StudioL10n.string("Mezcla guardada"),
                            travelID: nil,
                            harmonyRecipe: saved.resolvedRecipe(catalog: catalog, customPigments: model.customPigments)
                        )
                    )
                } else {
                    let emptyNeutral = Color(.displayP3, red: 0.72, green: 0.78, blue: 0.84, opacity: 1.0)
                    list.append(
                        makeWell(
                            id: "saved-empty-\(idx)",
                            index: idx,
                            anchor: Self.nineWellArcAnchors[idx],
                            kind: .savedMixture(slotIndex: idx, saved: nil),
                            primary: emptyNeutral,
                            highlight: Color.white,
                            deep: emptyNeutral,
                            pillLabel: "+\(idx + 1)",
                            tooltip: StudioL10n.string("Pocillo \(idx + 1) vacío — Clic para guardar aquí la mezcla activa"),
                            a11yLabel: StudioL10n.string("Pocillo \(idx + 1) vacío"),
                            a11yValue: StudioL10n.string("Guardar mezcla activa"),
                            travelID: nil,
                            harmonyRecipe: nil
                        )
                    )
                }
            }
            // 9th arc slot: dedicated quick-save crystal dish
            let activeColor = model.activeDisplayRecipeColor
            list.append(
                makeWell(
                    id: "saved-quicksave",
                    index: 8,
                    anchor: Self.nineWellArcAnchors[8],
                    kind: .quickSaveAction,
                    primary: activeColor,
                    highlight: Color.white,
                    deep: activeColor,
                    pillLabel: StudioL10n.string("Guardar"),
                    tooltip: StudioL10n.string("Guardar la mezcla activa en el siguiente pocillo disponible"),
                    a11yLabel: StudioL10n.string("Guardar mezcla activa"),
                    a11yValue: model.activeRecipeTitle,
                    travelID: nil,
                    harmonyRecipe: nil
                )
            )
            return list
        }
    }

    private func isWellSelected(_ well: PositionedWell) -> Bool {
        guard !model.activeRecipe.isCleanWater else { return false }
        switch well.kind {
        case .purePigment(let pigment):
            return activeDominantSlot == pigment.id && model.activeRecipe.topComponents.count <= 1
        case .curatedMix(let mix, _, _, _):
            let mixRecipe = mix.recipe
            guard mixRecipe.dominantSlot == model.activeRecipe.dominantSlot else { return false }
            var diff: Float = 0
            for i in 0..<PigmentRecipeModel.slotCount {
                diff += abs(mixRecipe.slots[i] - model.activeRecipe.slots[i])
            }
            return diff < 0.08
        case .savedMixture(_, let saved):
            guard let saved else { return false }
            let savedRecipe = saved.resolvedRecipe(catalog: model.factoryPigments, customPigments: model.customPigments)
            var diff: Float = 0
            for i in 0..<PigmentRecipeModel.slotCount {
                diff += abs(savedRecipe.slots[i] - model.activeRecipe.slots[i])
            }
            return diff < 0.08 && abs(savedRecipe.water - model.activeRecipe.water) < 0.10
        case .quickSaveAction:
            return false
        }
    }

    // MARK: - Body

    var body: some View {
        let m = metrics
        let wells = positionedWells(for: m)
        let center = terraceCenter(for: m)

        VStack(alignment: onRight ? .trailing : .leading, spacing: m.bankBarGap) {
            // 1. Sculpted Crystal Kidney Plate (cantilevered past the sidebar's inner glass seam!)
            kidneyGlassPlate(metrics: m, wells: wells, center: center)
                .frame(width: m.plateWidth, height: m.plateHeight)
                .padding(onRight ? .trailing : .leading, m.outerEdgeMargin)
                .overlay(alignment: onRight ? .topTrailing : .topLeading) {
                    if model.isPaletteUnfolded {
                        pinButton
                            .padding(.top, 10)
                            .padding(onRight ? .trailing : .leading, m.outerEdgeMargin + 12)
                    } else if !isGradientBloomOpen {
                        unfoldCornerOrbButton
                            .padding(.top, 6)
                            .padding(onRight ? .trailing : .leading, m.outerEdgeMargin + 4)
                    }
                }
                .overlay(alignment: onRight ? .bottomTrailing : .bottomLeading) {
                    if !model.isPaletteUnfolded && !isGradientBloomOpen && model.selectedKidneyBank != .saved {
                        saveMixCornerOrbButton
                            .padding(.bottom, 8)
                            .padding(onRight ? .trailing : .leading, m.outerEdgeMargin + 4)
                    }
                }
                .overlay(alignment: .topLeading) {
                    // Live Press-and-Drag Center Chromatic Gradient Bloom
                    if isGradientBloomOpen {
                        let outwardShift: CGFloat = onRight ? -10 : 10
                        let bloomCenter = CGPoint(
                            x: (onRight ? 0 : m.outerEdgeMargin) + center.x + outwardShift,
                            y: center.y - 4
                        )
                        let footerTargetY = m.plateHeight + m.bankBarGap + (m.showBankBar ? m.bankBarHeight * 0.5 : 14)
                        centerGradientBloomOverlay(
                            bloomCenter: bloomCenter,
                            footerOffsetY: footerTargetY - bloomCenter.y,
                            wells: wells
                        )
                        .transition(
                            reduceMotion
                                ? .opacity
                                : .scale(scale: 0.90, anchor: .center).combined(with: .opacity)
                        )
                        .zIndex(80)
                    }
                }
                .contentShape(
                    KidneyPlateHitShape(
                        mirrored: mirrored,
                        plateWidth: m.plateWidth,
                        plateHeight: m.plateHeight,
                        outerEdgeMargin: m.outerEdgeMargin,
                        onRight: onRight
                    )
                )
                .onHover { hovering in
                    updateHoverState { isHoveringPlate = hovering }
                }

            // 2. Sleek 4-Bank Traveling Liquid Glass Selector docked cleanly inside the 274 pt sidebar width
            if m.showBankBar {
                bankSelectorStrip(height: m.bankBarHeight)
                    .frame(width: AquaKidneyPaletteLayout.sidebarWidth - 28)
                    .padding(onRight ? .trailing : .leading, 14)
                    .opacity(isGradientBloomOpen ? 0.0 : 1.0)
                    .allowsHitTesting(!isGradientBloomOpen)
                    .transition(.opacity)
            }
        }
        .padding(.top, m.topPadding)
        .overlay(alignment: onRight ? .bottomTrailing : .bottomLeading) {
            Group {
                if !model.isPaletteUnfolded {
                    floatingHoverCapsule
                        .padding(onRight ? .trailing : .leading, 14)
                } else if let slot = activeDominantSlot {
                    depositCapsule(slot: slot)
                        .padding(onRight ? .trailing : .leading, 24)
                }
            }
            .offset(y: model.isPaletteUnfolded ? 14 : 26)
            .zIndex(30)
        }
        .animation(reduceMotion ? nil : LiquidGlassMotion.morphSpring, value: m.isBreakout)
        .animation(reduceMotion ? nil : .spring(response: 0.22, dampingFraction: 0.82), value: isGradientBloomOpen)
        .onChange(of: model.isActivelyPainting) { _, painting in
            if painting && isGradientBloomOpen {
                cancelGradientBloom()
            }
        }
        .onChange(of: model.isPaletteUnfolded) { _, unfolded in
            if unfolded && isGradientBloomOpen {
                cancelGradientBloom()
            }
        }
        #if DEBUG
        .onAppear {
            if let previewOffset = previewBloomOffset, !isGradientBloomOpen {
                var tx = Transaction()
                tx.disablesAnimations = true
                withTransaction(tx) {
                    beginGradientBloom(initialOffset: previewOffset, wells: wells)
                }
            }
        }
        #endif
    }

    // MARK: - Crystal-Clear Sculpted Liquid Glass Kidney Plate

    private func kidneyGlassPlate(
        metrics m: AquaKidneyPaletteLayout.Metrics,
        wells: [PositionedWell],
        center: CGPoint
    ) -> some View {
        let shape = ArtistKidneyPaletteShape(mirrored: mirrored)
        let dark = colorScheme == .dark

        return ZStack {
            // 1. Crystal-clear sculpted optical glass kidney slab (zero `.glassEffect` custom-bezier artifacts!)
            crystalClearGlassBase(shape: shape, isBreakout: m.isBreakout)
                .opacity(isGradientBloomOpen ? 0.55 : 1.0)

            if !model.isPaletteUnfolded {
                // 2. Organic bleeding translucent watercolor channels, scalloped blooms & tendrils
                //    flowing seamlessly inward from each carved concave well into the clear center
                watercolorOrganicWashes(wells: wells, terraceCenter: center)
                    .clipShape(ArtistKidneyPaletteShape(insetAmount: 5.2, mirrored: mirrored))
                    .opacity(isGradientBloomOpen ? 0.14 : 1.0)
                    .blur(radius: isGradientBloomOpen ? 1.5 : 0.0)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            // 3. Multi-layered thick refractive crystal outer/inner bevels + curved skylight ribbon
            sculptedCrystalBevels(mirrored: mirrored)
                .opacity(isGradientBloomOpen ? 0.45 : 1.0)
                .allowsHitTesting(false)

            if model.isPaletteUnfolded {
                activeMixtureTerrace(metrics: m)
                    .transition(.opacity)
            } else {
                // 4. Interactive central crystal mixing pool:
                //    - Press & hold / drag -> blooms live Chromatic Gradient Disc
                //    - Quick tap -> unfolds full Porcelain Physical Palette (P)
                centralMixingTerraceControl(at: center, wells: wells)
                    .opacity(isGradientBloomOpen ? 0.08 : 1.0)

                // 5. Protruding ergonomic waist dock: Water Rinse droplet (W) + 3 Recent Mix crystal pearls
                protrudingWaistDock(metrics: m)
                    .opacity(isGradientBloomOpen ? 0.14 : 1.0)
                    .blur(radius: isGradientBloomOpen ? 1.2 : 0.0)
                    .allowsHitTesting(!isGradientBloomOpen)

                // 6. 9 deeply carved concave clear-glass dishes holding 100% pure Display P3 wet pools
                //    positioned strictly above glass layers so zero tint or blur alters pigment fidelity
                ForEach(wells) { well in
                    concaveWellButton(well: well, metrics: m)
                        .optionalPaletteTravel(id: well.travelPigmentID, in: paletteNamespace)
                        .position(well.center)
                        .opacity(isGradientBloomOpen ? 0.14 : 1.0)
                        .blur(radius: isGradientBloomOpen ? 1.2 : 0.0)
                        .allowsHitTesting(!isGradientBloomOpen)
                }
            }
        }
        .shadow(
            color: dark
                ? Color.black.opacity(m.isBreakout ? 0.56 : 0.46)
                : LiquidGlassTokens.Ramp.slate240.opacity(m.isBreakout ? 0.24 : 0.16),
            radius: m.isBreakout ? (dark ? 22 : 18) : (dark ? 14 : 11),
            x: m.isBreakout ? (onRight ? -7.0 : 7.0) : 1.5,
            y: m.isBreakout ? 10.0 : 6.5
        )
        .shadow(
            color: Color.black.opacity(dark ? 0.28 : 0.08),
            radius: 3.2,
            x: 0,
            y: 1.8
        )
    }

    /// Lightweight blown optical crystal slab strictly clipped to `ArtistKidneyPaletteShape`.
    /// Intentionally avoids `.glassEffect(..., in: customBezierShape)` because arbitrary cubic-bezier
    /// `InsettableShape` masks trigger macOS 26/27 SDF normal-map distortion in Light Mode.
    @ViewBuilder
    private func crystalClearGlassBase(shape: ArtistKidneyPaletteShape, isBreakout: Bool) -> some View {
        let dark = colorScheme == .dark
        let startPt: UnitPoint = mirrored ? .topTrailing : .topLeading
        let endPt: UnitPoint = mirrored ? .bottomLeading : .bottomTrailing

        ZStack {
            // Primary luminous translucent blown-crystal body
            shape
                .fill(
                    LinearGradient(
                        colors: dark
                            ? [
                                Color(.displayP3, red: 0.145, green: 0.168, blue: 0.208, opacity: reduceTransparency ? 0.94 : (isBreakout ? 0.74 : 0.58)),
                                Color(.displayP3, red: 0.088, green: 0.102, blue: 0.128, opacity: reduceTransparency ? 0.95 : (isBreakout ? 0.58 : 0.44)),
                                Color(.displayP3, red: 0.125, green: 0.148, blue: 0.188, opacity: reduceTransparency ? 0.94 : (isBreakout ? 0.70 : 0.54)),
                            ]
                            : [
                                Color(.displayP3, red: 0.992, green: 0.996, blue: 1.000, opacity: reduceTransparency ? 0.95 : (isBreakout ? 0.78 : 0.62)),
                                Color(.displayP3, red: 0.958, green: 0.974, blue: 0.992, opacity: reduceTransparency ? 0.92 : (isBreakout ? 0.52 : 0.34)),
                                Color(.displayP3, red: 0.908, green: 0.942, blue: 0.978, opacity: reduceTransparency ? 0.94 : (isBreakout ? 0.66 : 0.48)),
                            ],
                        startPoint: startPt,
                        endPoint: endPt
                    )
                )

            // Soft luminous skylight veil across the upper cheek & central mixing terrace
            shape
                .fill(
                    RadialGradient(
                        colors: dark
                            ? [
                                LiquidGlassTokens.Ramp.cerulean830.opacity(isBreakout ? 0.14 : 0.09),
                                Color.white.opacity(0.04),
                                Color.clear,
                            ]
                            : [
                                Color.white.opacity(isBreakout ? 0.52 : 0.36),
                                Color(.displayP3, red: 0.94, green: 0.97, blue: 1.0, opacity: 0.18),
                                Color.clear,
                            ],
                        center: UnitPoint(x: mirrored ? 0.68 : 0.32, y: 0.26),
                        startRadius: 8,
                        endRadius: 195
                    )
                )

            // Subtle icy inner meniscus depth glow hugging the outer crystal wall
            shape
                .inset(by: 3.0)
                .strokeBorder(
                    LinearGradient(
                        colors: dark
                            ? [
                                Color.white.opacity(0.14),
                                LiquidGlassTokens.aquaCeruleanLight.opacity(0.10),
                                Color.clear,
                            ]
                            : [
                                Color.white.opacity(0.68),
                                LiquidGlassTokens.Ramp.slate840.opacity(0.28),
                                Color.white.opacity(0.46),
                            ],
                        startPoint: startPt,
                        endPoint: endPt
                    ),
                    lineWidth: 6.5
                )
                .blur(radius: 3.0)
                .clipShape(shape)
        }
    }

    // MARK: - 4-Bank Liquid Glass Segmented Strip (`Esencial` · `Estudio` · `Mezclas` · `Mías`)

    private func bankSelectorStrip(height: CGFloat) -> some View {
        LiquidGlassSegmentedControl(
            options: Array(KidneyPaletteBank.allCases),
            selection: $model.selectedKidneyBank,
            cornerRadius: 8.5,
            padding: 2.5,
            spacing: 2,
            helpForOption: { $0.helpText }
        ) { bank, isSelected in
            Text(bank.shortLabel)
                .font(isSelected ? LiquidGlassTokens.Typography.microSemibold : LiquidGlassTokens.Typography.microMedium)
                .foregroundStyle(isSelected ? .primary : .secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .frame(height: max(height - 5, 18))
                .padding(.horizontal, 2)
                .accessibilityLabel(bank.label)
        }
        .accessibilityLabel(StudioL10n.string("Banco de colores de la paleta"))
    }

    // MARK: - Interactive Central Crystal Mixing Terrace (Living Active Pool + Press-Drag Gradient)

    private func centralMixingTerraceControl(at center: CGPoint, wells: [PositionedWell]) -> some View {
        let dark = colorScheme == .dark
        let activeColor = gradientSample?.achievedColor ?? model.activeDisplayRecipeColor
        let isWater = (gradientSample?.isCleanWater ?? model.activeRecipe.isCleanWater)
        let poolScale: CGFloat = if reduceMotion {
            1.0
        } else if isPressingCenter {
            0.94
        } else if isHoveringCenter {
            1.06
        } else {
            1.0
        }

        return ZStack {
            // Subtle iridescent chromatic halo gently hinting that press-and-drag opens the color gradient
            Circle()
                .strokeBorder(
                    AngularGradient(
                        colors: [
                            Color(.displayP3, red: 0.90, green: 0.24, blue: 0.36, opacity: 1.0),
                            Color(.displayP3, red: 0.96, green: 0.72, blue: 0.16, opacity: 1.0),
                            Color(.displayP3, red: 0.18, green: 0.76, blue: 0.48, opacity: 1.0),
                            Color(.displayP3, red: 0.14, green: 0.54, blue: 0.92, opacity: 1.0),
                            Color(.displayP3, red: 0.54, green: 0.24, blue: 0.86, opacity: 1.0),
                            Color(.displayP3, red: 0.90, green: 0.24, blue: 0.36, opacity: 1.0),
                        ],
                        center: .center
                    ),
                    lineWidth: isHoveringCenter || isPressingCenter ? 2.2 : 1.35
                )
                .frame(width: 58, height: 58)
                .opacity(isHoveringCenter || isPressingCenter ? (dark ? 0.88 : 0.78) : (dark ? 0.36 : 0.28))
                .blur(radius: isHoveringCenter ? 0.4 : 0.8)

            // Recessed carved crystal mixing basin rim
            Circle()
                .fill(
                    LinearGradient(
                        colors: dark
                            ? [Color.black.opacity(0.36), Color.white.opacity(0.18)]
                            : [LiquidGlassTokens.Ramp.slate400.opacity(0.16), Color.white.opacity(0.76)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .frame(width: 52, height: 52)
                .overlay(
                    Circle()
                        .strokeBorder(
                            Color.white.opacity(dark ? (isHoveringCenter ? 0.56 : 0.30) : (isHoveringCenter ? 0.96 : 0.78)),
                            lineWidth: 1.1
                        )
                )

            // Pure Display P3 living active wet watercolor puddle with organic pigment core
            ZStack {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: isWater
                                ? [
                                    Color.white.opacity(dark ? 0.46 : 0.84),
                                    LiquidGlassTokens.aquaCeruleanLight.opacity(dark ? 0.44 : 0.48),
                                    LiquidGlassTokens.aquaCeruleanDeep.opacity(dark ? 0.32 : 0.24),
                                ]
                                : [
                                    activeColor.opacity(0.68),
                                    activeColor.opacity(0.88),
                                    activeColor,
                                ],
                            center: UnitPoint(x: 0.34, y: 0.30),
                            startRadius: 2,
                            endRadius: 23
                        )
                    )

                if !isWater {
                    Canvas { context, size in
                        let c = CGPoint(x: size.width * 0.52, y: size.height * 0.52)
                        let r = min(size.width, size.height) * 0.40
                        Self.drawOrganicWatercolorBlob(
                            in: context,
                            center: c,
                            radiusX: r * 1.06,
                            radiusY: r * 0.92,
                            angle: -0.35,
                            phase: 1.7,
                            fillStops: [
                                .init(color: activeColor.opacity(0.95), location: 0.0),
                                .init(color: activeColor.opacity(0.75), location: 0.72),
                                .init(color: activeColor.opacity(0.18), location: 1.0),
                            ],
                            capillaryStrokeColor: activeColor.opacity(0.45)
                        )
                    }
                    .blur(radius: 0.5)
                    .clipShape(Circle())
                }

                // Glossy curved wet liquid meniscus glint + specular arc
                Canvas { context, size in
                    var arc = Path()
                    arc.move(to: CGPoint(x: size.width * 0.20, y: size.height * 0.46))
                    arc.addQuadCurve(
                        to: CGPoint(x: size.width * 0.50, y: size.height * 0.19),
                        control: CGPoint(x: size.width * 0.22, y: size.height * 0.21)
                    )
                    context.stroke(
                        arc,
                        with: .color(Color.white.opacity(dark ? 0.76 : 0.82)),
                        style: StrokeStyle(lineWidth: 1.5, lineCap: .round)
                    )
                }
                .allowsHitTesting(false)
            }
            .frame(width: 44, height: 44)
            .overlay(
                Circle()
                    .strokeBorder(Color.white.opacity(dark ? 0.44 : 0.76), lineWidth: 0.9)
            )
            .shadow(
                color: activeColor.opacity(dark ? 0.44 : 0.26),
                radius: isHoveringCenter ? 10 : 6,
                y: 2
            )

            // Crisp micro-glyph subtly revealing center interactivity on hover
            if isHoveringCenter && !isGradientBloomOpen {
                Image(systemName: "eyedropper.halffull")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .shadow(color: Color.black.opacity(0.45), radius: 2, y: 1)
                    .transition(.opacity)
            }

            // Native AppKit zero-lag press-hold-drag & quick-tap capture layer
            CenterGradientPressCaptureView(
                onHoverChanged: { hovering in
                    if isHoveringCenter != hovering {
                        updateHoverState { isHoveringCenter = hovering }
                    }
                },
                onPressChanged: { pressing in
                    isPressingCenter = pressing
                },
                onQuickTap: {
                    NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                    model.togglePalette()
                },
                onBloomBegin: { initialOffset in
                    beginGradientBloom(initialOffset: initialOffset, wells: wells)
                },
                onBloomDrag: { offset in
                    updateGradientBloom(offset: offset, wells: wells)
                },
                onBloomScrollDilution: { delta in
                    adjustGradientDilution(delta: delta, wells: wells)
                },
                onBloomCycleMode: {
                    cycleGradientModeWhileDragging(wells: wells)
                },
                onBloomEnd: { cancelled in
                    finishGradientBloom(cancelled: cancelled)
                }
            )
            .frame(width: 82, height: 82)
            .clipShape(Circle())
        }
        .scaleEffect(poolScale)
        .animation(reduceMotion ? nil : LiquidGlassMotion.pressSpring, value: isHoveringCenter)
        .animation(reduceMotion ? nil : LiquidGlassMotion.pressSpring, value: isPressingCenter)
        .position(center)
        .help(StudioL10n.string("Mantén pulsado y arrastra para mezclar con degradado · Clic rápido para desplegar paleta (P)"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(StudioL10n.string("Mezclador central — \(model.activeRecipeTitle)"))
        .accessibilityHint(StudioL10n.string("Mantén pulsado y arrastra para elegir color en degradado, o pulsa para desplegar la paleta"))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction {
            model.togglePalette()
        }
        .accessibilityAction(named: Text(StudioL10n.string("Cambiar modo de degradado"))) {
            model.selectedKidneyGradientMode = model.selectedKidneyGradientMode.next
        }
    }

    // MARK: - Live Center Gradient Bloom Lifecycle & Rendering

    private func harmonyAnchors(from wells: [PositionedWell]) -> [KidneyHarmonyAnchor] {
        wells.compactMap { well in
            guard let recipe = well.harmonyRecipe, !recipe.isCleanWater else { return nil }
            return KidneyHarmonyAnchor(angleRadians: well.angleFromCenter, recipe: recipe)
        }
    }

    private func gradientCacheSignature(
        mode: KidneyGradientMode,
        wells: [PositionedWell],
        baseRecipe: PigmentRecipeModel,
        dilution: Double
    ) -> String {
        let qDil = Int((dilution * 24.0).rounded())
        let paper = model.activePaperDisplayP3()
        let qPaper = "\(Int(paper.r * 100))-\(Int(paper.g * 100))-\(Int(paper.b * 100))"
        // Custom `+` pigments and engine availability change the evaluated colors, so key on them too.
        let qCustom = model.customPigments.keys.sorted().map { slot -> String in
            let m = model.customPigments[slot]
            return "\(slot):\(Int((m?.previewR ?? 0) * 255))-\(Int((m?.previewG ?? 0) * 255))-\(Int((m?.previewB ?? 0) * 255))"
        }.joined(separator: ",")
        let qEngine = model.engineBridge.isAttached ? "E" : "A"
        let env = "\(qPaper)|\(qDil)|\(qCustom)|\(qEngine)"
        switch mode {
        case .spectrum:
            return "spec|\(env)"
        case .harmony:
            let recipesKey = wells.compactMap(\.harmonyRecipe).map { r in
                r.topComponents.map { "\($0.slot):\(Int(($0.fraction * 100).rounded()))" }.joined(separator: "+")
            }.joined(separator: ",")
            return "harm|\(recipesKey)|\(env)"
        case .tone:
            let slotsKey = baseRecipe.topComponents.map { "\($0.slot):\(Int(($0.fraction * 100).rounded()))" }.joined(separator: ",")
            let wl = "\(Int((baseRecipe.water * 20).rounded()))-\(Int((baseRecipe.load * 20).rounded()))"
            return "tone|\(slotsKey)|\(wl)|\(env)"
        }
    }

    private func ensureGradientImageCached(wells: [PositionedWell]) {
        let mode = model.selectedKidneyGradientMode
        let sig = gradientCacheSignature(
            mode: mode,
            wells: wells,
            baseRecipe: gradientInitialRecipe,
            dilution: gradientDilutionOffset
        )
        if cachedGradientSignature == sig, cachedGradientImage != nil {
            return
        }
        let img = KidneyGradientSampler.renderGradientDiscCGImage(
            diameterPx: 300,
            mode: mode,
            anchors: harmonyAnchors(from: wells),
            baseRecipe: gradientInitialRecipe,
            dilutionOffset: gradientDilutionOffset,
            evaluate: model.recipeColorEvaluator
        )
        cachedGradientImage = img
        cachedGradientSignature = sig
    }

    private func evaluateGradientSample(at offset: CGPoint, wells: [PositionedWell]) -> KidneyGradientSample {
        let normPt = CGPoint(
            x: offset.x / Self.bloomRadius,
            y: offset.y / Self.bloomRadius
        )
        return KidneyGradientSampler.sample(
            mode: model.selectedKidneyGradientMode,
            normalizedPoint: normPt,
            anchors: harmonyAnchors(from: wells),
            baseRecipe: gradientInitialRecipe,
            dilutionOffset: gradientDilutionOffset,
            evaluate: model.recipeColorEvaluator
        )
    }

    private func beginGradientBloom(initialOffset: CGPoint, wells: [PositionedWell]) {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        gradientInitialColor = model.activeDisplayRecipeColor
        gradientInitialRecipe = model.activeRecipe
        gradientDilutionOffset = 0.0
        gradientIsCancelling = false
        gradientPointerOffset = initialOffset
        ensureGradientImageCached(wells: wells)
        gradientSample = evaluateGradientSample(at: initialOffset, wells: wells)
        isGradientBloomOpen = true
    }

    private func updateGradientBloom(offset: CGPoint, wells: [PositionedWell]) {
        gradientPointerOffset = offset
        let dist = hypot(offset.x, offset.y)
        let nowCancelling = dist > Self.bloomRadius * Self.cancelDistanceMultiplier
        if nowCancelling != gradientIsCancelling {
            gradientIsCancelling = nowCancelling
            NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .default)
        }
        gradientSample = evaluateGradientSample(at: offset, wells: wells)
    }

    private func adjustGradientDilution(delta: Double, wells: [PositionedWell]) {
        let next = min(max(gradientDilutionOffset + delta, -0.35), 0.35)
        guard abs(next - gradientDilutionOffset) > 0.004 else { return }
        gradientDilutionOffset = next
        ensureGradientImageCached(wells: wells)
        gradientSample = evaluateGradientSample(at: gradientPointerOffset, wells: wells)
    }

    private func cycleGradientModeWhileDragging(wells: [PositionedWell]) {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
        model.selectedKidneyGradientMode = model.selectedKidneyGradientMode.next
        ensureGradientImageCached(wells: wells)
        gradientSample = evaluateGradientSample(at: gradientPointerOffset, wells: wells)
    }

    private func finishGradientBloom(cancelled: Bool) {
        let shouldCommit = !cancelled && !gradientIsCancelling
        let committedSample = gradientSample
        isGradientBloomOpen = false
        isPressingCenter = false
        gradientIsCancelling = false
        gradientSample = nil

        if shouldCommit, let sample = committedSample {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            model.applyKidneyGradientSample(sample)
        }
    }

    private func cancelGradientBloom() {
        finishGradientBloom(cancelled: true)
    }

    // MARK: - Center Gradient Bloom Visuals (Retina Display P3 Optical Disc + Magnifier Loupe)

    private func centerGradientBloomOverlay(
        bloomCenter: CGPoint,
        footerOffsetY: CGFloat,
        wells: [PositionedWell]
    ) -> some View {
        let dark = colorScheme == .dark
        let mode = model.selectedKidneyGradientMode
        let sample = gradientSample
        let clampedPt = sample?.normalizedPoint ?? .zero
        let reticleX = clampedPt.x * Self.bloomRadius
        let reticleY = clampedPt.y * Self.bloomRadius
        let paper = model.activePaperDisplayP3()
        let opaquePaperBacking = Color(.displayP3, red: paper.r, green: paper.g, blue: paper.b, opacity: 1.0)

        // Keep floating magnifier loupe clear of the top window edge and outer window edge
        let preferBelow = reticleY < -36
        let rawLoupeX: CGFloat = reticleX + (onRight ? -24 : 24)
        let loupeOffsetX = min(max(rawLoupeX, -Self.bloomRadius + 16), Self.bloomRadius - 16)
        let rawLoupeY: CGFloat = preferBelow ? (reticleY + 62) : (reticleY - 64)
        let minSafeLoupeY = max(-Self.bloomRadius + 16, 44 - bloomCenter.y)
        let maxSafeLoupeY = Self.bloomRadius - 26
        let loupeOffsetY = min(max(rawLoupeY, minSafeLoupeY), maxSafeLoupeY)

        return ZStack {
            // 1. Thick blown-glass optical collar + 100% opaque Retina Display P3 gradient disc
            ZStack {
                // Opaque cotton-paper optical backing prevents any dimmed kidney well from bleeding through
                Circle()
                    .fill(opaquePaperBacking)
                    .frame(width: Self.bloomDiameter, height: Self.bloomDiameter)

                if let cgImage = cachedGradientImage {
                    Image(decorative: cgImage, scale: 2.0)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: Self.bloomDiameter, height: Self.bloomDiameter)
                        .clipShape(Circle())
                } else {
                    Circle()
                        .fill(model.activeDisplayRecipeColor)
                        .frame(width: Self.bloomDiameter, height: Self.bloomDiameter)
                }

                // Mode-specific delicate artist guides (zero obstruction to color judgment)
                gradientModeGuides(mode: mode, wells: wells)
                    .frame(width: Self.bloomDiameter, height: Self.bloomDiameter)
                    .allowsHitTesting(false)

                // Sculpted crystal optical bevel ring framing the gradient disc
                Circle()
                    .strokeBorder(
                        LinearGradient(
                            colors: dark
                                ? [
                                    Color.white.opacity(0.84),
                                    LiquidGlassTokens.aquaCeruleanLight.opacity(0.54),
                                    Color.white.opacity(0.24),
                                    Color.white.opacity(0.60),
                                ]
                                : [
                                    Color.white.opacity(0.99),
                                    LiquidGlassTokens.Ramp.slate770.opacity(0.62),
                                    LiquidGlassTokens.Ramp.slate450.opacity(0.38),
                                    Color.white.opacity(0.96),
                                ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 2.8
                    )
                    .frame(width: Self.bloomDiameter + 2, height: Self.bloomDiameter + 2)

                Circle()
                    .inset(by: 2.6)
                    .strokeBorder(Color.white.opacity(dark ? 0.28 : 0.68), lineWidth: 0.9)
                    .frame(width: Self.bloomDiameter, height: Self.bloomDiameter)

                // Dual-contrast optical reticle right on the sampled color point
                if !gradientIsCancelling {
                    ZStack {
                        Circle()
                            .fill(sample?.achievedColor ?? model.activeDisplayRecipeColor)
                            .frame(width: 14, height: 14)
                        Circle()
                            .strokeBorder(Color.black.opacity(0.66), lineWidth: 2.6)
                            .frame(width: 18, height: 18)
                        Circle()
                            .strokeBorder(Color.white.opacity(0.99), lineWidth: 1.6)
                            .frame(width: 16, height: 16)
                    }
                    .shadow(color: Color.black.opacity(0.36), radius: 3, y: 1)
                    .offset(x: reticleX, y: reticleY)
                }
            }
            .shadow(
                color: Color.black.opacity(dark ? 0.64 : 0.26),
                radius: 28,
                x: onRight ? -6 : 6,
                y: 12
            )
            .shadow(
                color: Color.black.opacity(dark ? 0.34 : 0.10),
                radius: 5,
                y: 2
            )

            // 2. Floating Magnified Display P3 Comparison Droplet Loupe + Live Physical Recipe Pill
            floatingGradientLoupe(sample: sample, dark: dark)
                .offset(x: loupeOffsetX, y: loupeOffsetY)
                .zIndex(10)

            // 3. Compact Mode & Gesture Hint Capsule docked cleanly in the bank-bar slot (zero overlap)
            gradientBloomFooterPill(mode: mode, dark: dark)
                .offset(y: max(footerOffsetY, Self.bloomRadius + 16))
                .zIndex(5)
        }
        .position(bloomCenter)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func gradientModeGuides(mode: KidneyGradientMode, wells: [PositionedWell]) -> some View {
        switch mode {
        case .spectrum:
            ZStack {
                // Subtle central watery core ring
                Circle()
                    .strokeBorder(Color.black.opacity(0.14), style: StrokeStyle(lineWidth: 0.8, dash: [2.5, 2.5]))
                    .frame(width: 24, height: 24)

                // Mid-ring full-chroma reference circle
                Circle()
                    .strokeBorder(Color.white.opacity(0.32), lineWidth: 0.7)
                    .frame(width: Self.bloomDiameter * 0.56, height: Self.bloomDiameter * 0.56)

                // Pigment anchor dots at their exact positions on the Spectrum ring
                ForEach(wells) { well in
                    if case .purePigment(let meta) = well.kind,
                       let angle = KidneyGradientSampler.spectrumAngle(forSlot: meta.id) {
                        let rr = Self.bloomRadius - 8
                        Circle()
                            .fill(meta.swatchColor)
                            .frame(width: 6.5, height: 6.5)
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.90), lineWidth: 1.0))
                            .shadow(color: Color.black.opacity(0.30), radius: 1.5)
                            .offset(x: CGFloat(cos(angle)) * rr, y: CGFloat(sin(angle)) * rr)
                    }
                }
            }

        case .harmony:
            ZStack {
                Circle()
                    .strokeBorder(Color.black.opacity(0.14), style: StrokeStyle(lineWidth: 0.8, dash: [2.5, 2.5]))
                    .frame(width: 24, height: 24)

                ForEach(wells) { well in
                    if well.harmonyRecipe != nil {
                        let r = Self.bloomRadius - 10
                        Circle()
                            .fill(well.primaryColor)
                            .frame(width: 8, height: 8)
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.95), lineWidth: 1.2))
                            .shadow(color: Color.black.opacity(0.35), radius: 2)
                            .offset(
                                x: CGFloat(cos(well.angleFromCenter)) * r,
                                y: CGFloat(sin(well.angleFromCenter)) * r
                            )
                    }
                }
            }

        case .tone:
            ZStack {
                // Hairline temperature / value compass axes
                Path { path in
                    let mid = Self.bloomRadius
                    path.move(to: CGPoint(x: 16, y: mid))
                    path.addLine(to: CGPoint(x: Self.bloomDiameter - 16, y: mid))
                    path.move(to: CGPoint(x: mid, y: 16))
                    path.addLine(to: CGPoint(x: mid, y: Self.bloomDiameter - 16))
                }
                .stroke(Color.white.opacity(0.38), style: StrokeStyle(lineWidth: 0.8, dash: [3, 3]))

                // Active origin ring at dead center
                Circle()
                    .strokeBorder(Color.white.opacity(0.82), lineWidth: 1.1)
                    .frame(width: 10, height: 10)

                toneAxisBadge(StudioL10n.string("Claro"))
                    .offset(y: -(Self.bloomRadius - 14))
                toneAxisBadge(StudioL10n.string("Oscuro"))
                    .offset(y: Self.bloomRadius - 14)
                toneAxisBadge(StudioL10n.string("Frío"))
                    .offset(x: -(Self.bloomRadius - 22))
                toneAxisBadge(StudioL10n.string("Cálido"))
                    .offset(x: Self.bloomRadius - 24)
            }
        }
    }

    private func toneAxisBadge(_ title: String) -> some View {
        Text(title)
            .font(LiquidGlassTokens.Typography.captionSemibold)
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule(style: .continuous).fill(Color.black.opacity(0.62)))
    }

    private func floatingGradientLoupe(sample: KidneyGradientSample?, dark: Bool) -> some View {
        let achieved = sample?.achievedColor ?? model.activeDisplayRecipeColor
        let recipeCaption: String = {
            if gradientIsCancelling {
                return StudioL10n.string("Soltar para cancelar")
            }
            guard let sample else { return model.activeRecipeTitle }
            if sample.isCleanWater {
                return StudioL10n.string("Agua limpia")
            }
            let comps = sample.recipe.topComponents
            if comps.count == 1, let meta = model.pigmentMetadata(forSlot: comps[0].slot) {
                return "\(meta.shortDisplayName) (\(meta.code))"
            }
            let formula = comps.prefix(2).compactMap { comp -> String? in
                guard let meta = model.pigmentMetadata(forSlot: comp.slot) else { return nil }
                return "\(meta.code) \(Int((comp.fraction * 100).rounded()))%"
            }.joined(separator: " + ")
            return formula.isEmpty ? StudioL10n.string("Mezcla viva") : formula
        }()

        let waterPct = Int(((sample?.recipe.water ?? model.brushWater) * 100.0).rounded())
        let loadPct = Int(((sample?.recipe.load ?? model.brushLoad) * 100.0).rounded())

        return VStack(spacing: 4) {
            // Split Comparison Droplet: pure achieved Display P3 color over previous active color
            ZStack {
                Circle()
                    .fill(gradientInitialColor)
                    .frame(width: 44, height: 44)

                // Top 70% displays the newly mixed physical color
                Circle()
                    .fill(achieved)
                    .frame(width: 44, height: 44)
                    .mask(
                        VStack(spacing: 0) {
                            Rectangle().frame(height: 31)
                            Color.clear
                        }
                        .frame(width: 44, height: 44)
                    )

                // Crisp divider hairline between new and previous color
                Rectangle()
                    .fill(Color.white.opacity(0.70))
                    .frame(width: 40, height: 0.75)
                    .offset(y: 9)

                // Specular blown-glass droplet sheen
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Color.white.opacity(0.36), Color.clear],
                            center: UnitPoint(x: 0.30, y: 0.24),
                            startRadius: 1,
                            endRadius: 20
                        )
                    )
                    .frame(width: 44, height: 44)

                Circle()
                    .strokeBorder(Color.white.opacity(0.92), lineWidth: 1.8)
                    .frame(width: 44, height: 44)
            }
            .opacity(gradientIsCancelling ? 0.38 : 1.0)
            .shadow(color: Color.black.opacity(dark ? 0.50 : 0.22), radius: 10, y: 4)

            // Crisp high-contrast recipe + water/load telemetry tag (explicit Light/Dark ink)
            let primaryInk = dark ? Color.white.opacity(0.96) : Color.black.opacity(0.88)
            let secondaryInk = dark ? Color.white.opacity(0.70) : Color.black.opacity(0.58)
            let pillFill = dark
                ? Color(.displayP3, red: 0.092, green: 0.104, blue: 0.126, opacity: 0.96)
                : Color.white.opacity(0.96)
            let pillRim = dark ? Color.white.opacity(0.26) : Color.black.opacity(0.14)

            VStack(spacing: 1) {
                Text(recipeCaption)
                    .font(LiquidGlassTokens.Typography.microSemibold)
                    .foregroundStyle(gradientIsCancelling ? secondaryInk : primaryInk)
                    .lineLimit(1)
                    .fixedSize()

                if !gradientIsCancelling {
                    Text(verbatim: "💧 \(waterPct)%  ·  ● \(loadPct)%")
                        .font(LiquidGlassTokens.Typography.monoMicro)
                        .monospacedDigit()
                        .foregroundStyle(secondaryInk)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .fill(pillFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8.5, style: .continuous)
                    .strokeBorder(pillRim, lineWidth: 0.9)
            )
            .shadow(color: Color.black.opacity(dark ? 0.56 : 0.18), radius: 10, y: 4)
        }
    }

    private func gradientBloomFooterPill(mode: KidneyGradientMode, dark: Bool) -> some View {
        let accent = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
        let inactiveInk = dark ? Color.white.opacity(0.76) : Color.black.opacity(0.62)
        let hintInk = dark ? Color.white.opacity(0.72) : Color.black.opacity(0.64)
        let pillFill = dark
            ? Color(.displayP3, red: 0.092, green: 0.104, blue: 0.126, opacity: 0.96)
            : Color.white.opacity(0.96)
        let pillRim = dark ? Color.white.opacity(0.24) : Color.black.opacity(0.14)

        return HStack(spacing: 5.5) {
            ForEach(KidneyGradientMode.allCases) { item in
                let active = item == mode
                Text(item.shortLabel)
                    .font(active ? LiquidGlassTokens.Typography.microSemibold : LiquidGlassTokens.Typography.microMedium)
                    .foregroundStyle(active ? accent : inactiveInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(active ? accent.opacity(dark ? 0.26 : 0.15) : Color.clear)
                    )
            }

            LiquidGlassDivider(.vertical(height: 10))

            Text(StudioL10n.string("Espacio · Rueda"))
                .font(LiquidGlassTokens.Typography.captionMedium)
                .foregroundStyle(hintInk)
                .fixedSize()
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            Capsule(style: .continuous)
                .fill(pillFill)
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(pillRim, lineWidth: 0.9)
        )
        .shadow(color: Color.black.opacity(dark ? 0.50 : 0.16), radius: 9, y: 3)
    }

    // MARK: - Protruding Ergonomic Waist Dock (Water Rinse Droplet + 3 Recent Mix Pearls)

    private func protrudingWaistDock(metrics m: AquaKidneyPaletteLayout.Metrics) -> some View {
        let waterPos = platePoint(Self.waterDropAnchor, metrics: m)
        let recents = Array(model.recentPaletteColors.prefix(Self.recentPearlAnchors.count))
        let compactScale: CGFloat = m.isBreakout ? 1.0 : 0.86

        return ZStack {
            // Crystal Water Rinse Droplet (W)
            AquaWaistWaterDropletButton(
                isCleanWaterActive: model.activeRecipe.isCleanWater,
                diameter: 26 * compactScale
            ) {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                model.rinseBrush()
            }
            .position(waterPos)

            // 3 Pure Display P3 Recent Mix / Starter Wash Crystal Pearls
            ForEach(Array(recents.enumerated()), id: \.element.id) { idx, recent in
                let pt = platePoint(Self.recentPearlAnchors[idx], metrics: m)
                AquaRecentColorPearlButton(
                    recent: recent,
                    swatch: model.paintPreviewColor(for: recent.recipe),
                    diameter: 18 * compactScale,
                    onSelect: {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                        if NSEvent.modifierFlags.contains(.option) {
                            model.blendRecipeIntoActiveRecipe(recent.recipe, ratio: 0.35, addedLabel: recent.title)
                        } else {
                            model.selectRecentPaletteColor(recent)
                        }
                    },
                    onBlendDash: {
                        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                        model.blendRecipeIntoActiveRecipe(recent.recipe, ratio: 0.35, addedLabel: recent.title)
                    }
                )
                .position(pt)
            }
        }
    }

    // MARK: - Negative-Space Corner Glass Action Orbs (`P` Unfold + `+` Save Mix)

    private var unfoldCornerOrbButton: some View {
        let accent = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
        let dark = colorScheme == .dark
        let isFocused = focusedAccessoryControl == .unfoldOrb
        let isHighlighted = isHoveringPlate || isFocused

        return Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            model.togglePalette()
        } label: {
            Image(systemName: "paintpalette")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isHighlighted ? accent : .secondary)
                .frame(width: 26, height: 26)
                .background(
                    Circle().fill(
                        dark
                            ? LiquidGlassTokens.Ramp.slate155.opacity(reduceTransparency ? 0.94 : 0.72)
                            : Color.white.opacity(reduceTransparency ? 0.94 : 0.76)
                    )
                )
                .overlay(
                    Circle().strokeBorder(
                        LiquidGlassTokens.bezelRim(for: colorScheme, accent: accent, isSelected: isFocused),
                        lineWidth: isFocused ? 1.25 : 0.85
                    )
                )
                .shadow(color: Color.black.opacity(dark ? 0.32 : 0.10), radius: 5, y: 2)
                .contentShape(Circle())
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.92))
        .focused($focusedAccessoryControl, equals: .unfoldOrb)
        .help(StudioL10n.string("Desplegar paleta completa y mesa de porcelana (P)"))
        .accessibilityLabel(StudioL10n.string("Desplegar paleta (P)"))
    }

    private var saveMixCornerOrbButton: some View {
        let accent = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
        let dark = colorScheme == .dark
        let disabled = model.activeRecipe.isCleanWater
        let isFocused = focusedAccessoryControl == .saveMixOrb
        let isHighlighted = isHoveringPlate || isFocused

        return Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            _ = model.saveActiveMixture()
        } label: {
            ZStack {
                Circle().fill(
                    dark
                        ? LiquidGlassTokens.Ramp.slate155.opacity(reduceTransparency ? 0.94 : 0.72)
                        : Color.white.opacity(reduceTransparency ? 0.94 : 0.76)
                )

                Image(systemName: "plus")
                    .font(.system(size: 11.5, weight: .bold))
                    .foregroundStyle(disabled ? Color.secondary.opacity(0.45) : (isHighlighted ? accent : Color.secondary))
            }
            .frame(width: 26, height: 26)
            .overlay(
                Circle().strokeBorder(
                    LiquidGlassTokens.bezelRim(for: colorScheme, accent: accent, isSelected: isFocused),
                    lineWidth: isFocused ? 1.25 : 0.85
                )
            )
            .shadow(color: Color.black.opacity(dark ? 0.32 : 0.10), radius: 5, y: 2)
            .contentShape(Circle())
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.92))
        .focused($focusedAccessoryControl, equals: .saveMixOrb)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1.0)
        .help(StudioL10n.string("Guardar la mezcla activa en «Mías»"))
        .accessibilityLabel(StudioL10n.string("Guardar mezcla"))
    }

    // MARK: - Organic Bleeding Translucent Watercolor Washes & Capillary Blooms

    private func watercolorOrganicWashes(wells: [PositionedWell], terraceCenter: CGPoint) -> some View {
        let dark = colorScheme == .dark
        let activeColor = gradientSample?.achievedColor ?? model.activeDisplayRecipeColor
        let hasActivePigment = !(gradientSample?.isCleanWater ?? model.activeRecipe.isCleanWater)

        return ZStack {
            // Static Layers A+B rasterized into one Display P3 offscreen Metal surface so SwiftUI
            // does not re-evaluate 18 organic bezier washes + 2 Gaussian blurs on every hover/ripple frame.
            ZStack {
                // Layer A: Soft gossamer outer watercolor clouds overlapping delicately in the clear center
                Canvas { context, size in
                    guard size.width > 1, size.height > 1 else { return }

                    for well in wells {
                        if case .savedMixture(_, nil) = well.kind { continue }
                        if case .quickSaveAction = well.kind { continue }

                        let recipe = Self.washRecipes[well.index % Self.washRecipes.count]
                        let dx = terraceCenter.x - well.center.x
                        let dy = terraceCenter.y - well.center.y
                        let dist = max(hypot(dx, dy), 1)
                        let vx = well.inwardUnit.dx
                        let vy = well.inwardUnit.dy
                        let px = -vy
                        let py = vx
                        let baseAngle = atan2(vy, vx)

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
                                .init(color: well.primaryColor.opacity(dark ? 0.30 : 0.24), location: 0.0),
                                .init(color: (well.secondarySwirlColor ?? well.highlightColor).opacity(dark ? 0.14 : 0.12), location: 0.54),
                                .init(color: Color.clear, location: 1.0),
                            ]
                        )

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
                                .init(color: well.primaryColor.opacity(dark ? 0.28 : 0.22), location: 0.0),
                                .init(color: well.highlightColor.opacity(dark ? 0.12 : 0.09), location: 0.58),
                                .init(color: Color.clear, location: 1.0),
                            ]
                        )
                    }
                }
                .blur(radius: 3.1)

                // Layer B: Crisp-feathered organic wet watercolor puddles & liquid spill channels
                Canvas { context, size in
                    guard size.width > 1, size.height > 1 else { return }

                    for well in wells {
                        if case .savedMixture(_, nil) = well.kind { continue }
                        if case .quickSaveAction = well.kind { continue }

                        let recipe = Self.washRecipes[well.index % Self.washRecipes.count]
                        let dx = terraceCenter.x - well.center.x
                        let dy = terraceCenter.y - well.center.y
                        let dist = max(hypot(dx, dy), 1)
                        let vx = well.inwardUnit.dx
                        let vy = well.inwardUnit.dy
                        let px = -vy
                        let py = vx
                        let baseAngle = atan2(vy, vx)

                        let neckCenter = CGPoint(
                            x: well.center.x + vx * (dist * (recipe.neckReach * 0.88)) + px * recipe.neckLateral,
                            y: well.center.y + vy * (dist * (recipe.neckReach * 0.88)) + py * recipe.neckLateral
                        )
                        drawOrganicWatercolorBlob(
                            in: context,
                            center: neckCenter,
                            radiusX: dist * 0.165,
                            radiusY: recipe.neckWidth * 0.64,
                            angle: baseAngle + recipe.primaryTiltDeg * 0.85 * .pi / 180.0,
                            phase: recipe.poolPhase,
                            fillStops: [
                                .init(color: well.primaryColor.opacity(dark ? 0.42 : 0.34), location: 0.0),
                                .init(color: well.highlightColor.opacity(dark ? 0.24 : 0.19), location: 0.62),
                                .init(color: well.highlightColor.opacity(0.0), location: 1.0),
                            ],
                            capillaryStrokeColor: well.deepColor.opacity(dark ? 0.13 : 0.09)
                        )

                        let bloomCenter = CGPoint(
                            x: well.center.x + vx * (dist * recipe.primaryReach) + px * (recipe.primaryLateral * 1.25),
                            y: well.center.y + vy * (dist * recipe.primaryReach) + py * (recipe.primaryLateral * 1.25)
                        )
                        drawOrganicWatercolorBlob(
                            in: context,
                            center: bloomCenter,
                            radiusX: recipe.primarySize.width * 0.52,
                            radiusY: recipe.primarySize.height * 0.54,
                            angle: baseAngle + recipe.primaryTiltDeg * 1.35 * .pi / 180.0,
                            phase: recipe.poolPhase + 1.4,
                            fillStops: [
                                .init(color: (well.secondarySwirlColor ?? well.highlightColor).opacity(dark ? 0.28 : 0.22), location: 0.0),
                                .init(color: well.primaryColor.opacity(dark ? 0.22 : 0.18), location: 0.58),
                                .init(color: well.primaryColor.opacity(0.0), location: 1.0),
                            ],
                            capillaryStrokeColor: well.primaryColor.opacity(dark ? 0.13 : 0.09)
                        )
                    }
                }
                .blur(radius: 1.95)
            }
            .drawingGroup(opaque: false, colorMode: .extendedLinear)

            // Layer C: Subtle living active-recipe watercolor shimmer blooming around the central mixing basin
            if hasActivePigment {
                ZStack {
                    Ellipse()
                        .fill(
                            RadialGradient(
                                colors: [
                                    activeColor.opacity(dark ? 0.26 : 0.18),
                                    activeColor.opacity(dark ? 0.10 : 0.07),
                                    Color.clear,
                                ],
                                center: .center,
                                startRadius: 6,
                                endRadius: 42
                            )
                        )
                        .frame(width: 84, height: 64)
                        .rotationEffect(.degrees(-18))
                        .position(x: terraceCenter.x - 4, y: terraceCenter.y - 2)

                    Ellipse()
                        .fill(
                            RadialGradient(
                                colors: [
                                    activeColor.opacity(dark ? 0.18 : 0.13),
                                    Color.clear,
                                ],
                                center: .center,
                                startRadius: 4,
                                endRadius: 34
                            )
                        )
                        .frame(width: 68, height: 48)
                        .rotationEffect(.degrees(24))
                        .position(x: terraceCenter.x + 6, y: terraceCenter.y + 5)
                }
                .blur(radius: 4.0)
                .animation(
                    reduceMotion ? nil : .easeInOut(duration: 0.28),
                    value: model.activeRecipe
                )
            }

            // Layer D: Live wet selection ripple flowing inward from tapped well into central terrace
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
    fileprivate static func drawOrganicWatercolorBlob(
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
        Self.drawOrganicWatercolorBlob(
            in: context,
            center: center,
            radiusX: radiusX,
            radiusY: radiusY,
            angle: angle,
            phase: phase,
            fillStops: fillStops,
            capillaryStrokeColor: capillaryStrokeColor
        )
    }

    private static func organicPuddlePath(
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

    private func sculptedCrystalBevels(mirrored: Bool) -> some View {
        let shape = ArtistKidneyPaletteShape(mirrored: mirrored)
        let midWallShape = ArtistKidneyPaletteShape(insetAmount: 1.9, mirrored: mirrored)
        let innerWallShape = ArtistKidneyPaletteShape(insetAmount: 4.9, mirrored: mirrored)
        let dark = colorScheme == .dark
        let startPt: UnitPoint = mirrored ? .topTrailing : .topLeading
        let endPt: UnitPoint = mirrored ? .bottomLeading : .bottomTrailing

        return ZStack {
            // 1. Thick translucent optical glass rim body
            shape
                .inset(by: 0.9)
                .strokeBorder(
                    LinearGradient(
                        colors: dark
                            ? [
                                Color.white.opacity(0.32),
                                LiquidGlassTokens.Ramp.cerulean775b.opacity(0.28),
                                LiquidGlassTokens.Ramp.slate340.opacity(0.20),
                                LiquidGlassTokens.Ramp.cerulean820a.opacity(0.34),
                            ]
                            : [
                                Color.white.opacity(0.78),
                                LiquidGlassTokens.Ramp.slate770.opacity(0.40),
                                LiquidGlassTokens.Ramp.slate510.opacity(0.26),
                                LiquidGlassTokens.Ramp.slate840.opacity(0.54),
                            ],
                        startPoint: startPt,
                        endPoint: endPt
                    ),
                    lineWidth: 4.8
                )

            // 2. Sculpted inner crystal wall shoulder
            innerWallShape
                .strokeBorder(
                    LinearGradient(
                        colors: dark
                            ? [
                                Color.white.opacity(0.40),
                                Color.white.opacity(0.10),
                                Color.black.opacity(0.32),
                                LiquidGlassTokens.Ramp.cerulean840.opacity(0.44),
                            ]
                            : [
                                LiquidGlassTokens.Ramp.slate450.opacity(0.34),
                                Color.white.opacity(0.60),
                                LiquidGlassTokens.Ramp.slate430.opacity(0.24),
                                Color.white.opacity(0.94),
                            ],
                        startPoint: startPt,
                        endPoint: endPt
                    ),
                    lineWidth: 1.05
                )

            // 3. Gleaming internal refraction rim
            midWallShape
                .strokeBorder(
                    LinearGradient(
                        colors: dark
                            ? [
                                Color.white.opacity(0.66),
                                LiquidGlassTokens.Ramp.cerulean770a.opacity(0.46),
                                Color.white.opacity(0.14),
                                LiquidGlassTokens.Ramp.cerulean830.opacity(0.50),
                            ]
                            : [
                                Color.white.opacity(0.99),
                                LiquidGlassTokens.Ramp.cerulean790a.opacity(0.54),
                                LiquidGlassTokens.Ramp.slate480.opacity(0.30),
                                Color.white.opacity(0.96),
                            ],
                        startPoint: startPt,
                        endPoint: endPt
                    ),
                    lineWidth: 1.25
                )

            // 4. Razor-sharp outer crystal contour
            shape
                .strokeBorder(
                    LinearGradient(
                        colors: dark
                            ? [
                                Color.white.opacity(increaseContrast ? 0.86 : 0.72),
                                LiquidGlassTokens.Ramp.cerulean830a.opacity(0.48),
                                Color.white.opacity(0.24),
                                LiquidGlassTokens.Ramp.slate860b.opacity(0.56),
                            ]
                            : [
                                LiquidGlassTokens.Ramp.slate580.opacity(increaseContrast ? 0.68 : 0.46),
                                LiquidGlassTokens.Ramp.slate400.opacity(increaseContrast ? 0.72 : 0.50),
                                LiquidGlassTokens.Ramp.slate430.opacity(increaseContrast ? 0.66 : 0.45),
                                LiquidGlassTokens.Ramp.slate650.opacity(increaseContrast ? 0.68 : 0.48),
                            ],
                        startPoint: startPt,
                        endPoint: endPt
                    ),
                    lineWidth: increaseContrast ? 2.0 : 1.55
                )

            // 5. Specular skylight ribbon, waist glint & lower caustic bounce
            Canvas { context, size in
                let w = size.width
                let h = size.height
                guard w > 1, h > 1 else { return }

                func cPt(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
                    CGPoint(x: (mirrored ? (1.0 - nx) : nx) * w, y: ny * h)
                }

                var upperRibbon = Path()
                upperRibbon.move(to: cPt(0.080, 0.335))
                upperRibbon.addCurve(
                    to: cPt(0.455, 0.048),
                    control1: cPt(0.068, 0.145),
                    control2: cPt(0.225, 0.050)
                )

                context.stroke(
                    upperRibbon,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color.white.opacity(0.0),
                            Color.white.opacity(dark ? 0.28 : 0.60),
                            Color.white.opacity(dark ? 0.20 : 0.44),
                            Color.white.opacity(0.0),
                        ]),
                        startPoint: cPt(0.08, 0.34),
                        endPoint: cPt(0.46, 0.05)
                    ),
                    style: StrokeStyle(lineWidth: 4.4, lineCap: .round)
                )

                context.stroke(
                    upperRibbon,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color.white.opacity(0.0),
                            Color.white.opacity(dark ? 0.76 : 0.98),
                            Color.white.opacity(dark ? 0.50 : 0.86),
                            Color.white.opacity(0.0),
                        ]),
                        startPoint: cPt(0.08, 0.34),
                        endPoint: cPt(0.46, 0.05)
                    ),
                    style: StrokeStyle(lineWidth: 1.45, lineCap: .round)
                )

                var waistGlint = Path()
                waistGlint.move(to: cPt(0.190, 0.785))
                waistGlint.addCurve(
                    to: cPt(0.242, 0.545),
                    control1: cPt(0.172, 0.695),
                    control2: cPt(0.240, 0.630)
                )
                context.stroke(
                    waistGlint,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color.white.opacity(0.0),
                            Color.white.opacity(dark ? 0.64 : 0.92),
                            Color.white.opacity(0.0),
                        ]),
                        startPoint: cPt(0.19, 0.79),
                        endPoint: cPt(0.24, 0.54)
                    ),
                    style: StrokeStyle(lineWidth: 1.55, lineCap: .round)
                )

                var lowerArc = Path()
                lowerArc.move(to: cPt(0.64, 0.922))
                lowerArc.addQuadCurve(
                    to: cPt(0.922, 0.63),
                    control: cPt(0.855, 0.862)
                )
                context.stroke(
                    lowerArc,
                    with: .linearGradient(
                        Gradient(colors: [
                            Color.white.opacity(0.0),
                            (dark ? LiquidGlassTokens.aquaCeruleanLight : Color.white).opacity(dark ? 0.44 : 0.88),
                            Color.white.opacity(0.0),
                        ]),
                        startPoint: cPt(0.64, 0.92),
                        endPoint: cPt(0.92, 0.63)
                    ),
                    style: StrokeStyle(lineWidth: 1.45, lineCap: .round)
                )
            }
            .clipShape(shape.inset(by: 1.6))
        }
    }

    // MARK: - Concave Carved Clear-Glass Dish (Pure Pigment, Swirled Curated Mix, Saved Slot, or Quick Save)

    private func concaveWellButton(well: PositionedWell, metrics m: AquaKidneyPaletteLayout.Metrics) -> some View {
        let selected = isWellSelected(well)

        return AquaConcaveWellButton(
            well: well,
            recipe: Self.washRecipes[well.index % Self.washRecipes.count],
            wellSize: m.wellDiameter,
            bowlSize: m.bowlDiameter,
            isSelected: selected,
            isCleanWater: model.activeRecipe.isCleanWater,
            onPrimaryAction: {
                handleWellPrimaryTap(well)
            },
            onBlendDashAction: {
                handleWellBlendDash(well)
            },
            onDepositToTray: {
                if case .purePigment(let pigment) = well.kind {
                    model.depositPigmentOnTray(slot: pigment.id)
                }
            },
            onOverwriteSaved: { slotIndex in
                _ = model.saveActiveMixture(into: slotIndex)
            },
            onClearSaved: { slotIndex in
                model.clearSavedMixture(at: slotIndex)
            }
        )
    }

    private func handleWellPrimaryTap(_ well: PositionedWell) {
        let optionHeld = NSEvent.modifierFlags.contains(.option)
        switch well.kind {
        case .purePigment(let pigment):
            if optionHeld {
                model.blendPigmentIntoActiveRecipe(slot: pigment.id, ratio: 0.35)
            } else {
                model.selectPigmentWell(slot: pigment.id)
            }
            triggerSelectionRipple(for: well)

        case .curatedMix(let mix, _, _, _):
            if optionHeld {
                model.blendRecipeIntoActiveRecipe(mix.recipe, ratio: 0.35, addedLabel: mix.shortName)
            } else {
                model.selectCuratedMix(mix)
            }
            triggerSelectionRipple(for: well)

        case .savedMixture(let slotIndex, let saved):
            if let saved {
                if optionHeld {
                    let resolved = saved.resolvedRecipe(catalog: model.factoryPigments, customPigments: model.customPigments)
                    model.blendRecipeIntoActiveRecipe(resolved, ratio: 0.35, addedLabel: saved.name)
                } else {
                    _ = model.loadSavedMixture(at: slotIndex)
                }
                triggerSelectionRipple(for: well)
            } else {
                _ = model.saveActiveMixture(into: slotIndex)
            }

        case .quickSaveAction:
            _ = model.saveActiveMixture()
        }
    }

    private func handleWellBlendDash(_ well: PositionedWell) {
        switch well.kind {
        case .purePigment(let pigment):
            model.blendPigmentIntoActiveRecipe(slot: pigment.id, ratio: 0.35)
            triggerSelectionRipple(for: well)
        case .curatedMix(let mix, _, _, _):
            model.blendRecipeIntoActiveRecipe(mix.recipe, ratio: 0.35, addedLabel: mix.shortName)
            triggerSelectionRipple(for: well)
        case .savedMixture(_, let saved):
            if let saved {
                let resolved = saved.resolvedRecipe(catalog: model.factoryPigments, customPigments: model.customPigments)
                model.blendRecipeIntoActiveRecipe(resolved, ratio: 0.35, addedLabel: saved.name)
                triggerSelectionRipple(for: well)
            }
        case .quickSaveAction:
            break
        }
    }

    // MARK: - Delicate Floating Hover Capsule (`• <Active recipe> · <Gradient Mode ▾> · Paleta (P)`)

    private var floatingHoverCapsule: some View {
        let visible = isShowingHoverCapsule
        let accent = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
        let dark = colorScheme == .dark
        let mode = model.selectedKidneyGradientMode

        return HStack(spacing: 6) {
            // Pure untouched Display P3 active pigment dot + title
            HStack(spacing: 5) {
                Circle()
                    .fill(model.activeDisplayRecipeColor)
                    .frame(width: 8.5, height: 8.5)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                dark ? Color.white.opacity(0.38) : Color.black.opacity(0.16),
                                lineWidth: 0.7
                            )
                    )

                Text(model.activeRecipeTitle)
                    .font(LiquidGlassTokens.Typography.captionSemibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            LiquidGlassDivider(.vertical(height: 10))

            // 1-Click Center Gradient Mode switcher (`Espectro` / `Armonía` / `Tono`)
            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                model.selectedKidneyGradientMode = mode.next
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: mode.symbolName)
                        .font(LiquidGlassTokens.Typography.iconMicro)
                    Text(mode.shortLabel)
                        .font(LiquidGlassTokens.Typography.microSemibold)
                        .fixedSize()
                }
                .foregroundStyle(accent)
                .padding(.horizontal, 5.5)
                .padding(.vertical, 2)
                .background(
                    Capsule(style: .continuous)
                        .fill(accent.opacity(dark ? 0.22 : 0.12))
                )
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.94))
            .focused($focusedAccessoryControl, equals: .gradientMode)
            .help(StudioL10n.string("Modo del degradado central: \(mode.label) — Clic para cambiar"))
            .accessibilityLabel(StudioL10n.string("Modo de degradado: \(mode.label)"))
            .accessibilityHint(StudioL10n.string("Pulsa para cambiar el modo del degradado central"))

            LiquidGlassDivider(.vertical(height: 10))

            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                model.togglePalette()
            } label: {
                Text(StudioL10n.string("Paleta (P)"))
                    .font(LiquidGlassTokens.Typography.microMedium)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.94))
            .focused($focusedAccessoryControl, equals: .unfoldPalette)
            .help(StudioL10n.string("Desplegar paleta (P)"))
            .accessibilityLabel(StudioL10n.string("Desplegar paleta (P)"))
        }
        .padding(.horizontal, 9.5)
        .padding(.vertical, 4.5)
        .frame(maxWidth: AquaKidneyPaletteLayout.sidebarWidth - 10)
        .background(
            Capsule(style: .continuous)
                .fill(
                    dark
                        ? LiquidGlassTokens.Ramp.slate155.opacity(reduceTransparency ? 0.96 : 0.84)
                        : Color.white.opacity(reduceTransparency ? 0.96 : 0.86)
                )
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(
                    LiquidGlassTokens.bezelRim(
                        for: colorScheme,
                        accent: accent,
                        isSelected: false,
                        highContrast: increaseContrast
                    ),
                    lineWidth: 0.85
                )
        )
        .shadow(
            color: Color.black.opacity(dark ? 0.38 : 0.12),
            radius: 7,
            y: 2.5
        )
        .contentShape(Capsule(style: .continuous))
        .onHover { hovering in
            updateHoverState { isHoveringCapsule = hovering }
        }
        .opacity(visible ? 1.0 : 0.001)
        .scaleEffect(visible || reduceMotion ? 1.0 : 0.94)
        .allowsHitTesting(!isGradientBloomOpen)
        .animation(reduceMotion ? .none : .easeOut(duration: 0.16), value: visible)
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

    /// The kidney's own wet pool when unfolded: active mixture colour, its recipe and the water jar.
    private func activeMixtureTerrace(metrics m: AquaKidneyPaletteLayout.Metrics) -> some View {
        let isWater = model.activeRecipe.isCleanWater
        let pos = platePoint(CGPoint(x: 0.575, y: 0.50), metrics: m)

        return VStack(spacing: 7) {
            Button {
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
                model.togglePalette()
            } label: {
                VStack(spacing: 6) {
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
        .position(pos)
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
        .focused($focusedAccessoryControl, equals: .deposit)
        .onHover { hovering in
            updateHoverState { isHoveringCapsule = hovering }
        }
        .opacity(visible ? 1.0 : 0.001)
        .allowsHitTesting(!isGradientBloomOpen)
        .help(StudioL10n.string("Deposita una gota fresca de este pigmento directamente en la mesa de mezcla"))
        .accessibilityLabel(StudioL10n.string("Depositar en pocillo"))
    }

    private var hoverControlFill: Color {
        colorScheme == .dark
            ? LiquidGlassTokens.Ramp.slate155.opacity(reduceTransparency ? 0.96 : 0.88)
            : Color.white.opacity(reduceTransparency ? 0.96 : 0.88)
    }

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
        .focused($focusedAccessoryControl, equals: .pin)
        .onHover { hovering in
            updateHoverState { isHoveringCapsule = hovering }
        }
        .opacity(visible ? 1.0 : 0.001)
        .allowsHitTesting(!isGradientBloomOpen)
        .help(StudioL10n.string("Mantener la paleta abierta al tocar el soporte"))
        .accessibilityLabel(pinned ? StudioL10n.string("Desfijar paleta") : StudioL10n.string("Fijar paleta"))
        .accessibilityAddTraits(pinned ? .isSelected : [])
    }

    // MARK: - Helpers

    private func triggerSelectionRipple(for well: PositionedWell) {
        guard !reduceMotion else {
            rippleVisible = false
            rippleProgress = 0
            return
        }
        let generation = rippleGeneration &+ 1
        rippleGeneration = generation

        ripplePigmentColor = well.primaryColor
        ripplePigmentHighlight = well.highlightColor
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
}

// MARK: - Hit Shape Helper (Restricts Transparent Corner Hit-Testing so Canvas Receives Clicks Outside Kidney)

fileprivate struct KidneyPlateHitShape: Shape {
    let mirrored: Bool
    let plateWidth: CGFloat
    let plateHeight: CGFloat
    let outerEdgeMargin: CGFloat
    let onRight: Bool

    func path(in rect: CGRect) -> Path {
        let plateRect = CGRect(
            x: onRight ? rect.minX : rect.minX + outerEdgeMargin,
            y: rect.minY,
            width: plateWidth,
            height: plateHeight
        )
        var combined = ArtistKidneyPaletteShape(mirrored: mirrored).path(in: plateRect)
        // Include the two discreet negative-space corner action orbs
        let cornerSize: CGFloat = 34
        let cornerX = onRight ? (plateRect.maxX - cornerSize) : plateRect.minX
        combined.addEllipse(in: CGRect(x: cornerX, y: plateRect.minY, width: cornerSize, height: cornerSize))
        combined.addEllipse(in: CGRect(x: cornerX, y: plateRect.maxY - cornerSize, width: cornerSize, height: cornerSize))
        return combined
    }
}

private extension View {
    @ViewBuilder
    func optionalPaletteTravel(id: Int?, in namespace: Namespace.ID?) -> some View {
        if let id, let namespace {
            self.paletteTravel(id: id, in: namespace)
        } else {
            self
        }
    }
}

// MARK: - Native AppKit Center Press-Hold-Drag Gesture Capture

/// Zero-lag native AppKit mouse capture overlay for the central mixing terrace:
/// - Quick click (`< 145 ms` & `< 3.5 pt` travel) -> `onQuickTap()` (unfolds full porcelain palette)
/// - Hold `>= 145 ms` OR drag `>= 3.5 pt` -> blooms live Chromatic Gradient Disc and tracks 120 Hz drag
/// - Scroll wheel while dragging -> adjusts water dilution / luminosity smoothly
/// - Spacebar or right-click while dragging -> cycles gradient mode (`Espectro` -> `Armonía` -> `Tono`)
/// - `Esc` while dragging -> cancels cleanly without altering active color
fileprivate struct CenterGradientPressCaptureView: NSViewRepresentable {
    let onHoverChanged: @MainActor (Bool) -> Void
    let onPressChanged: @MainActor (Bool) -> Void
    let onQuickTap: @MainActor () -> Void
    let onBloomBegin: @MainActor (CGPoint) -> Void
    let onBloomDrag: @MainActor (CGPoint) -> Void
    let onBloomScrollDilution: @MainActor (Double) -> Void
    let onBloomCycleMode: @MainActor () -> Void
    let onBloomEnd: @MainActor (Bool) -> Void

    @MainActor
    final class CaptureNSView: NSView {
        var onHoverChanged: (@MainActor (Bool) -> Void)?
        var onPressChanged: (@MainActor (Bool) -> Void)?
        var onQuickTap: (@MainActor () -> Void)?
        var onBloomBegin: (@MainActor (CGPoint) -> Void)?
        var onBloomDrag: (@MainActor (CGPoint) -> Void)?
        var onBloomScrollDilution: (@MainActor (Double) -> Void)?
        var onBloomCycleMode: (@MainActor () -> Void)?
        var onBloomEnd: (@MainActor (Bool) -> Void)?

        private var trackingArea: NSTrackingArea?
        private var isTrackingPress = false
        private var bloomActive = false
        private var pressDownCenterOffset: CGPoint = .zero
        private var pressDownLocation: CGPoint = .zero
        private nonisolated(unsafe) var holdTimer: DispatchWorkItem?
        private nonisolated(unsafe) var keyEventMonitor: Any?

        override var isFlipped: Bool { true }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil {
                cleanupHoldAndMonitor()
            }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = trackingArea {
                removeTrackingArea(existing)
            }
            let area = NSTrackingArea(
                rect: .zero,
                options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self,
                userInfo: nil
            )
            addTrackingArea(area)
            trackingArea = area
        }

        private func centerOffset(for event: NSEvent) -> CGPoint {
            let local = convert(event.locationInWindow, from: nil)
            return CGPoint(x: local.x - bounds.midX, y: local.y - bounds.midY)
        }

        override func mouseEntered(with event: NSEvent) {
            onHoverChanged?(true)
        }

        override func mouseExited(with event: NSEvent) {
            if !isTrackingPress {
                onHoverChanged?(false)
            }
        }

        override func mouseDown(with event: NSEvent) {
            cleanupHoldAndMonitor()
            isTrackingPress = true
            bloomActive = false
            pressDownLocation = convert(event.locationInWindow, from: nil)
            pressDownCenterOffset = centerOffset(for: event)
            onPressChanged?(true)
            installDragKeyMonitor()

            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.isTrackingPress, !self.bloomActive else { return }
                    self.bloomActive = true
                    self.onBloomBegin?(self.pressDownCenterOffset)
                }
            }
            holdTimer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(145), execute: work)
        }

        override func mouseDragged(with event: NSEvent) {
            guard isTrackingPress else { return }
            let local = convert(event.locationInWindow, from: nil)
            let offset = centerOffset(for: event)

            if !bloomActive {
                let travel = hypot(local.x - pressDownLocation.x, local.y - pressDownLocation.y)
                if travel >= 3.5 {
                    holdTimer?.cancel()
                    holdTimer = nil
                    bloomActive = true
                    onBloomBegin?(offset)
                    return
                }
            } else {
                onBloomDrag?(offset)
            }
        }

        override func mouseUp(with event: NSEvent) {
            guard isTrackingPress else { return }
            let wasBloom = bloomActive
            cleanupHoldAndMonitor()
            isTrackingPress = false
            bloomActive = false
            onPressChanged?(false)

            if wasBloom {
                onBloomEnd?(false)
            } else {
                onQuickTap?()
            }
        }

        override func rightMouseDown(with event: NSEvent) {
            if isTrackingPress && bloomActive {
                onBloomCycleMode?()
                return
            }
            super.rightMouseDown(with: event)
        }

        override func scrollWheel(with event: NSEvent) {
            if isTrackingPress && bloomActive {
                let rawDelta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.004 : event.scrollingDeltaY * 0.03
                onBloomScrollDilution?(Double(rawDelta))
                return
            }
            super.scrollWheel(with: event)
        }

        private func installDragKeyMonitor() {
            guard keyEventMonitor == nil else { return }
            keyEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { [weak self] event in
                guard let self else { return event }
                let eventType = event.type
                let keyCode = event.keyCode
                let scrollDeltaY = event.type == .scrollWheel
                    ? (event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.004 : event.scrollingDeltaY * 0.03)
                    : 0.0
                let consumed: Bool = MainActor.assumeIsolated {
                    guard self.isTrackingPress else { return false }
                    if eventType == .scrollWheel && self.bloomActive {
                        self.onBloomScrollDilution?(Double(scrollDeltaY))
                        return true
                    }
                    if eventType == .keyDown {
                        if keyCode == 53 { // Escape cancels cleanly
                            let wasBloom = self.bloomActive
                            self.cleanupHoldAndMonitor()
                            self.isTrackingPress = false
                            self.bloomActive = false
                            self.onPressChanged?(false)
                            if wasBloom {
                                self.onBloomEnd?(true)
                            }
                            return true
                        }
                        if keyCode == 49 && self.bloomActive { // Space cycles gradient mode
                            self.onBloomCycleMode?()
                            return true
                        }
                    }
                    return false
                }
                return consumed ? nil : event
            }
        }

        private func cleanupHoldAndMonitor() {
            holdTimer?.cancel()
            holdTimer = nil
            if let monitor = keyEventMonitor {
                NSEvent.removeMonitor(monitor)
                keyEventMonitor = nil
            }
        }

        deinit {
            holdTimer?.cancel()
            if let monitor = keyEventMonitor {
                NSEvent.removeMonitor(monitor)
            }
        }
    }

    func makeNSView(context: Context) -> CaptureNSView {
        let view = CaptureNSView(frame: .zero)
        syncCallbacks(on: view)
        return view
    }

    func updateNSView(_ nsView: CaptureNSView, context: Context) {
        syncCallbacks(on: nsView)
    }

    private func syncCallbacks(on view: CaptureNSView) {
        view.onHoverChanged = onHoverChanged
        view.onPressChanged = onPressChanged
        view.onQuickTap = onQuickTap
        view.onBloomBegin = onBloomBegin
        view.onBloomDrag = onBloomDrag
        view.onBloomScrollDilution = onBloomScrollDilution
        view.onBloomCycleMode = onBloomCycleMode
        view.onBloomEnd = onBloomEnd
    }
}

// MARK: - Protruding Waist Crystal Water Drop & Recent Color Pearls

fileprivate struct AquaWaistWaterDropletButton: View {
    let isCleanWaterActive: Bool
    let diameter: CGFloat
    let action: () -> Void

    fileprivate var _isHovered = SwiftUI.State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let dark = colorScheme == .dark
        let waterColor = LiquidGlassTokens.color(.wet, for: colorScheme, contrast: colorSchemeContrast)

        Button {
            action()
        } label: {
            ZStack {
                if isCleanWaterActive {
                    Circle()
                        .fill(waterColor.opacity(dark ? 0.42 : 0.28))
                        .frame(width: diameter + 7, height: diameter + 7)
                        .blur(radius: 3.5)
                }

                Circle()
                    .fill(
                        RadialGradient(
                            colors: dark
                                ? [
                                    Color.white.opacity(0.65),
                                    LiquidGlassTokens.aquaCeruleanLight.opacity(isCleanWaterActive ? 0.65 : 0.36),
                                    LiquidGlassTokens.aquaCeruleanDeep.opacity(isCleanWaterActive ? 0.56 : 0.24),
                                ]
                                : [
                                    Color.white.opacity(0.95),
                                    LiquidGlassTokens.aquaCeruleanLight.opacity(isCleanWaterActive ? 0.72 : 0.42),
                                    LiquidGlassTokens.aquaCeruleanDeep.opacity(isCleanWaterActive ? 0.46 : 0.22),
                                ],
                            center: UnitPoint(x: 0.32, y: 0.28),
                            startRadius: 1,
                            endRadius: diameter * 0.62
                        )
                    )
                    .frame(width: diameter, height: diameter)
                    .overlay(
                        Circle()
                            .strokeBorder(
                                isCleanWaterActive
                                    ? waterColor.opacity(0.92)
                                    : Color.white.opacity(dark ? 0.52 : 0.90),
                                lineWidth: isCleanWaterActive ? 1.5 : 1.0
                            )
                    )

                Image(systemName: "drop.fill")
                    .font(.system(size: diameter * 0.40, weight: .semibold))
                    .foregroundStyle(isCleanWaterActive ? waterColor : waterColor.opacity(dark ? 0.90 : 0.80))
            }
            .frame(width: diameter + 6, height: diameter + 6)
            .contentShape(Circle())
            .scaleEffect(reduceMotion ? 1.0 : (isHovered ? 1.10 : 1.0))
            .animation(reduceMotion ? nil : LiquidGlassMotion.pressSpring, value: isHovered)
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.90))
        .onHover { hovering in
            if isHovered != hovering { isHovered = hovering }
        }
        .help(StudioL10n.string("Enjuagar pincel en agua limpia (W)"))
        .accessibilityLabel(StudioL10n.string("Enjuagar pincel"))
        .accessibilityAddTraits(isCleanWaterActive ? .isSelected : [])
    }
}

fileprivate struct AquaRecentColorPearlButton: View {
    let recent: RecentPaletteColor
    /// Engine-evaluated color of `recent.recipe` (what the brush will paint).
    let swatch: Color
    let diameter: CGFloat
    let onSelect: () -> Void
    let onBlendDash: () -> Void

    fileprivate var _isHovered = SwiftUI.State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let dark = colorScheme == .dark

        Button {
            onSelect()
        } label: {
            ZStack {
                Circle()
                    .fill(swatch)
                    .frame(width: diameter, height: diameter)
                    .overlay(
                        Circle()
                            .fill(
                                RadialGradient(
                                    colors: [Color.white.opacity(0.44), Color.clear],
                                    center: UnitPoint(x: 0.30, y: 0.25),
                                    startRadius: 0.5,
                                    endRadius: diameter * 0.45
                                )
                            )
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                Color.white.opacity(dark ? (isHovered ? 0.88 : 0.46) : (isHovered ? 0.98 : 0.82)),
                                lineWidth: isHovered ? 1.4 : 0.95
                            )
                    )
                    .shadow(
                        color: swatch.opacity(dark ? 0.48 : 0.28),
                        radius: isHovered ? 4.5 : 2.5,
                        y: 1
                    )
            }
            .frame(width: diameter + 6, height: diameter + 6)
            .contentShape(Circle())
            .scaleEffect(reduceMotion ? 1.0 : (isHovered ? 1.15 : 1.0))
            .animation(reduceMotion ? nil : LiquidGlassMotion.pressSpring, value: isHovered)
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.90))
        .onHover { hovering in
            if isHovered != hovering { isHovered = hovering }
        }
        .contextMenu {
            Button(StudioL10n.string("Cargar mezcla")) { onSelect() }
            Button(StudioL10n.string("Mezclar toque (+35%)")) { onBlendDash() }
        }
        .help(StudioL10n.string("\(recent.title) — Clic para recuperar · ⌥+clic para mezclar toque"))
        .accessibilityLabel(StudioL10n.string("Tono reciente: \(recent.title)"))
    }
}

// MARK: - Concave Carved Clear-Glass Well (Supports Pure Pigment, Swirled Curated Mix & Saved Slots)

fileprivate struct AquaConcaveWellButton: View {
    let well: AquaKidneyPaletteView.PositionedWell
    let recipe: AquaKidneyPaletteView.OrganicWashRecipe
    let wellSize: CGFloat
    let bowlSize: CGFloat
    let isSelected: Bool
    let isCleanWater: Bool
    let onPrimaryAction: () -> Void
    let onBlendDashAction: () -> Void
    let onDepositToTray: () -> Void
    let onOverwriteSaved: (Int) -> Void
    let onClearSaved: (Int) -> Void

    fileprivate var _isHovered = SwiftUI.State<Bool>(initialValue: false)
    private var isHovered: Bool {
        get { _isHovered.wrappedValue }
        nonmutating set { _isHovered.wrappedValue = newValue }
    }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isEmptySavedSlot: Bool {
        if case .savedMixture(_, nil) = well.kind { return true }
        return false
    }

    private var isQuickSaveAction: Bool {
        if case .quickSaveAction = well.kind { return true }
        return false
    }

    var body: some View {
        let dark = colorScheme == .dark
        let accent = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
        let inwardAngle = atan2(well.inwardUnit.dy, well.inwardUnit.dx)

        Button {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            onPrimaryAction()
        } label: {
            ZStack {
                if isSelected {
                    Circle()
                        .fill(well.primaryColor.opacity(dark ? 0.44 : 0.24))
                        .frame(width: bowlSize + 9, height: bowlSize + 9)
                        .blur(radius: 4.5)

                    Circle()
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(dark ? 0.88 : 0.98),
                                    well.highlightColor.opacity(dark ? 0.74 : 0.58),
                                    Color.white.opacity(dark ? 0.66 : 0.92),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: 1.3
                        )
                        .frame(width: bowlSize + 3.2, height: bowlSize + 3.2)
                        .shadow(
                            color: well.highlightColor.opacity(dark ? 0.40 : 0.24),
                            radius: 3.0,
                            y: 0.4
                        )
                }

                // Carved crystal dish housing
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

                if isEmptySavedSlot {
                    // Empty recessed crystal dish waiting for a saved mix
                    Circle()
                        .strokeBorder(
                            dark ? Color.white.opacity(isHovered ? 0.55 : 0.28) : Color.primary.opacity(isHovered ? 0.34 : 0.16),
                            style: StrokeStyle(lineWidth: 0.95, dash: [2.4, 2.4])
                        )
                        .frame(width: wellSize - 3, height: wellSize - 3)

                    Image(systemName: "plus")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(isHovered ? accent : .secondary)
                } else if isQuickSaveAction {
                    // Dedicated Quick-Save (+) action dish in `Mías`
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    accent.opacity(dark ? 0.30 : 0.18),
                                    accent.opacity(dark ? 0.10 : 0.06),
                                ],
                                center: .center,
                                startRadius: 1,
                                endRadius: wellSize * 0.55
                            )
                        )
                        .frame(width: wellSize, height: wellSize)

                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isCleanWater ? Color.secondary.opacity(0.45) : accent)
                } else {
                    // Pure Display P3 wet watercolor pool (single pigment OR swirled two-pigment curated mix!)
                    Canvas { context, size in
                        let rect = CGRect(origin: .zero, size: size)
                        let center = CGPoint(x: rect.midX, y: rect.midY)
                        let r = min(size.width, size.height) * 0.5
                        let dishPath = Path(ellipseIn: rect)

                        var clipped = context
                        clipped.clip(to: dishPath)

                        clipped.fill(
                            dishPath,
                            with: .radialGradient(
                                Gradient(stops: [
                                    .init(color: well.primaryColor.opacity(dark ? 0.58 : 0.44), location: 0.0),
                                    .init(color: well.highlightColor.opacity(dark ? 0.44 : 0.34), location: 0.62),
                                    .init(color: well.primaryColor.opacity(dark ? 0.64 : 0.50), location: 0.90),
                                    .init(color: well.deepColor.opacity(dark ? 0.48 : 0.36), location: 1.0),
                                ]),
                                center: CGPoint(
                                    x: center.x + well.inwardUnit.dx * (r * 0.10),
                                    y: center.y + well.inwardUnit.dy * (r * 0.10)
                                ),
                                startRadius: 0.5,
                                endRadius: r * 1.02
                            )
                        )

                        let poolCenter = CGPoint(
                            x: center.x + well.inwardUnit.dx * (r * 0.14),
                            y: center.y + well.inwardUnit.dy * (r * 0.14)
                        )
                        AquaKidneyPaletteView.drawOrganicWatercolorBlob(
                            in: clipped,
                            center: poolCenter,
                            radiusX: r * 0.72,
                            radiusY: r * 0.62,
                            angle: inwardAngle,
                            phase: recipe.poolPhase,
                            fillStops: [
                                .init(color: well.primaryColor.opacity(0.92), location: 0.0),
                                .init(color: well.deepColor.opacity(0.95), location: 0.68),
                                .init(color: well.deepColor.opacity(0.84), location: 0.92),
                                .init(color: well.primaryColor.opacity(0.36), location: 1.0),
                            ],
                            capillaryStrokeColor: well.deepColor.opacity(0.54)
                        )

                        // For curated simple mixes, draw a delicate secondary pigment swirl mingling inside the dish!
                        if case .curatedMix(_, let pCol, let sCol, _) = well.kind {
                            let swirlA = CGPoint(
                                x: center.x - well.inwardUnit.dy * (r * 0.24),
                                y: center.y + well.inwardUnit.dx * (r * 0.24)
                            )
                            AquaKidneyPaletteView.drawOrganicWatercolorBlob(
                                in: clipped,
                                center: swirlA,
                                radiusX: r * 0.44,
                                radiusY: r * 0.34,
                                angle: inwardAngle + 0.8,
                                phase: recipe.poolPhase + 1.2,
                                fillStops: [
                                    .init(color: pCol.opacity(0.76), location: 0.0),
                                    .init(color: pCol.opacity(0.0), location: 1.0),
                                ],
                                capillaryStrokeColor: nil
                            )

                            let swirlB = CGPoint(
                                x: center.x + well.inwardUnit.dy * (r * 0.26),
                                y: center.y - well.inwardUnit.dx * (r * 0.26)
                            )
                            AquaKidneyPaletteView.drawOrganicWatercolorBlob(
                                in: clipped,
                                center: swirlB,
                                radiusX: r * 0.42,
                                radiusY: r * 0.32,
                                angle: inwardAngle - 0.7,
                                phase: recipe.poolPhase + 2.8,
                                fillStops: [
                                    .init(color: sCol.opacity(0.72), location: 0.0),
                                    .init(color: sCol.opacity(0.0), location: 1.0),
                                ],
                                capillaryStrokeColor: nil
                            )
                        } else {
                            let heartCenter = CGPoint(
                                x: center.x + well.inwardUnit.dx * (r * 0.06) - well.inwardUnit.dy * (r * 0.06),
                                y: center.y + well.inwardUnit.dy * (r * 0.06) + well.inwardUnit.dx * (r * 0.06)
                            )
                            AquaKidneyPaletteView.drawOrganicWatercolorBlob(
                                in: clipped,
                                center: heartCenter,
                                radiusX: r * 0.46,
                                radiusY: r * 0.38,
                                angle: inwardAngle + 0.55,
                                phase: recipe.poolPhase + 2.1,
                                fillStops: [
                                    .init(color: well.deepColor.opacity(0.94), location: 0.0),
                                    .init(color: well.primaryColor.opacity(0.72), location: 0.72),
                                    .init(color: Color.clear, location: 1.0),
                                ],
                                capillaryStrokeColor: nil
                            )
                        }

                        clipped.fill(
                            dishPath,
                            with: .radialGradient(
                                Gradient(stops: [
                                    .init(color: well.highlightColor.opacity(dark ? 0.66 : 0.72), location: 0.0),
                                    .init(color: well.highlightColor.opacity(0.18), location: 0.52),
                                    .init(color: Color.clear, location: 1.0),
                                ]),
                                center: CGPoint(x: size.width * 0.66, y: size.height * 0.67),
                                startRadius: 0.4,
                                endRadius: r * 0.50
                            )
                        )
                    }
                    .frame(width: wellSize, height: wellSize)
                    .blur(radius: 0.42)
                }

                // Crisp carved glass bowl bevel + wet meniscus catchlight arc
                Canvas { context, size in
                    let rect = CGRect(origin: .zero, size: size)
                    let outerInset = rect.insetBy(dx: 0.75, dy: 0.75)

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
                        style: StrokeStyle(lineWidth: 1.35)
                    )

                    context.stroke(
                        Path(ellipseIn: rect.insetBy(dx: 2.2, dy: 2.2)),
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
                        style: StrokeStyle(lineWidth: dark ? 1.0 : 0.82)
                    )

                    var meniscusArc = Path()
                    meniscusArc.move(to: CGPoint(x: size.width * 0.22, y: size.height * 0.48))
                    meniscusArc.addQuadCurve(
                        to: CGPoint(x: size.width * 0.50, y: size.height * 0.21),
                        control: CGPoint(x: size.width * 0.24, y: size.height * 0.24)
                    )
                    context.stroke(
                        meniscusArc,
                        with: .color(Color.white.opacity(dark ? 0.90 : 0.84)),
                        style: StrokeStyle(lineWidth: dark ? 1.28 : 1.18, lineCap: .round)
                    )

                    let sparkR: CGFloat = dark ? 0.95 : 0.85
                    let sparkRect = CGRect(
                        x: size.width * 0.59 - sparkR,
                        y: size.height * 0.22 - sparkR,
                        width: sparkR * 2,
                        height: sparkR * 2
                    )
                    context.fill(Path(ellipseIn: sparkRect), with: .color(Color.white.opacity(dark ? 0.92 : 0.88)))
                }
                .frame(width: bowlSize, height: bowlSize)
                .allowsHitTesting(false)

                if isHovered && !isSelected {
                    Circle()
                        .strokeBorder(
                            Color.white.opacity(dark ? 0.42 : 0.88),
                            lineWidth: 0.9
                        )
                        .frame(width: bowlSize + 2.2, height: bowlSize + 2.2)
                        .allowsHitTesting(false)
                }

                // Crisp high-contrast label pill anchored cleanly at the lower lip of each crystal dish
                Text(well.pillLabel)
                    .font(isCuratedOrSavedText ? LiquidGlassTokens.Typography.roundedChip : LiquidGlassTokens.Typography.monoBadge)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.black.opacity(dark ? 0.78 : 0.72))
                    )
                    .offset(y: bowlSize * 0.44)
                    .allowsHitTesting(false)
            }
            .frame(width: bowlSize + 6, height: bowlSize + 6)
            .contentShape(Circle())
            .scaleEffect(
                reduceMotion ? 1.0 : (isSelected ? 1.07 : (isHovered ? 1.05 : 1.0))
            )
            .animation(reduceMotion ? nil : LiquidGlassMotion.pressSpring, value: isSelected)
            .animation(reduceMotion ? nil : LiquidGlassMotion.pressSpring, value: isHovered)
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.93))
        .disabled(isQuickSaveAction && isCleanWater)
        .opacity(isQuickSaveAction && isCleanWater ? 0.48 : 1.0)
        .onHover { hovering in
            if isHovered != hovering { isHovered = hovering }
        }
        .contextMenu {
            wellContextMenu
        }
        .help(well.tooltip)
        .accessibilityLabel(well.accessibilityLabel)
        .accessibilityValue(well.accessibilityValue)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var isCuratedOrSavedText: Bool {
        switch well.kind {
        case .curatedMix, .savedMixture, .quickSaveAction: true
        case .purePigment: false
        }
    }

    @ViewBuilder
    private var wellContextMenu: some View {
        switch well.kind {
        case .purePigment:
            Button(StudioL10n.string("Seleccionar pigmento")) {
                onPrimaryAction()
            }
            Button(StudioL10n.string("Mezclar toque (+35%)")) {
                onBlendDashAction()
            }
            Divider()
            Button(StudioL10n.string("Depositar en pocillo")) {
                onDepositToTray()
            }

        case .curatedMix:
            Button(StudioL10n.string("Cargar mezcla")) {
                onPrimaryAction()
            }
            Button(StudioL10n.string("Mezclar toque (+35%)")) {
                onBlendDashAction()
            }

        case .savedMixture(let slotIndex, let saved):
            if saved != nil {
                Button(StudioL10n.string("Cargar mezcla")) {
                    onPrimaryAction()
                }
                Button(StudioL10n.string("Mezclar toque (+35%)")) {
                    onBlendDashAction()
                }
                Button(StudioL10n.string("Sobrescribir con mezcla activa")) {
                    onOverwriteSaved(slotIndex)
                }
                .disabled(isCleanWater)
                Divider()
                Button(StudioL10n.string("Vaciar pocillo"), role: .destructive) {
                    onClearSaved(slotIndex)
                }
            } else {
                Button(StudioL10n.string("Guardar mezcla activa aquí")) {
                    onOverwriteSaved(slotIndex)
                }
                .disabled(isCleanWater)
            }

        case .quickSaveAction:
            Button(StudioL10n.string("Guardar mezcla")) {
                onPrimaryAction()
            }
            .disabled(isCleanWater)
        }
    }
}

// MARK: - Live Inward Translucent Watercolor Selection Shimmer Ripple

fileprivate struct InwardPigmentShimmerRipple: View, Animatable {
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
