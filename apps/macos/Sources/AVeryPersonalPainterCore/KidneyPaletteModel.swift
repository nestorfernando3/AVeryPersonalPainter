import AppKit
import CoreGraphics
import Foundation
import SwiftUI

// MARK: - Kidney Palette Banks & Center Gradient Modes

/// Curated palette banks immediately accessible from the sculpted crystal kidney palette
/// without unfolding the full 689 pt porcelain table.
public enum KidneyPaletteBank: String, CaseIterable, Identifiable, Codable, Sendable {
    case essential
    case studio
    case mixes
    case saved

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .essential: StudioL10n.string("Esencial")
        case .studio: StudioL10n.string("Estudio")
        case .mixes: StudioL10n.string("Mezclas")
        case .saved: StudioL10n.string("Mías")
        }
    }

    public var label: String {
        switch self {
        case .essential: StudioL10n.string("Pigmentos esenciales")
        case .studio: StudioL10n.string("Estudio y tierras")
        case .mixes: StudioL10n.string("Mezclas listas")
        case .saved: StudioL10n.string("Mis mezclas guardadas")
        }
    }

    public var helpText: String {
        switch self {
        case .essential:
            StudioL10n.string("9 pigmentos puros fundamentales en arco cromático")
        case .studio:
            StudioL10n.string("Tierras, sombras, ftalo, blanco opaco y tonos personales")
        case .mixes:
            StudioL10n.string("9 mezclas clásicas de acuarela listas para pintar en un toque")
        case .saved:
            StudioL10n.string("Tus 8 pocillos de mezclas guardadas y guardado rápido")
        }
    }

    /// 9-well chromatic factory pigment slots for the `.essential` bank (warm & cool split primaries + viridian + sienna + violet).
    public static let essentialSlotOrder: [Int] = [
        7,  // PB28 Cobalt Blue
        0,  // PB29 Ultramarine Blue
        6,  // PR177 Alizarin Crimson
        5,  // PR254 Pyrrol Red
        1,  // PY110 Indian Yellow
        3,  // PY3 Lemon Yellow
        9,  // PG18 Viridian Green
        10, // PBr7 Burnt Sienna
        12, // PV23 Dioxazine Violet
    ]

    /// Extended studio bank exposing all remaining factory pigments (Phthalo, Yellow Ochre, Burnt Umber,
    /// Payne's Grey, Titanium White) plus custom slots 14/15 when defined.
    public static let studioSlotOrder: [Int] = [
        8,  // PB15:3 Phthalo Blue
        7,  // PB28 Cobalt Blue
        9,  // PG18 Viridian Green
        4,  // PY43 Yellow Ochre
        10, // PBr7 Burnt Sienna
        2,  // PBr7 Burnt Umber
        11, // PB29+PBk9 Payne's Grey
        13, // PW6 Titanium White
        12, // PV23 Dioxazine Violet (replaced by custom slots 14/15 when defined)
    ]
}

/// Interactive gradient mode displayed when pressing & dragging inside the kidney's central crystal basin.
public enum KidneyGradientMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case spectrum
    case harmony
    case tone

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .spectrum: StudioL10n.string("Espectro")
        case .harmony: StudioL10n.string("Armonía")
        case .tone: StudioL10n.string("Tono")
        }
    }

    public var label: String {
        switch self {
        case .spectrum: StudioL10n.string("Espectro cromático")
        case .harmony: StudioL10n.string("Armonía de paleta")
        case .tone: StudioL10n.string("Temperatura y valor")
        }
    }

    public var symbolName: String {
        switch self {
        case .spectrum: "paintpalette.fill"
        case .harmony: "circle.hexagongrid.fill"
        case .tone: "sun.max.fill"
        }
    }

    public var helpText: String {
        switch self {
        case .spectrum:
            StudioL10n.string("Rueda continua de acuarela: centro aguado, anillo puro y borde profundo")
        case .harmony:
            StudioL10n.string("Degradado sustractivo vivo entre los pigmentos visibles en la paleta")
        case .tone:
            StudioL10n.string("Modula el tono activo: arriba más claro, abajo más profundo, izquierda frío, derecha cálido")
        }
    }

    public var next: KidneyGradientMode {
        switch self {
        case .spectrum: .harmony
        case .harmony: .tone
        case .tone: .spectrum
        }
    }
}

// MARK: - Curated Simple Watercolor Mixes (Real Multi-Pigment Kubelka-Munk Recipes)

/// A curated, classic everyday watercolor mixture expressed strictly as calibrated physical
/// pigment slot proportions + water/load so it granulates, separates, and glazes authentically.
public struct CuratedSimpleMix: Identifiable, Equatable, Sendable {
    public struct Component: Equatable, Sendable {
        public let slot: Int
        public let weight: Float

        public init(slot: Int, weight: Float) {
            self.slot = slot
            self.weight = weight
        }
    }

    public let id: String
    public let shortNameKey: String
    public let fullNameKey: String
    public let noteKey: String
    public let components: [Component]
    public let water: Float
    public let load: Float

    public init(
        id: String,
        shortNameKey: String,
        fullNameKey: String,
        noteKey: String,
        components: [Component],
        water: Float,
        load: Float
    ) {
        self.id = id
        self.shortNameKey = shortNameKey
        self.fullNameKey = fullNameKey
        self.noteKey = noteKey
        self.components = components
        self.water = water
        self.load = load
    }

    public var shortName: String { StudioL10n.string(String.LocalizationValue(shortNameKey)) }
    public var fullName: String { StudioL10n.string(String.LocalizationValue(fullNameKey)) }
    public var note: String { StudioL10n.string(String.LocalizationValue(noteKey)) }

    /// Exact 16-slot physical pigment recipe sent directly to the Rust Kubelka-Munk engine.
    public var recipe: PigmentRecipeModel {
        var slots = Array(repeating: Float(0.0), count: PigmentRecipeModel.slotCount)
        var total: Float = 0.0
        for comp in components where comp.slot >= 0 && comp.slot < PigmentRecipeModel.slotCount && comp.weight > 0 {
            slots[comp.slot] += comp.weight
            total += comp.weight
        }
        if total > 1e-4 {
            for i in 0..<slots.count {
                slots[i] /= total
            }
        }
        return PigmentRecipeModel(slots: slots, water: water, load: load)
    }

    public func formulaCaption(catalog: [PigmentMetadata]) -> String {
        let total = max(components.reduce(Float(0)) { $0 + max($1.weight, 0) }, 1e-4)
        return components.compactMap { comp in
            guard comp.slot >= 0, comp.slot < catalog.count else { return nil }
            let pct = Int(((comp.weight / total) * 100.0).rounded())
            return "\(catalog[comp.slot].code) \(pct)%"
        }.joined(separator: " + ")
    }

    public func previewDisplayP3(
        catalog: [PigmentMetadata],
        paperP3: (r: Double, g: Double, b: Double)
    ) -> (r: Float, g: Float, b: Float) {
        KidneyGradientSampler.evaluateBeerLambertDisplayP3(
            recipe: recipe,
            catalog: catalog,
            customPigments: [:],
            paperP3: paperP3
        )
    }

    public func componentSwatches(catalog: [PigmentMetadata]) -> (primary: Color, secondary: Color) {
        let firstMeta = components.first.flatMap { comp in
            comp.slot >= 0 && comp.slot < catalog.count ? catalog[comp.slot] : nil
        }
        let secondMeta = components.dropFirst().first.flatMap { comp in
            comp.slot >= 0 && comp.slot < catalog.count ? catalog[comp.slot] : nil
        }
        let primary = firstMeta?.swatchColor ?? Color(.displayP3, red: 0.25, green: 0.45, blue: 0.72, opacity: 1.0)
        let secondary = secondMeta?.swatchColor ?? firstMeta?.swatchHighlight ?? primary
        return (primary, secondary)
    }

    /// 9 beloved, practical everyday watercolor mixtures spanning sky, teal, foliage, olive,
    /// warm coral, blush skin, dusk plum, Jane's warm neutral grey, and deep indigo shadow.
    public static let catalog: [CuratedSimpleMix] = [
        CuratedSimpleMix(
            id: "sky_wash",
            shortNameKey: "Cielo",
            fullNameKey: "Lavado de cielo",
            noteKey: "Azul atmosférico aireado",
            components: [.init(slot: 7, weight: 0.72), .init(slot: 0, weight: 0.28)],
            water: 0.78,
            load: 0.48
        ),
        CuratedSimpleMix(
            id: "mineral_teal",
            shortNameKey: "Turquesa",
            fullNameKey: "Turquesa mineral",
            noteKey: "Brillo marino transparente",
            components: [.init(slot: 8, weight: 0.54), .init(slot: 9, weight: 0.46)],
            water: 0.66,
            load: 0.68
        ),
        CuratedSimpleMix(
            id: "spring_leaf",
            shortNameKey: "Follaje",
            fullNameKey: "Verde follaje",
            noteKey: "Verde botánico luminoso",
            components: [.init(slot: 1, weight: 0.58), .init(slot: 8, weight: 0.42)],
            water: 0.64,
            load: 0.68
        ),
        CuratedSimpleMix(
            id: "landscape_olive",
            shortNameKey: "Oliva",
            fullNameKey: "Verde oliva natural",
            noteKey: "Granulación cálida de paisaje",
            components: [.init(slot: 4, weight: 0.58), .init(slot: 0, weight: 0.42)],
            water: 0.62,
            load: 0.72
        ),
        CuratedSimpleMix(
            id: "warm_coral",
            shortNameKey: "Coral",
            fullNameKey: "Coral cálido",
            noteKey: "Ámbar rosado luminoso",
            components: [.init(slot: 1, weight: 0.52), .init(slot: 5, weight: 0.48)],
            water: 0.66,
            load: 0.70
        ),
        CuratedSimpleMix(
            id: "warm_blush",
            shortNameKey: "Piel",
            fullNameKey: "Veladura cálida",
            noteKey: "Tono suave de retrato y luz",
            components: [.init(slot: 4, weight: 0.54), .init(slot: 6, weight: 0.26), .init(slot: 10, weight: 0.20)],
            water: 0.76,
            load: 0.46
        ),
        CuratedSimpleMix(
            id: "dusk_plum",
            shortNameKey: "Ciruela",
            fullNameKey: "Ciruela crepuscular",
            noteKey: "Sombra violácea aterciopelada",
            components: [.init(slot: 6, weight: 0.54), .init(slot: 0, weight: 0.46)],
            water: 0.62,
            load: 0.76
        ),
        CuratedSimpleMix(
            id: "janes_grey",
            shortNameKey: "Gris",
            fullNameKey: "Gris cálido clásico",
            noteKey: "Ultramar + Siena neutra viva",
            components: [.init(slot: 0, weight: 0.52), .init(slot: 10, weight: 0.48)],
            water: 0.66,
            load: 0.68
        ),
        CuratedSimpleMix(
            id: "deep_indigo",
            shortNameKey: "Índigo",
            fullNameKey: "Sombra índigo profunda",
            noteKey: "Acento oscuro sin negro plano",
            components: [.init(slot: 11, weight: 0.58), .init(slot: 2, weight: 0.42)],
            water: 0.54,
            load: 0.88
        ),
    ]
}

// MARK: - Recent Palette Color Memory Pearl

/// Lightweight recent physical color/mix bead kept on the protruding ergonomic waist of the kidney.
public struct RecentPaletteColor: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let title: String
    public let recipe: PigmentRecipeModel
    public let previewR: Float
    public let previewG: Float
    public let previewB: Float

    public init(
        id: UUID = UUID(),
        title: String,
        recipe: PigmentRecipeModel,
        previewR: Float,
        previewG: Float,
        previewB: Float
    ) {
        self.id = id
        self.title = title
        self.recipe = recipe
        self.previewR = previewR.isFinite ? min(max(previewR, 0.0), 1.0) : 0.25
        self.previewG = previewG.isFinite ? min(max(previewG, 0.0), 1.0) : 0.35
        self.previewB = previewB.isFinite ? min(max(previewB, 0.0), 1.0) : 0.65
    }

    public var swatchColor: Color {
        Color(
            .displayP3,
            red: Double(previewR),
            green: Double(previewG),
            blue: Double(previewB),
            opacity: 1.0
        )
    }

    /// True when two recent recipes represent essentially the same visual mixture.
    public func isVisuallyEquivalent(to other: RecentPaletteColor) -> Bool {
        let dE = ReferenceImageModel.deltaECIE76DisplayP3(
            r1: previewR, g1: previewG, b1: previewB,
            r2: other.previewR, g2: other.previewG, b2: other.previewB
        )
        if dE > 4.2 {
            return false
        }
        return recipe.dominantSlot == other.recipe.dominantSlot
            && abs(recipe.water - other.recipe.water) < 0.12
            && abs(recipe.load - other.recipe.load) < 0.12
    }
}

// MARK: - Live Center Gradient Sample & Physical Watercolor Field Engine

/// Result of sampling a point inside the kidney's press-and-drag central gradient bloom.
public struct KidneyGradientSample: Equatable, Sendable {
    public let normalizedPoint: CGPoint
    public let targetR: Float
    public let targetG: Float
    public let targetB: Float
    public let achievedR: Float
    public let achievedG: Float
    public let achievedB: Float
    public let recipe: PigmentRecipeModel
    public let deltaE: Double
    public let isCleanWater: Bool

    public init(
        normalizedPoint: CGPoint,
        targetR: Float,
        targetG: Float,
        targetB: Float,
        achievedR: Float,
        achievedG: Float,
        achievedB: Float,
        recipe: PigmentRecipeModel,
        deltaE: Double,
        isCleanWater: Bool
    ) {
        self.normalizedPoint = normalizedPoint
        self.targetR = min(max(targetR.isFinite ? targetR : 0.5, 0.0), 1.0)
        self.targetG = min(max(targetG.isFinite ? targetG : 0.5, 0.0), 1.0)
        self.targetB = min(max(targetB.isFinite ? targetB : 0.5, 0.0), 1.0)
        self.achievedR = min(max(achievedR.isFinite ? achievedR : 0.5, 0.0), 1.0)
        self.achievedG = min(max(achievedG.isFinite ? achievedG : 0.5, 0.0), 1.0)
        self.achievedB = min(max(achievedB.isFinite ? achievedB : 0.5, 0.0), 1.0)
        self.recipe = recipe
        self.deltaE = deltaE.isFinite ? max(deltaE, 0.0) : 0.0
        self.isCleanWater = isCleanWater
    }

    public var achievedColor: Color {
        Color(
            .displayP3,
            red: Double(achievedR),
            green: Double(achievedG),
            blue: Double(achievedB),
            opacity: 1.0
        )
    }

    public var targetColor: Color {
        Color(
            .displayP3,
            red: Double(targetR),
            green: Double(targetG),
            blue: Double(targetB),
            opacity: 1.0
        )
    }
}

/// Anchored perimeter pigment entry used by Harmony gradient sampling & rendering.
public struct KidneyHarmonyAnchor: Equatable, Sendable {
    public let angleRadians: Double
    public let recipe: PigmentRecipeModel

    public init(angleRadians: Double, recipe: PigmentRecipeModel) {
        self.angleRadians = angleRadians
        self.recipe = recipe
    }
}

/// Batch recipe → transfer-encoded Display P3 evaluator. In the app this is the Rust engine's exact
/// spectral Kubelka-Munk preview (`StudioModel.recipeColorEvaluator`), so the gradient disc, the
/// loupe and the painted stroke all share one color model.
public typealias KidneyRecipeColorEvaluator = ([PigmentRecipeModel]) -> [(r: Float, g: Float, b: Float)]

/// Physical watercolor gradient field driving the center press-and-drag disc in `AquaKidneyPaletteView`.
///
/// Every point of the disc *is* a real pigment recipe (`recipe(mode:…)`); its color is whatever the
/// evaluator says that recipe paints. There is no separate "target" color that a solver tries to
/// approximate, so what the artist sees under the reticle is exactly what lands on the paper.
public enum KidneyGradientSampler {
    private nonisolated static let sharedDisplayP3ColorSpace: CGColorSpace =
        CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    /// Clockwise artist color circle (from 12 o'clock) of transparent factory pigments. Between two
    /// neighbors the field is a genuine two-pigment watercolor mixture (e.g. lemon + viridian = leaf).
    public nonisolated static let spectrumRing: [(t: Double, slot: Int)] = [
        (0.000, 6),  // PR177 Alizarin crimson
        (0.105, 5),  // PR254 Pyrrol scarlet
        (0.210, 1),  // PY110 Indian yellow
        (0.310, 3),  // PY3 Lemon yellow
        (0.500, 9),  // PG18 Viridian (lemon ↔ viridian midpoint = botanical leaf green)
        (0.640, 8),  // PB15:3 Phthalo blue (turquoise)
        (0.750, 7),  // PB28 Cobalt blue
        (0.835, 0),  // PB29 Ultramarine
        (0.920, 12), // PV23 Dioxazine violet
    ]

    /// Screen angle (`atan2(ny, nx)`, radians) where `slot` sits on the Spectrum ring, if present.
    public nonisolated static func spectrumAngle(forSlot slot: Int) -> Double? {
        guard let entry = spectrumRing.first(where: { $0.slot == slot }) else { return nil }
        return entry.t * (.pi * 2.0) - .pi * 0.5
    }

    /// Radius below which the disc is clean water (rinse) instead of pigment.
    public nonisolated static let cleanWaterRadius = 0.055

    // MARK: Recipe fields

    private nonisolated static func normalizedAngle(_ angle: Double) -> Double {
        var a = angle.truncatingRemainder(dividingBy: .pi * 2.0)
        if a < 0 { a += .pi * 2.0 }
        return a
    }

    private nonisolated static func ringT(nx: Double, ny: Double) -> Double {
        var shifted = (atan2(ny, nx) + .pi * 0.5).truncatingRemainder(dividingBy: .pi * 2.0)
        if shifted < 0 { shifted += .pi * 2.0 }
        return shifted / (.pi * 2.0)
    }

    /// Water/load for a radial value position `u` (`0` = airy wash next to the water core, `1` = masstone).
    private nonisolated static func radialWaterLoad(u: Double) -> (water: Float, load: Float) {
        let v = min(max(u, 0.0), 1.0)
        let load = 0.10 + 0.88 * pow(v, 1.1)
        let water = 0.92 - 0.56 * v
        return (Float(water), Float(load))
    }

    private nonisolated static func normalizedTopSlots(_ slots: [Float], keep: Int, floor: Float) -> [Float] {
        let top = slots.enumerated()
            .filter { $0.element > floor }
            .sorted { $0.element > $1.element }
            .prefix(keep)
        var clean = Array(repeating: Float(0.0), count: PigmentRecipeModel.slotCount)
        let sum = max(top.reduce(Float(0)) { $0 + $1.element }, 1e-5)
        for entry in top {
            clean[entry.offset] = entry.element / sum
        }
        return clean
    }

    /// Spectrum: hue from neighbouring ring pigments, value from radius (wash → masstone).
    public nonisolated static func spectrumRecipe(nx: Double, ny: Double, dilutionOffset: Double = 0.0) -> PigmentRecipeModel {
        let r = min(hypot(nx, ny), 1.0)
        let shift = min(max(dilutionOffset.isFinite ? dilutionOffset : 0.0, -0.35), 0.35)
        if r < cleanWaterRadius && shift >= -0.05 {
            return .cleanWater(water: 0.84)
        }
        let t = ringT(nx: nx, ny: ny)
        var lower = spectrumRing[spectrumRing.count - 1]
        var upper = (t: spectrumRing[0].t + 1.0, slot: spectrumRing[0].slot)
        var tt = t
        if t < spectrumRing[0].t {
            tt = t + 1.0
        } else {
            for i in 0..<spectrumRing.count {
                let a = spectrumRing[i]
                let b = i + 1 < spectrumRing.count ? spectrumRing[i + 1] : (t: spectrumRing[0].t + 1.0, slot: spectrumRing[0].slot)
                if t >= a.t && t < b.t {
                    lower = a
                    upper = b
                    break
                }
            }
        }
        let span = max(upper.t - lower.t, 1e-6)
        let frac = Float(min(max((tt - lower.t) / span, 0.0), 1.0))
        var slots = Array(repeating: Float(0.0), count: PigmentRecipeModel.slotCount)
        slots[lower.slot] += 1.0 - frac
        slots[upper.slot] += frac
        let clean = normalizedTopSlots(slots, keep: 2, floor: 0.0)

        let rEff = min(max(r - shift * 0.50, cleanWaterRadius), 1.0)
        let u = (rEff - cleanWaterRadius) / (1.0 - cleanWaterRadius)
        let wl = radialWaterLoad(u: u)
        return PigmentRecipeModel(slots: clean, water: wl.water, load: wl.load)
    }

    /// Harmony: angular blend of the active bank's perimeter well recipes, value from radius.
    public nonisolated static func harmonyRecipe(
        nx: Double,
        ny: Double,
        anchors: [KidneyHarmonyAnchor],
        dilutionOffset: Double = 0.0
    ) -> PigmentRecipeModel {
        guard !anchors.isEmpty else {
            return spectrumRecipe(nx: nx, ny: ny, dilutionOffset: dilutionOffset)
        }
        let r = min(hypot(nx, ny), 1.0)
        let shift = min(max(dilutionOffset.isFinite ? dilutionOffset : 0.0, -0.35), 0.35)
        if r < cleanWaterRadius && shift >= -0.05 {
            return .cleanWater(water: 0.84)
        }
        let theta = atan2(ny, nx)
        // Continuous field: interpolate between the two angularly adjacent wells (like the Spectrum
        // ring). Never rank-truncate, which would make the recipe jump where pigments swap order.
        let sorted = anchors.sorted { normalizedAngle($0.angleRadians) < normalizedAngle($1.angleRadians) }
        let a = normalizedAngle(theta)
        var lowerIdx = sorted.count - 1
        for (i, anchor) in sorted.enumerated() where normalizedAngle(anchor.angleRadians) <= a {
            lowerIdx = i
        }
        let upperIdx = (lowerIdx + 1) % sorted.count
        let lowerAngle = normalizedAngle(sorted[lowerIdx].angleRadians)
        var upperAngle = normalizedAngle(sorted[upperIdx].angleRadians)
        var aa = a
        if upperAngle <= lowerAngle { upperAngle += .pi * 2.0 }
        if aa < lowerAngle { aa += .pi * 2.0 }
        let frac = Float(min(max((aa - lowerAngle) / max(upperAngle - lowerAngle, 1e-6), 0.0), 1.0))

        var accum = Array(repeating: Float(0.0), count: PigmentRecipeModel.slotCount)
        for (anchor, w) in [(sorted[lowerIdx], 1.0 - frac), (sorted[upperIdx], frac)] where w > 0 {
            let recipeTotal = max(anchor.recipe.totalWeight, 1e-4)
            for s in 0..<PigmentRecipeModel.slotCount where anchor.recipe.slots[s] > 1e-4 {
                accum[s] += w * (anchor.recipe.slots[s] / recipeTotal)
            }
        }
        let clean = normalizedTopSlots(accum, keep: PigmentRecipeModel.slotCount, floor: 0.0)
        let rEff = min(max(r - shift * 0.50, cleanWaterRadius), 1.0)
        let u = (rEff - cleanWaterRadius) / (1.0 - cleanWaterRadius)
        let wl = radialWaterLoad(u: u)
        return PigmentRecipeModel(slots: clean, water: wl.water, load: wl.load)
    }

    /// Tone: temperature (left cool ↔ right warm) × value (up lighter ↔ down deeper) around `baseRecipe`.
    public nonisolated static func toneRecipe(
        nx: Double,
        ny: Double,
        baseRecipe: PigmentRecipeModel,
        dilutionOffset: Double = 0.0
    ) -> PigmentRecipeModel {
        let shift = min(max(dilutionOffset.isFinite ? dilutionOffset : 0.0, -0.35), 0.35)
        let base: PigmentRecipeModel = baseRecipe.isCleanWater ? .single(slot: 0, water: 0.65, load: 0.70) : baseRecipe
        let baseTotal = max(base.totalWeight, 1e-4)
        var slots = base.slots.map { $0 / baseTotal }

        let tempStrength = min(abs(nx) * 0.44, 0.44)
        if tempStrength > 0 {
            let keep = Float(1.0 - tempStrength)
            for i in 0..<slots.count { slots[i] *= keep }
            if nx < 0 {
                slots[7] += Float(tempStrength * 0.62) // Cobalt
                slots[0] += Float(tempStrength * 0.38) // Ultramarine
            } else {
                slots[1] += Float(tempStrength * 0.56) // Indian yellow
                slots[10] += Float(tempStrength * 0.44) // Burnt sienna
            }
        }

        let valueAxis = min(max(ny - shift * 0.65, -1.0), 1.0)
        if valueAxis > 0.12 {
            let shadowMix = Float(min((valueAxis - 0.12) / 0.88 * 0.36, 0.36))
            for i in 0..<slots.count { slots[i] *= 1.0 - shadowMix }
            let warmFrac = Float(min(max((nx + 1.0) * 0.5, 0.0), 1.0))
            slots[2] += shadowMix * warmFrac // Burnt umber
            slots[11] += shadowMix * (1.0 - warmFrac) // Payne's grey
        }
        // Keep every contributing pigment: rank truncation would create visible seams in the disc.
        let clean = normalizedTopSlots(slots, keep: PigmentRecipeModel.slotCount, floor: 0.0)

        let baseWater = Double(base.water)
        let baseLoad = Double(base.load)
        let water: Double
        let load: Double
        if valueAxis < 0 {
            let lift = -valueAxis
            water = baseWater + (0.92 - baseWater) * lift
            load = baseLoad + (0.10 - baseLoad) * lift
        } else {
            water = baseWater + (0.34 - baseWater) * valueAxis
            load = baseLoad + (0.98 - baseLoad) * valueAxis
        }
        return PigmentRecipeModel(
            slots: clean,
            water: Float(min(max(water, 0.25), 0.94)),
            load: Float(min(max(load, 0.08), 0.98))
        )
    }

    /// The exact recipe at a unit-disc point for `mode`.
    public nonisolated static func recipe(
        mode: KidneyGradientMode,
        normalizedPoint: CGPoint,
        anchors: [KidneyHarmonyAnchor],
        baseRecipe: PigmentRecipeModel,
        dilutionOffset: Double = 0.0
    ) -> PigmentRecipeModel {
        let p = clampedDiscPoint(normalizedPoint)
        let nx = Double(p.x)
        let ny = Double(p.y)
        switch mode {
        case .spectrum:
            return spectrumRecipe(nx: nx, ny: ny, dilutionOffset: dilutionOffset)
        case .harmony:
            return harmonyRecipe(nx: nx, ny: ny, anchors: anchors, dilutionOffset: dilutionOffset)
        case .tone:
            return toneRecipe(nx: nx, ny: ny, baseRecipe: baseRecipe, dilutionOffset: dilutionOffset)
        }
    }

    /// Samples the field: the returned recipe is what will be painted, and both `target` and
    /// `achieved` colors are that recipe's evaluated color (`deltaE == 0` by construction).
    public nonisolated static func sample(
        mode: KidneyGradientMode,
        normalizedPoint: CGPoint,
        anchors: [KidneyHarmonyAnchor],
        baseRecipe: PigmentRecipeModel,
        dilutionOffset: Double = 0.0,
        evaluate: KidneyRecipeColorEvaluator
    ) -> KidneyGradientSample {
        let clamped = clampedDiscPoint(normalizedPoint)
        let recipe = recipe(
            mode: mode,
            normalizedPoint: clamped,
            anchors: anchors,
            baseRecipe: baseRecipe,
            dilutionOffset: dilutionOffset
        )
        let c = evaluate([recipe]).first ?? (0.5, 0.5, 0.5)
        return KidneyGradientSample(
            normalizedPoint: clamped,
            targetR: c.r,
            targetG: c.g,
            targetB: c.b,
            achievedR: c.r,
            achievedG: c.g,
            achievedB: c.b,
            recipe: recipe,
            deltaE: 0.0,
            isCleanWater: recipe.isCleanWater
        )
    }

    /// RGB Beer-Lambert approximation used only when the engine is unavailable (unit tests, cold launch).
    public nonisolated static func approximateEvaluator(
        catalog: [PigmentMetadata],
        customPigments: [Int: PigmentMetadata],
        paperP3: (r: Double, g: Double, b: Double)
    ) -> KidneyRecipeColorEvaluator {
        { recipes in
            recipes.map { recipe in
                if recipe.isCleanWater {
                    return (Float(paperP3.r), Float(paperP3.g), Float(paperP3.b))
                }
                return evaluateBeerLambertDisplayP3(
                    recipe: recipe,
                    catalog: catalog,
                    customPigments: customPigments,
                    paperP3: paperP3
                )
            }
        }
    }

    /// Forward linearized Beer-Lambert optical preview of any 16-slot physical pigment recipe
    /// over the active cotton paper reflectance (with opaque scattering support for PW6 Titanium White).
    public nonisolated static func evaluateBeerLambertDisplayP3(
        recipe: PigmentRecipeModel,
        catalog: [PigmentMetadata],
        customPigments: [Int: PigmentMetadata],
        paperP3: (r: Double, g: Double, b: Double)
    ) -> (r: Float, g: Float, b: Float) {
        if recipe.isCleanWater {
            return (0.78, 0.90, 0.98)
        }
        let total = recipe.totalWeight
        guard total > 1e-4 else {
            return (0.78, 0.90, 0.98)
        }

        let paperLin = (
            max(ReferenceImageModel.displayP3ToLinear(paperP3.r), 1e-4),
            max(ReferenceImageModel.displayP3ToLinear(paperP3.g), 1e-4),
            max(ReferenceImageModel.displayP3ToLinear(paperP3.b), 1e-4)
        )

        var absorbR = 0.0
        var absorbG = 0.0
        var absorbB = 0.0
        var opaqueWhiteFraction = 0.0

        for (slot, rawW) in recipe.slots.enumerated() where rawW > 1e-4 {
            let frac = Double(rawW / total)
            if slot == 13 {
                opaqueWhiteFraction += frac
                continue
            }
            let meta: PigmentMetadata? = if slot < catalog.count {
                catalog[slot]
            } else {
                customPigments[slot]
            }
            guard let meta else { continue }
            let pr = max(ReferenceImageModel.displayP3ToLinear(Double(meta.previewR)), 1e-4)
            let pg = max(ReferenceImageModel.displayP3ToLinear(Double(meta.previewG)), 1e-4)
            let pb = max(ReferenceImageModel.displayP3ToLinear(Double(meta.previewB)), 1e-4)
            absorbR += frac * max(-log(pr / paperLin.0), 0.0)
            absorbG += frac * max(-log(pg / paperLin.1), 0.0)
            absorbB += frac * max(-log(pb / paperLin.2), 0.0)
        }

        let concentration = Double(min(max(recipe.load * (1.58 - recipe.water * 0.58), 0.14), 2.15))
        var rLin = paperLin.0 * exp(-absorbR * concentration)
        var gLin = paperLin.1 * exp(-absorbG * concentration)
        var bLin = paperLin.2 * exp(-absorbB * concentration)

        if opaqueWhiteFraction > 1e-4 {
            let cover = min(opaqueWhiteFraction * Double(recipe.load) * 0.90, 0.94)
            let whiteLin = (0.955, 0.952, 0.938)
            rLin = rLin * (1.0 - cover) + whiteLin.0 * cover
            gLin = gLin * (1.0 - cover) + whiteLin.1 * cover
            bLin = bLin * (1.0 - cover) + whiteLin.2 * cover
        }

        return (
            Float(min(max(ReferenceImageModel.linearToDisplayP3(rLin), 0.0), 1.0)),
            Float(min(max(ReferenceImageModel.linearToDisplayP3(gLin), 0.0), 1.0)),
            Float(min(max(ReferenceImageModel.linearToDisplayP3(bLin), 0.0), 1.0))
        )
    }

    /// Clamps a point cleanly into the unit disc `hypot(x, y) <= 1.0`.
    public nonisolated static func clampedDiscPoint(_ pt: CGPoint) -> CGPoint {
        let x = pt.x.isFinite ? Double(pt.x) : 0.0
        let y = pt.y.isFinite ? Double(pt.y) : 0.0
        let r = hypot(x, y)
        if r <= 1.0 {
            return CGPoint(x: x, y: y)
        }
        return CGPoint(x: x / r, y: y / r)
    }

    /// Renders the disc by evaluating the real recipe field on a `gridSize²` lattice (one batched
    /// evaluator call) and bilinearly upsampling into a `diameterPx` anti-aliased Display P3 image.
    public nonisolated static func renderGradientDiscCGImage(
        diameterPx: Int = 300,
        gridSize: Int = 96,
        mode: KidneyGradientMode,
        anchors: [KidneyHarmonyAnchor],
        baseRecipe: PigmentRecipeModel,
        dilutionOffset: Double = 0.0,
        evaluate: KidneyRecipeColorEvaluator
    ) -> CGImage? {
        let size = max(diameterPx, 64)
        let grid = min(max(gridSize, 16), 256)

        // 1. Recipe lattice spanning [-1, 1]² (points outside the disc clamp to the rim).
        var recipes: [PigmentRecipeModel] = []
        recipes.reserveCapacity(grid * grid)
        for gy in 0..<grid {
            let ny = -1.0 + 2.0 * Double(gy) / Double(grid - 1)
            for gx in 0..<grid {
                let nx = -1.0 + 2.0 * Double(gx) / Double(grid - 1)
                recipes.append(recipe(
                    mode: mode,
                    normalizedPoint: CGPoint(x: nx, y: ny),
                    anchors: anchors,
                    baseRecipe: baseRecipe,
                    dilutionOffset: dilutionOffset
                ))
            }
        }
        let colors = evaluate(recipes)
        guard colors.count == recipes.count else { return nil }

        // 2. Bilinear upsample + circular anti-aliased alpha.
        let bytesPerRow = size * 4
        var rgba = [UInt8](repeating: 0, count: bytesPerRow * size)
        let half = Double(size) * 0.5
        let invHalf = 1.0 / max(half - 1.5, 1.0)
        let aaWidth = 1.6 * invHalf
        let gridMax = Double(grid - 1)

        for py in 0..<size {
            let ny = (Double(py) + 0.5 - half) * invHalf
            let rowOffset = py * bytesPerRow
            for px in 0..<size {
                let nx = (Double(px) + 0.5 - half) * invHalf
                let r = hypot(nx, ny)
                if r > 1.0 + aaWidth { continue }
                let alpha: Double = r >= 1.0 - aaWidth
                    ? min(max((1.0 + aaWidth - r) / (2.0 * aaWidth), 0.0), 1.0)
                    : 1.0

                let fx = min(max((nx + 1.0) * 0.5 * gridMax, 0.0), gridMax)
                let fy = min(max((ny + 1.0) * 0.5 * gridMax, 0.0), gridMax)
                let x0 = Int(fx), y0 = Int(fy)
                let x1 = min(x0 + 1, grid - 1), y1 = min(y0 + 1, grid - 1)
                let tx = Float(fx - Double(x0)), ty = Float(fy - Double(y0))
                let c00 = colors[y0 * grid + x0], c10 = colors[y0 * grid + x1]
                let c01 = colors[y1 * grid + x0], c11 = colors[y1 * grid + x1]
                func lerp(_ a: Float, _ b: Float, _ t: Float) -> Float { a + (b - a) * t }
                let cr = lerp(lerp(c00.r, c10.r, tx), lerp(c01.r, c11.r, tx), ty)
                let cg = lerp(lerp(c00.g, c10.g, tx), lerp(c01.g, c11.g, tx), ty)
                let cb = lerp(lerp(c00.b, c10.b, tx), lerp(c01.b, c11.b, tx), ty)

                let idx = rowOffset + px * 4
                // Premultiplied RGBA8 in Display P3
                rgba[idx] = UInt8(min(max((Double(cr) * alpha * 255.0).rounded(), 0.0), 255.0))
                rgba[idx + 1] = UInt8(min(max((Double(cg) * alpha * 255.0).rounded(), 0.0), 255.0))
                rgba[idx + 2] = UInt8(min(max((Double(cb) * alpha * 255.0).rounded(), 0.0), 255.0))
                rgba[idx + 3] = UInt8(min(max((alpha * 255.0).rounded(), 0.0), 255.0))
            }
        }

        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
        let data = Data(rgba)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: size,
            height: size,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: sharedDisplayP3ColorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }
}

// MARK: - Compact Well Label Formatting for Saved Mixtures

public enum KidneyPaletteFormatting {
    /// Produces a crisp, readable 1–7 character well pill label for a saved mixture slot,
    /// stripping generic `"Mezcla · "` / `"Mix · "` prefixes and matching curated mix titles
    /// to their concise artistic short names (`Cielo`/`Sky`, `Coral`, `Ciruela`/`Plum`, etc.).
    public static func compactSavedWellLabel(name: String, slotIndex: Int) -> String {
        var clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            return "#\(slotIndex + 1)"
        }

        // Map known curated mix full names (in current localization) directly to their crisp short pill names
        for mix in CuratedSimpleMix.catalog {
            if clean.caseInsensitiveCompare(mix.fullName) == .orderedSame {
                return mix.shortName
            }
        }

        // Strip generic auto-generated mix prefixes so pigment codes stay visible (`PB28+`)
        for prefix in ["Mezcla · ", "Mix · ", "Mezcla·", "Mix·"] {
            if clean.hasPrefix(prefix) {
                clean = String(clean.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                break
            }
        }

        if clean.isEmpty {
            return "#\(slotIndex + 1)"
        }

        // Compact formula like "PB28 + PB29" -> "PB28+"
        if let plusRange = clean.range(of: " + ") {
            let firstCode = String(clean[..<plusRange.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !firstCode.isEmpty && firstCode.count <= 6 {
                return "\(firstCode)+"
            }
        }

        if clean.count <= 7 {
            return clean
        }

        // Prefer the first meaningful word when multi-word names are long
        if let firstWord = clean.split(separator: " ").first {
            let word = String(firstWord)
            if word.count >= 3 && word.count <= 7 {
                return word
            }
        }

        return String(clean.prefix(6)) + "…"
    }
}
