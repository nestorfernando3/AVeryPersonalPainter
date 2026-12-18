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

/// Pure, deterministic, zero-allocation-friendly physical watercolor gradient math engine
/// driving the center press-and-drag chromatic disc in `AquaKidneyPaletteView`.
public enum KidneyGradientSampler {
    private nonisolated static let sharedDisplayP3ColorSpace: CGColorSpace =
        CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    /// Painter's RYB-balanced cyclic hue warp knots `(t in [0, 1] -> unwrapped hue in degrees)`
    /// starting from top (`-π/2`, Crimson/Rose) sweeping clockwise through Scarlet → Golden Yellow
    /// → Lemon → Botanical Green → Viridian → Teal → Cobalt/Ultramarine → Violet → Crimson.
    private static let artistHueKnots: [(t: Double, hue: Double)] = [
        (0.00, 346.0), // Top (-90°): Alizarin Crimson / Rose
        (0.11, 372.0), // -50°: Pyrrol Scarlet (12°)
        (0.22, 398.0), // -10°: Warm Amber / Indian Yellow (38°)
        (0.34, 419.0), // +32°: Lemon Yellow (59°)
        (0.47, 472.0), // +79°: Botanical Leaf Green (112°)
        (0.59, 518.0), // +122°: Viridian Emerald (158°)
        (0.71, 558.0), // +165°: Turquoise / Cerulean (198°)
        (0.83, 592.0), // -151°: Cobalt / Ultramarine (232°)
        (0.92, 642.0), // -118°: Dioxazine Violet (282°)
        (1.00, 706.0), // Top (-90°): wraps cleanly to 346° (346 + 360)
    ]

    /// Smooth monotonic artist hue angle in `[0, 360)` for screen-space angle `theta` (`atan2(ny, nx)`).
    public nonisolated static func artistWheelHueDegrees(forAngleRadians theta: Double) -> Double {
        guard theta.isFinite else { return 232.0 }
        // Map screen angle so `-π/2` (top, 12 o'clock) maps to `t = 0.0`, increasing clockwise.
        var shifted = (theta + .pi * 0.5).truncatingRemainder(dividingBy: .pi * 2.0)
        if shifted < 0 { shifted += .pi * 2.0 }
        let t = shifted / (.pi * 2.0)

        for i in 0..<(artistHueKnots.count - 1) {
            let a = artistHueKnots[i]
            let b = artistHueKnots[i + 1]
            if t <= b.t || i == artistHueKnots.count - 2 {
                let span = max(b.t - a.t, 1e-6)
                let u = min(max((t - a.t) / span, 0.0), 1.0)
                // Gentle smoothstep weighting blended with linear to keep transitions silky without flat spots
                let smoothU = u * 0.65 + (u * u * (3.0 - 2.0 * u)) * 0.35
                let raw = a.hue + (b.hue - a.hue) * smoothU
                var modHue = raw.truncatingRemainder(dividingBy: 360.0)
                if modHue < 0 { modHue += 360.0 }
                return modHue
            }
        }
        return 346.0
    }

    /// Approximate inverse angle (radians, `atan2(ny, nx)`) on the artist wheel for a Display P3 color,
    /// used to place subtle pigment reference dots on the Spectrum disc.
    public nonisolated static func approximateSpectrumPosition(
        forDisplayP3Red r: Float,
        green g: Float,
        blue b: Float
    ) -> CGPoint {
        let cr = Double(min(max(r.isFinite ? r : 0.5, 0.0), 1.0))
        let cg = Double(min(max(g.isFinite ? g : 0.5, 0.0), 1.0))
        let cb = Double(min(max(b.isFinite ? b : 0.5, 0.0), 1.0))
        let maxC = max(cr, max(cg, cb))
        let minC = min(cr, min(cg, cb))
        let delta = maxC - minC

        if delta < 0.04 {
            let radius = min(max((1.0 - maxC) * 0.82, 0.05), 0.90)
            return CGPoint(x: -radius * 0.4, y: radius * 0.55)
        }

        var hue: Double
        if maxC == cr {
            hue = 60.0 * (((cg - cb) / delta).truncatingRemainder(dividingBy: 6.0))
        } else if maxC == cg {
            hue = 60.0 * (((cb - cr) / delta) + 2.0)
        } else {
            hue = 60.0 * (((cr - cg) / delta) + 4.0)
        }
        if hue < 0 { hue += 360.0 }

        var unwrapped = hue
        if unwrapped < artistHueKnots[0].hue {
            unwrapped += 360.0
        }

        var tNorm = 0.0
        for i in 0..<(artistHueKnots.count - 1) {
            let a = artistHueKnots[i]
            let b = artistHueKnots[i + 1]
            if unwrapped >= a.hue && unwrapped <= b.hue {
                let u = (unwrapped - a.hue) / max(b.hue - a.hue, 1e-6)
                tNorm = a.t + (b.t - a.t) * u
                break
            }
        }

        let angle = tNorm * (.pi * 2.0) - .pi * 0.5
        let sat = delta / max(maxC, 1e-4)
        let radius: Double = if maxC < 0.72 {
            min(0.58 + (0.72 - maxC) * 0.62, 0.92)
        } else {
            min(max(0.18 + sat * 0.42, 0.16), 0.62)
        }
        return CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
    }

    /// Converts perceptual HSV (`hueDeg in [0, 360)`, `s`, `v in [0, 1]`) to gamma-encoded Display P3 RGB.
    private nonisolated static func hsvToRGB(hueDeg: Double, s: Double, v: Double) -> (Double, Double, Double) {
        let h = ((hueDeg.truncatingRemainder(dividingBy: 360.0)) + 360.0).truncatingRemainder(dividingBy: 360.0)
        let c = v * s
        let x = c * (1.0 - abs((h / 60.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = v - c
        let (r1, g1, b1): (Double, Double, Double) = switch h {
        case ..<60.0: (c, x, 0)
        case ..<120.0: (x, c, 0)
        case ..<180.0: (0, c, x)
        case ..<240.0: (0, x, c)
        case ..<300.0: (x, 0, c)
        default: (c, 0, x)
        }
        return (r1 + m, g1 + m, b1 + m)
    }

    /// Evaluates the continuous 2D artist watercolor spectrum color at unit-disc coordinates `(nx, ny)`
    /// (`hypot(nx, ny) <= 1.0`):
    /// - Center (`r ≈ 0`): luminous cotton-paper wash tint
    /// - Mid-ring (`r ≈ 0.56`): full vivid watercolor pigment chroma
    /// - Outer rim (`r ≈ 1.0`): rich deep watercolor masstone & shadow
    public nonisolated static func spectrumDisplayP3(
        nx: Double,
        ny: Double,
        paperP3: (r: Double, g: Double, b: Double),
        dilutionOffset: Double = 0.0
    ) -> (r: Float, g: Float, b: Float) {
        let rawR = hypot(nx.isFinite ? nx : 0.0, ny.isFinite ? ny : 0.0)
        let clampedR = min(max(rawR, 0.0), 1.0)
        let shift = min(max(dilutionOffset.isFinite ? dilutionOffset : 0.0, -0.35), 0.35)
        let rEff = min(max(clampedR - shift * 0.52, 0.0), 1.0)

        let theta = atan2(ny.isFinite ? ny : 0.0, nx.isFinite ? nx : 0.0)
        let hue = artistWheelHueDegrees(forAngleRadians: theta)

        // Calibrated painter's chroma peak: natural pigment luminance (avoids harsh electric RGB neon)
        let (hr, hg, hb) = hsvToRGB(hueDeg: hue, s: 0.90, v: 0.92)
        let hueLin = (
            ReferenceImageModel.displayP3ToLinear(hr),
            ReferenceImageModel.displayP3ToLinear(hg),
            ReferenceImageModel.displayP3ToLinear(hb)
        )
        let paperLin = (
            ReferenceImageModel.displayP3ToLinear(paperP3.r),
            ReferenceImageModel.displayP3ToLinear(paperP3.g),
            ReferenceImageModel.displayP3ToLinear(paperP3.b)
        )

        let peakRadius = 0.56
        let outLin: (Double, Double, Double)
        if rEff <= peakRadius {
            let u = rEff / peakRadius
            // Smooth optical wash ramp from translucent paper light to vivid pure hue
            let mixT = pow(u, 1.15)
            outLin = (
                paperLin.0 * (1.0 - mixT) + hueLin.0 * mixT,
                paperLin.1 * (1.0 - mixT) + hueLin.1 * mixT,
                paperLin.2 * (1.0 - mixT) + hueLin.2 * mixT
            )
        } else {
            let u = (rEff - peakRadius) / (1.0 - peakRadius)
            // Deepening toward rich saturated masstone shadow (exponential Beer-Lambert optical thickening)
            let depth = 1.0 + u * u * 3.1 + u * 0.85
            let gain = exp(-u * 1.68)
            outLin = (
                pow(max(hueLin.0, 0.004), 1.0 + u * 0.55) * (0.28 + 0.72 * gain) / max(1.0, pow(depth, 0.12)),
                pow(max(hueLin.1, 0.004), 1.0 + u * 0.55) * (0.28 + 0.72 * gain) / max(1.0, pow(depth, 0.12)),
                pow(max(hueLin.2, 0.004), 1.0 + u * 0.55) * (0.28 + 0.72 * gain) / max(1.0, pow(depth, 0.12))
            )
        }

        return (
            Float(min(max(ReferenceImageModel.linearToDisplayP3(outLin.0), 0.0), 1.0)),
            Float(min(max(ReferenceImageModel.linearToDisplayP3(outLin.1), 0.0), 1.0)),
            Float(min(max(ReferenceImageModel.linearToDisplayP3(outLin.2), 0.0), 1.0))
        )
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

    /// Samples the full Spectrum artist gradient and resolves it into an authentic 1–2 pigment physical recipe.
    public nonisolated static func sampleSpectrum(
        normalizedPoint: CGPoint,
        catalog: [PigmentMetadata],
        paperP3: (r: Double, g: Double, b: Double),
        allowOpaqueWhite: Bool,
        dilutionOffset: Double = 0.0
    ) -> KidneyGradientSample {
        let clamped = clampedDiscPoint(normalizedPoint)
        let nx = Double(clamped.x)
        let ny = Double(clamped.y)
        let r = hypot(nx, ny)
        let shift = min(max(dilutionOffset.isFinite ? dilutionOffset : 0.0, -0.35), 0.35)

        let target = spectrumDisplayP3(nx: nx, ny: ny, paperP3: paperP3, dilutionOffset: shift)

        if r < 0.055 && shift >= -0.05 {
            let clean = PigmentRecipeModel.cleanWater(water: 0.84)
            return KidneyGradientSample(
                normalizedPoint: clamped,
                targetR: Float(paperP3.r),
                targetG: Float(paperP3.g),
                targetB: Float(paperP3.b),
                achievedR: 0.78,
                achievedG: 0.90,
                achievedB: 0.98,
                recipe: clean,
                deltaE: 0.0,
                isCleanWater: true
            )
        }

        let matched = ReferenceImageModel.matchPhysicalRecipeDetailed(
            displayP3Red: target.r,
            green: target.g,
            blue: target.b,
            paperP3: paperP3,
            factoryPigments: catalog,
            allowOpaqueWhite: allowOpaqueWhite
        )
        return KidneyGradientSample(
            normalizedPoint: clamped,
            targetR: target.r,
            targetG: target.g,
            targetB: target.b,
            achievedR: matched.achievedP3.0,
            achievedG: matched.achievedP3.1,
            achievedB: matched.achievedP3.2,
            recipe: matched.recipe,
            deltaE: matched.deltaE,
            isCleanWater: matched.recipe.isCleanWater
        )
    }

    /// Samples the live Harmony subtractive blend field spanned by the active kidney bank's perimeter wells.
    public nonisolated static func sampleHarmony(
        normalizedPoint: CGPoint,
        anchors: [KidneyHarmonyAnchor],
        catalog: [PigmentMetadata],
        customPigments: [Int: PigmentMetadata],
        paperP3: (r: Double, g: Double, b: Double),
        dilutionOffset: Double = 0.0
    ) -> KidneyGradientSample {
        let clamped = clampedDiscPoint(normalizedPoint)
        let nx = Double(clamped.x)
        let ny = Double(clamped.y)
        let r = hypot(nx, ny)
        let shift = min(max(dilutionOffset.isFinite ? dilutionOffset : 0.0, -0.35), 0.35)

        guard !anchors.isEmpty else {
            return sampleSpectrum(
                normalizedPoint: clamped,
                catalog: catalog,
                paperP3: paperP3,
                allowOpaqueWhite: false,
                dilutionOffset: shift
            )
        }

        if r < 0.055 && shift >= -0.05 {
            let clean = PigmentRecipeModel.cleanWater(water: 0.84)
            return KidneyGradientSample(
                normalizedPoint: clamped,
                targetR: Float(paperP3.r),
                targetG: Float(paperP3.g),
                targetB: Float(paperP3.b),
                achievedR: 0.78,
                achievedG: 0.90,
                achievedB: 0.98,
                recipe: clean,
                deltaE: 0.0,
                isCleanWater: true
            )
        }

        let theta = atan2(ny, nx)
        // Tighter angular focus near the perimeter, broader gentle mingling near the center
        let sigma = 0.42 + (1.0 - r) * 0.72
        let invTwoSigmaSq = 1.0 / (2.0 * sigma * sigma)

        var accumSlots = Array(repeating: Float(0.0), count: PigmentRecipeModel.slotCount)
        var totalAnchorWeight = 0.0

        for anchor in anchors {
            var dTheta = (theta - anchor.angleRadians).truncatingRemainder(dividingBy: .pi * 2.0)
            if dTheta > .pi { dTheta -= .pi * 2.0 }
            if dTheta < -.pi { dTheta += .pi * 2.0 }

            let w = exp(-(dTheta * dTheta) * invTwoSigmaSq)
            totalAnchorWeight += w
            let recipeTotal = max(anchor.recipe.totalWeight, 1e-4)
            for s in 0..<PigmentRecipeModel.slotCount where anchor.recipe.slots[s] > 1e-4 {
                accumSlots[s] += Float(w) * (anchor.recipe.slots[s] / recipeTotal)
            }
        }

        if totalAnchorWeight <= 1e-6 {
            accumSlots[0] = 1.0
        }

        // Keep top 3 physical pigments cleanly normalized for crisp, authentic recipe readouts
        let topThree = accumSlots.enumerated()
            .filter { $0.element > 1e-5 }
            .sorted { $0.element > $1.element }
            .prefix(3)
        var cleanSlots = Array(repeating: Float(0.0), count: PigmentRecipeModel.slotCount)
        let topSum = max(topThree.reduce(Float(0)) { $0 + $1.element }, 1e-5)
        for entry in topThree {
            cleanSlots[entry.offset] = entry.element / topSum
        }

        let rEff = min(max(r - shift * 0.50, 0.06), 1.0)
        let water = Float(min(max(0.88 - rEff * 0.46, 0.34), 0.92))
        let load = Float(min(max(0.24 + rEff * 0.72, 0.18), 0.96))
        let recipe = PigmentRecipeModel(slots: cleanSlots, water: water, load: load)

        let p3 = evaluateBeerLambertDisplayP3(
            recipe: recipe,
            catalog: catalog,
            customPigments: customPigments,
            paperP3: paperP3
        )
        return KidneyGradientSample(
            normalizedPoint: clamped,
            targetR: p3.r,
            targetG: p3.g,
            targetB: p3.b,
            achievedR: p3.r,
            achievedG: p3.g,
            achievedB: p3.b,
            recipe: recipe,
            deltaE: 0.0,
            isCleanWater: recipe.isCleanWater
        )
    }

    /// Samples the 2D Temperature (left=cool, right=warm) × Value (up=lighter wash, down=deeper shadow)
    /// gradient centered on the artist's currently active pigment recipe.
    public nonisolated static func sampleTone(
        normalizedPoint: CGPoint,
        baseRecipe: PigmentRecipeModel,
        catalog: [PigmentMetadata],
        customPigments: [Int: PigmentMetadata],
        paperP3: (r: Double, g: Double, b: Double),
        dilutionOffset: Double = 0.0
    ) -> KidneyGradientSample {
        let clamped = clampedDiscPoint(normalizedPoint)
        let nx = Double(clamped.x)
        let ny = Double(clamped.y)
        let shift = min(max(dilutionOffset.isFinite ? dilutionOffset : 0.0, -0.35), 0.35)

        let effectiveBase: PigmentRecipeModel = baseRecipe.isCleanWater
            ? .single(slot: 0, water: 0.65, load: 0.70)
            : baseRecipe

        let baseTotal = max(effectiveBase.totalWeight, 1e-4)
        var slots = Array(repeating: Float(0.0), count: PigmentRecipeModel.slotCount)
        for i in 0..<PigmentRecipeModel.slotCount {
            slots[i] = effectiveBase.slots[i] / baseTotal
        }

        // Horizontal temperature shift: Left (-nx) infuses cool cobalt/ultramarine; Right (+nx) infuses warm ochre/sienna
        let tempStrength = min(abs(nx) * 0.44, 0.44)
        if tempStrength > 0.015 {
            let keep = Float(1.0 - tempStrength)
            for i in 0..<slots.count { slots[i] *= keep }
            if nx < 0 {
                // Cool shift: Cobalt (7) + Ultramarine (0)
                slots[7] += Float(tempStrength * 0.62)
                slots[0] += Float(tempStrength * 0.38)
            } else {
                // Warm shift: Indian Yellow (1) + Burnt Sienna (10)
                slots[1] += Float(tempStrength * 0.56)
                slots[10] += Float(tempStrength * 0.44)
            }
        }

        // Vertical value shift: Up (-ny) dilutes toward airy paper wash; Down (+ny) enriches & deepens shadow
        let valueAxis = min(max(ny - shift * 0.65, -1.0), 1.0)
        if valueAxis > 0.12 {
            let shadowMix = Float(min((valueAxis - 0.12) / 0.88 * 0.36, 0.36))
            let keep = 1.0 - shadowMix
            for i in 0..<slots.count { slots[i] *= keep }
            // Cool shadow uses Payne's Grey (11); warm shadow uses Burnt Umber (2)
            let warmFrac = Float(min(max((nx + 1.0) * 0.5, 0.0), 1.0))
            slots[2] += shadowMix * warmFrac
            slots[11] += shadowMix * (1.0 - warmFrac)
        }

        // Normalize top 3 physical pigments so recipes remain legible and genuine
        let topThree = slots.enumerated()
            .filter { $0.element > 0.015 }
            .sorted { $0.element > $1.element }
            .prefix(3)
        var cleanSlots = Array(repeating: Float(0.0), count: PigmentRecipeModel.slotCount)
        let sumTop = max(topThree.reduce(Float(0)) { $0 + $1.element }, 1e-4)
        for entry in topThree {
            cleanSlots[entry.offset] = entry.element / sumTop
        }

        let baseWater = Double(effectiveBase.water)
        let baseLoad = Double(effectiveBase.load)
        let targetWater: Double
        let targetLoad: Double
        if valueAxis < 0 {
            let lift = -valueAxis
            targetWater = baseWater + (0.92 - baseWater) * lift
            targetLoad = baseLoad + (0.16 - baseLoad) * lift
        } else {
            let deepen = valueAxis
            targetWater = baseWater + (0.34 - baseWater) * deepen
            targetLoad = baseLoad + (0.96 - baseLoad) * deepen
        }

        let recipe = PigmentRecipeModel(
            slots: cleanSlots,
            water: Float(min(max(targetWater, 0.25), 0.94)),
            load: Float(min(max(targetLoad, 0.14), 0.98))
        )
        let p3 = evaluateBeerLambertDisplayP3(
            recipe: recipe,
            catalog: catalog,
            customPigments: customPigments,
            paperP3: paperP3
        )
        return KidneyGradientSample(
            normalizedPoint: clamped,
            targetR: p3.r,
            targetG: p3.g,
            targetB: p3.b,
            achievedR: p3.r,
            achievedG: p3.g,
            achievedB: p3.b,
            recipe: recipe,
            deltaE: 0.0,
            isCleanWater: false
        )
    }

    /// Pre-renders a razor-sharp Display P3 circular gradient disc `CGImage` (`diameterPx × diameterPx`)
    /// with silky anti-aliased edge for zero-lag 120 Hz dragging.
    public nonisolated static func renderGradientDiscCGImage(
        diameterPx: Int = 320,
        mode: KidneyGradientMode,
        anchors: [KidneyHarmonyAnchor],
        baseRecipe: PigmentRecipeModel,
        catalog: [PigmentMetadata],
        customPigments: [Int: PigmentMetadata],
        paperP3: (r: Double, g: Double, b: Double),
        dilutionOffset: Double = 0.0
    ) -> CGImage? {
        let size = max(diameterPx, 64)
        let bytesPerRow = size * 4
        var rgba = [UInt8](repeating: 0, count: bytesPerRow * size)

        let half = Double(size) * 0.5
        let invHalf = 1.0 / max(half - 1.5, 1.0)
        let aaWidth = 1.6 * invHalf

        // Precompute anchor optical absorbances once for ultra-fast Harmony rendering
        let paperLin = (
            max(ReferenceImageModel.displayP3ToLinear(paperP3.r), 1e-4),
            max(ReferenceImageModel.displayP3ToLinear(paperP3.g), 1e-4),
            max(ReferenceImageModel.displayP3ToLinear(paperP3.b), 1e-4)
        )

        struct PrecomputedAnchor {
            let angle: Double
            let dR: Double
            let dG: Double
            let dB: Double
            let whiteFrac: Double
        }

        func opticalAbsorbance(for recipe: PigmentRecipeModel) -> (dR: Double, dG: Double, dB: Double, whiteFrac: Double) {
            let total = recipe.totalWeight
            guard total > 1e-4 else { return (0, 0, 0, 0) }
            var dR = 0.0
            var dG = 0.0
            var dB = 0.0
            var whiteFrac = 0.0
            for (slot, w) in recipe.slots.enumerated() where w > 1e-4 {
                let frac = Double(w / total)
                if slot == 13 {
                    whiteFrac += frac
                    continue
                }
                let meta: PigmentMetadata? = slot < catalog.count ? catalog[slot] : customPigments[slot]
                guard let meta else { continue }
                let pr = max(ReferenceImageModel.displayP3ToLinear(Double(meta.previewR)), 1e-4)
                let pg = max(ReferenceImageModel.displayP3ToLinear(Double(meta.previewG)), 1e-4)
                let pb = max(ReferenceImageModel.displayP3ToLinear(Double(meta.previewB)), 1e-4)
                dR += frac * max(-log(pr / paperLin.0), 0.0)
                dG += frac * max(-log(pg / paperLin.1), 0.0)
                dB += frac * max(-log(pb / paperLin.2), 0.0)
            }
            return (dR, dG, dB, whiteFrac)
        }

        let precomputedAnchors: [PrecomputedAnchor] = mode == .harmony
            ? anchors.map { anchor in
                let opt = opticalAbsorbance(for: anchor.recipe)
                return PrecomputedAnchor(
                    angle: anchor.angleRadians,
                    dR: opt.dR,
                    dG: opt.dG,
                    dB: opt.dB,
                    whiteFrac: opt.whiteFrac
                )
            }
            : []

        // Precompute Tone basis absorbances once
        let zeroOpt: (dR: Double, dG: Double, dB: Double, whiteFrac: Double) = (dR: 0.0, dG: 0.0, dB: 0.0, whiteFrac: 0.0)
        let effectiveToneBase = baseRecipe.isCleanWater ? PigmentRecipeModel.single(slot: 0, water: 0.65, load: 0.70) : baseRecipe
        let baseOpt = mode == .tone ? opticalAbsorbance(for: effectiveToneBase) : zeroOpt
        let coolOpt = mode == .tone ? opticalAbsorbance(for: PigmentRecipeModel(
            slots: {
                var s = Array(repeating: Float(0), count: PigmentRecipeModel.slotCount)
                s[7] = 0.62; s[0] = 0.38
                return s
            }(),
            water: 0.65, load: 0.72
        )) : zeroOpt
        let warmOpt = mode == .tone ? opticalAbsorbance(for: PigmentRecipeModel(
            slots: {
                var s = Array(repeating: Float(0), count: PigmentRecipeModel.slotCount)
                s[1] = 0.56; s[10] = 0.44
                return s
            }(),
            water: 0.65, load: 0.72
        )) : zeroOpt
        let coolShadowOpt = mode == .tone ? opticalAbsorbance(for: .single(slot: 11, water: 0.55, load: 0.85)) : zeroOpt
        let warmShadowOpt = mode == .tone ? opticalAbsorbance(for: .single(slot: 2, water: 0.55, load: 0.85)) : zeroOpt

        let shift = min(max(dilutionOffset.isFinite ? dilutionOffset : 0.0, -0.35), 0.35)

        for py in 0..<size {
            let ny = (Double(py) + 0.5 - half) * invHalf
            let rowOffset = py * bytesPerRow
            for px in 0..<size {
                let nx = (Double(px) + 0.5 - half) * invHalf
                let r = hypot(nx, ny)
                if r > 1.0 + aaWidth {
                    continue
                }

                let alpha: Double = if r >= 1.0 - aaWidth {
                    min(max((1.0 + aaWidth - r) / (2.0 * aaWidth), 0.0), 1.0)
                } else {
                    1.0
                }

                let clampedR = min(r, 1.0)
                let cnx = r > 1.0 ? nx / r : nx
                let cny = r > 1.0 ? ny / r : ny

                let rgb: (Float, Float, Float)
                switch mode {
                case .spectrum:
                    rgb = spectrumDisplayP3(nx: cnx, ny: cny, paperP3: paperP3, dilutionOffset: shift)

                case .harmony:
                    if precomputedAnchors.isEmpty {
                        rgb = spectrumDisplayP3(nx: cnx, ny: cny, paperP3: paperP3, dilutionOffset: shift)
                    } else {
                        let theta = atan2(cny, cnx)
                        let sigma = 0.42 + (1.0 - clampedR) * 0.72
                        let invTwoSigmaSq = 1.0 / (2.0 * sigma * sigma)
                        var sumW = 0.0
                        var dR = 0.0
                        var dG = 0.0
                        var dB = 0.0
                        var whiteF = 0.0
                        for a in precomputedAnchors {
                            var dt = theta - a.angle
                            if dt > .pi { dt -= .pi * 2.0 }
                            if dt < -.pi { dt += .pi * 2.0 }
                            let w = exp(-(dt * dt) * invTwoSigmaSq)
                            sumW += w
                            dR += w * a.dR
                            dG += w * a.dG
                            dB += w * a.dB
                            whiteF += w * a.whiteFrac
                        }
                        let invW = 1.0 / max(sumW, 1e-6)
                        dR *= invW; dG *= invW; dB *= invW; whiteF *= invW

                        let rEff = min(max(clampedR - shift * 0.50, 0.02), 1.0)
                        let water = min(max(0.88 - rEff * 0.46, 0.34), 0.92)
                        let load = min(max(0.24 + rEff * 0.72, 0.18), 0.96)
                        let conc = min(max(load * (1.58 - water * 0.58), 0.06), 2.15)
                        // Extra paper luminosity near dead center for airy translucent wash feel
                        let centerWaterLift = clampedR < 0.14 ? pow(1.0 - clampedR / 0.14, 1.8) * 0.72 : 0.0
                        let effConc = conc * (1.0 - centerWaterLift)
                        var rLin = paperLin.0 * exp(-dR * effConc)
                        var gLin = paperLin.1 * exp(-dG * effConc)
                        var bLin = paperLin.2 * exp(-dB * effConc)
                        if whiteF > 1e-4 {
                            let cover = min(whiteF * load * 0.90, 0.94)
                            rLin = rLin * (1.0 - cover) + 0.955 * cover
                            gLin = gLin * (1.0 - cover) + 0.952 * cover
                            bLin = bLin * (1.0 - cover) + 0.938 * cover
                        }
                        rgb = (
                            Float(ReferenceImageModel.linearToDisplayP3(rLin)),
                            Float(ReferenceImageModel.linearToDisplayP3(gLin)),
                            Float(ReferenceImageModel.linearToDisplayP3(bLin))
                        )
                    }

                case .tone:
                    var dR = baseOpt.dR
                    var dG = baseOpt.dG
                    var dB = baseOpt.dB
                    var whiteF = baseOpt.whiteFrac

                    let tempStrength = min(abs(cnx) * 0.44, 0.44)
                    if tempStrength > 1e-4 {
                        let keep = 1.0 - tempStrength
                        let shiftOpt = cnx < 0 ? coolOpt : warmOpt
                        dR = dR * keep + shiftOpt.dR * tempStrength
                        dG = dG * keep + shiftOpt.dG * tempStrength
                        dB = dB * keep + shiftOpt.dB * tempStrength
                        whiteF *= keep
                    }

                    let valueAxis = min(max(cny - shift * 0.65, -1.0), 1.0)
                    if valueAxis > 0.12 {
                        let shadowMix = min((valueAxis - 0.12) / 0.88 * 0.36, 0.36)
                        let keep = 1.0 - shadowMix
                        let warmFrac = min(max((cnx + 1.0) * 0.5, 0.0), 1.0)
                        let sR = warmShadowOpt.dR * warmFrac + coolShadowOpt.dR * (1.0 - warmFrac)
                        let sG = warmShadowOpt.dG * warmFrac + coolShadowOpt.dG * (1.0 - warmFrac)
                        let sB = warmShadowOpt.dB * warmFrac + coolShadowOpt.dB * (1.0 - warmFrac)
                        dR = dR * keep + sR * shadowMix
                        dG = dG * keep + sG * shadowMix
                        dB = dB * keep + sB * shadowMix
                        whiteF *= keep
                    }

                    let baseWater = Double(effectiveToneBase.water)
                    let baseLoad = Double(effectiveToneBase.load)
                    let water: Double
                    let load: Double
                    if valueAxis < 0 {
                        let lift = -valueAxis
                        water = baseWater + (0.92 - baseWater) * lift
                        load = baseLoad + (0.16 - baseLoad) * lift
                    } else {
                        let deepen = valueAxis
                        water = baseWater + (0.34 - baseWater) * deepen
                        load = baseLoad + (0.96 - baseLoad) * deepen
                    }
                    let conc = min(max(load * (1.58 - water * 0.58), 0.14), 2.15)
                    var rLin = paperLin.0 * exp(-dR * conc)
                    var gLin = paperLin.1 * exp(-dG * conc)
                    var bLin = paperLin.2 * exp(-dB * conc)
                    if whiteF > 1e-4 {
                        let cover = min(whiteF * load * 0.90, 0.94)
                        rLin = rLin * (1.0 - cover) + 0.955 * cover
                        gLin = gLin * (1.0 - cover) + 0.952 * cover
                        bLin = bLin * (1.0 - cover) + 0.938 * cover
                    }
                    rgb = (
                        Float(ReferenceImageModel.linearToDisplayP3(rLin)),
                        Float(ReferenceImageModel.linearToDisplayP3(gLin)),
                        Float(ReferenceImageModel.linearToDisplayP3(bLin))
                    )
                }

                let idx = rowOffset + px * 4
                // Premultiplied RGBA8 in Display P3
                rgba[idx] = UInt8(min(max((Double(rgb.0) * alpha * 255.0).rounded(), 0.0), 255.0))
                rgba[idx + 1] = UInt8(min(max((Double(rgb.1) * alpha * 255.0).rounded(), 0.0), 255.0))
                rgba[idx + 2] = UInt8(min(max((Double(rgb.2) * alpha * 255.0).rounded(), 0.0), 255.0))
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
