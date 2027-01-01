import CAvppEngine
import Foundation
import Observation

// MARK: - Curated 20-Instrument Medium, Category & Tool Catalog

public enum MediumFamily: String, CaseIterable, Identifiable, Sendable {
    case watercolor
    case graphite
    /// Masking fluid and its rubber pickup: reserve paper whites without painting (ADR-0009).
    case masking

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .watercolor: StudioL10n.string("Acuarela")
        case .graphite: StudioL10n.string("Grafito y Secos")
        case .masking: StudioL10n.string("Reserva")
        }
    }
}

public enum ToolCategoryChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case watercolor = 0
    case gouacheInk = 1
    case dryMedia = 2
    case masking = 3

    public var id: UInt32 { rawValue }

    public var label: String {
        switch self {
        case .watercolor: StudioL10n.string("Acuarela")
        case .gouacheInk: StudioL10n.string("Gouache y Tinta")
        case .dryMedia: StudioL10n.string("Grafito y Secos")
        case .masking: StudioL10n.string("Reserva")
        }
    }

    public var shortLabel: String {
        switch self {
        case .watercolor: StudioL10n.string("Acuarela")
        case .gouacheInk: StudioL10n.string("Gouache/Tinta")
        case .dryMedia: StudioL10n.string("Secos")
        case .masking: StudioL10n.string("Reserva")
        }
    }

    public var symbolName: String {
        switch self {
        case .watercolor: "drop.fill"
        case .gouacheInk: "paintbrush.fill"
        case .dryMedia: "pencil"
        case .masking: "drop.halffull"
        }
    }

    public var tools: [ToolChoice] {
        switch self {
        case .watercolor: ToolChoice.watercolorTools
        case .gouacheInk: ToolChoice.gouacheInkTools
        case .dryMedia: ToolChoice.dryMediaTools
        case .masking: ToolChoice.maskingTools
        }
    }
}

public enum ToolChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case watercolorRound = 0
    case waterBrush = 1
    case absorbentSponge = 2
    case watercolorMop = 3
    case watercolorFlat = 4
    case watercolorLiner = 5
    case graphite2H = 6
    case graphite2B = 7
    case graphite6B = 8
    case kneadedEraser = 9
    case watercolorFilbert = 10
    case watercolorFan = 11
    case watercolorDryBristle = 12
    case watercolorSplatter = 13
    case gouacheOpaque = 14
    case sumiCalligraphy = 15
    case dipPenInk = 16
    case willowCharcoal = 17
    case maskingFluid = 18
    case maskRemover = 19

    public static let watercolorTools: [ToolChoice] = [
        .watercolorRound,
        .watercolorMop,
        .watercolorFlat,
        .watercolorLiner,
        .watercolorFilbert,
        .watercolorFan,
        .watercolorDryBristle,
        .watercolorSplatter,
        .waterBrush,
        .absorbentSponge,
    ]

    public static let gouacheInkTools: [ToolChoice] = [
        .gouacheOpaque,
        .sumiCalligraphy,
        .dipPenInk,
    ]

    public static let dryMediaTools: [ToolChoice] = [
        .graphite2H,
        .graphite2B,
        .graphite6B,
        .willowCharcoal,
        .kneadedEraser,
    ]

    /// Masking fluid (liquid latex) and its rubber-cement pickup (ADR-0009).
    public static let maskingTools: [ToolChoice] = [
        .maskingFluid,
        .maskRemover,
    ]

    /// Legacy alias kept for source compatibility with existing callers/tests.
    public static let graphiteTools: [ToolChoice] = dryMediaTools

    /// Quick 6-favorite studio dock (keys `1`…`6`).
    public static let favoriteStudioTools: [ToolChoice] = [
        .watercolorRound,
        .watercolorMop,
        .watercolorFan,
        .gouacheOpaque,
        .graphite2B,
        .willowCharcoal,
    ]

    public var id: UInt32 { rawValue }

    public var category: ToolCategoryChoice {
        switch self {
        case .gouacheOpaque, .sumiCalligraphy, .dipPenInk:
            .gouacheInk
        case .graphite2H, .graphite2B, .graphite6B, .willowCharcoal, .kneadedEraser:
            .dryMedia
        case .maskingFluid, .maskRemover:
            .masking
        default:
            .watercolor
        }
    }

    public var medium: MediumFamily {
        switch self {
        case .graphite2H, .graphite2B, .graphite6B, .willowCharcoal, .kneadedEraser:
            .graphite
        case .maskingFluid, .maskRemover:
            .masking
        default:
            .watercolor
        }
    }

    public var isDryMedia: Bool { medium == .graphite }
    public var isGraphite: Bool { isDryMedia }
    /// Masking fluid or its pickup: no water, no pigment, edits only the reserve channel.
    public var isMasking: Bool { medium == .masking }

    public var usesWater: Bool {
        !isDryMedia && !isMasking && self != .absorbentSponge
    }

    public var usesPigmentLoad: Bool {
        !isDryMedia && !isMasking && self != .waterBrush && self != .absorbentSponge
    }

    public var name: String {
        switch self {
        case .watercolorRound: StudioL10n.string("Pincel Redondo")
        case .watercolorMop: StudioL10n.string("Mopa / Aguada")
        case .watercolorFlat: StudioL10n.string("Pincel Plano")
        case .watercolorLiner: StudioL10n.string("Delineador")
        case .watercolorFilbert: StudioL10n.string("Lengua de Gato")
        case .watercolorFan: StudioL10n.string("Abanico")
        case .watercolorDryBristle: StudioL10n.string("Cerda Seca")
        case .watercolorSplatter: StudioL10n.string("Salpicadura")
        case .waterBrush: StudioL10n.string("Pincel de Agua")
        case .absorbentSponge: StudioL10n.string("Esponja Porosa")
        case .gouacheOpaque: StudioL10n.string("Gouache Cubriente")
        case .sumiCalligraphy: StudioL10n.string("Pincel Sumi")
        case .dipPenInk: StudioL10n.string("Plumilla de Tinta")
        case .graphite2H: StudioL10n.string("Lápiz 2H")
        case .graphite2B: StudioL10n.string("Lápiz 2B")
        case .graphite6B: StudioL10n.string("Lápiz 6B")
        case .willowCharcoal: StudioL10n.string("Carboncillo Natural")
        case .kneadedEraser: StudioL10n.string("Borrador Moldeable")
        case .maskingFluid: StudioL10n.string("Fluido de Enmascarar")
        case .maskRemover: StudioL10n.string("Goma de Enmascarar")
        }
    }

    public var shortName: String {
        switch self {
        case .watercolorRound: StudioL10n.string("Redondo")
        case .watercolorMop: StudioL10n.string("Mopa")
        case .watercolorFlat: StudioL10n.string("Plano")
        case .watercolorLiner: StudioL10n.string("Delineador")
        case .watercolorFilbert: StudioL10n.string("Lengua")
        case .watercolorFan: StudioL10n.string("Abanico")
        case .watercolorDryBristle: StudioL10n.string("Cerda Seca")
        case .watercolorSplatter: StudioL10n.string("Salpicadura")
        case .waterBrush: StudioL10n.string("Agua")
        case .absorbentSponge: StudioL10n.string("Esponja")
        case .gouacheOpaque: StudioL10n.string("Gouache")
        case .sumiCalligraphy: StudioL10n.string("Sumi")
        case .dipPenInk: StudioL10n.string("Plumilla")
        case .graphite2H: "2H"
        case .graphite2B: "2B"
        case .graphite6B: "6B"
        case .willowCharcoal: StudioL10n.string("Carboncillo")
        case .kneadedEraser: StudioL10n.string("Borrador")
        case .maskingFluid: StudioL10n.string("Enmascarar")
        case .maskRemover: StudioL10n.string("Goma")
        }
    }

    public var compactChipLabel: String {
        switch self {
        case .willowCharcoal: StudioL10n.string("Carbón")
        case .kneadedEraser: StudioL10n.string("Borrador")
        default: shortName
        }
    }

    public var subtitle: String {
        switch self {
        case .watercolorRound: StudioL10n.string("Marta natural · punta fina y vientre equilibrado")
        case .watercolorMop: StudioL10n.string("Pelo de ardilla · gran carga para cielos y lavados")
        case .watercolorFlat: StudioL10n.string("Cincel angular · aristas nítidas y arquitectura")
        case .watercolorLiner: StudioL10n.string("Rigger largo · líneas finas y detalles botánicos")
        case .watercolorFilbert: StudioL10n.string("Punta almendrada · pétalos y veladuras suaves")
        case .watercolorFan: StudioL10n.string("Cerdas separadas · follaje, hierba y reflejos")
        case .watercolorDryBristle: StudioL10n.string("Pincel seco rugoso · atrapa las crestas del algodón")
        case .watercolorSplatter: StudioL10n.string("Gotas y rocío húmedo · textura orgánica libre")
        case .waterBrush: StudioL10n.string("Agua limpia · rehumedece, funde y crea floraciones")
        case .absorbentSponge: StudioL10n.string("Esponja marina · levanta charcos, nubes y luces")
        case .gouacheOpaque: StudioL10n.string("Cuerpo cremoso y mate · cubre sobre veladuras secas")
        case .sumiCalligraphy: StudioL10n.string("Tinta oriental · gran contraste y barrido seco veloz")
        case .dipPenInk: StudioL10n.string("Acero fino · trazo nítido con mordida capilar sutil")
        case .graphite2H: StudioL10n.string("Mina dura · encaje fino bajo veladuras de acuarela")
        case .graphite2B: StudioL10n.string("Grafito equilibrado · sombreado expresivo y grano")
        case .graphite6B: StudioL10n.string("Mina blanda oscura · bruñido satinado al presionar")
        case .willowCharcoal: StudioL10n.string("Sauce carbonizado · negro mate aterciopelado y grano")
        case .kneadedEraser: StudioL10n.string("Goma maleable · levanta solo grafito y carboncillo")
        case .maskingFluid: StudioL10n.string("Látex líquido · reserva los blancos del papel")
        case .maskRemover: StudioL10n.string("Crepé de caucho · retira la reserva y deja ver el papel")
        }
    }

    public var symbolName: String {
        switch self {
        case .watercolorRound: "paintbrush.pointed.fill"
        case .watercolorMop: "cloud.fill"
        case .watercolorFlat: "rectangle.portrait.tophalf.filled"
        case .watercolorLiner: "pencil.tip"
        case .watercolorFilbert: "leaf.fill"
        case .watercolorFan: "rays"
        case .watercolorDryBristle: "scribble"
        case .watercolorSplatter: "sparkles"
        case .waterBrush: "drop.fill"
        case .absorbentSponge: "rectangle.dashed"
        case .gouacheOpaque: "paintbrush.fill"
        case .sumiCalligraphy: "signature"
        case .dipPenInk: "pencil.and.outline"
        case .graphite2H: "pencil.line"
        case .graphite2B: "pencil"
        case .graphite6B: "scribble.variable"
        case .willowCharcoal: "flame.fill"
        case .kneadedEraser: "eraser.fill"
        case .maskingFluid: "drop.halffull"
        case .maskRemover: "eraser.line.dashed"
        }
    }

    public var defaultSize: Float {
        switch self {
        case .watercolorRound: 48.0
        case .watercolorMop: 120.0
        case .watercolorFlat: 64.0
        case .watercolorLiner: 14.0
        case .watercolorFilbert: 56.0
        case .watercolorFan: 92.0
        case .watercolorDryBristle: 68.0
        case .watercolorSplatter: 96.0
        case .waterBrush: 60.0
        case .absorbentSponge: 84.0
        case .gouacheOpaque: 52.0
        case .sumiCalligraphy: 38.0
        case .dipPenInk: 9.0
        case .graphite2H: 6.0
        case .graphite2B: 10.0
        case .graphite6B: 18.0
        case .willowCharcoal: 26.0
        case .kneadedEraser: 36.0
        case .maskingFluid: 22.0
        case .maskRemover: 40.0
        }
    }

    public var minSize: Float {
        switch self {
        case .watercolorRound: 6.0
        case .watercolorMop: 24.0
        case .watercolorFlat: 10.0
        case .watercolorLiner: 3.0
        case .watercolorFilbert: 10.0
        case .watercolorFan: 22.0
        case .watercolorDryBristle: 14.0
        case .watercolorSplatter: 24.0
        case .waterBrush: 8.0
        case .absorbentSponge: 14.0
        case .gouacheOpaque: 8.0
        case .sumiCalligraphy: 6.0
        case .dipPenInk: 2.0
        case .graphite2H: 2.0
        case .graphite2B: 2.5
        case .graphite6B: 3.0
        case .willowCharcoal: 5.0
        case .kneadedEraser: 6.0
        case .maskingFluid: 3.0
        case .maskRemover: 6.0
        }
    }

    public var maxSize: Float {
        switch self {
        case .watercolorRound: 260.0
        case .watercolorMop: 320.0
        case .watercolorFlat: 280.0
        case .watercolorLiner: 72.0
        case .watercolorFilbert: 260.0
        case .watercolorFan: 300.0
        case .watercolorDryBristle: 280.0
        case .watercolorSplatter: 320.0
        case .waterBrush: 300.0
        case .absorbentSponge: 300.0
        case .gouacheOpaque: 260.0
        case .sumiCalligraphy: 220.0
        case .dipPenInk: 36.0
        case .graphite2H: 48.0
        case .graphite2B: 72.0
        case .graphite6B: 110.0
        case .willowCharcoal: 160.0
        case .kneadedEraser: 160.0
        case .maskingFluid: 180.0
        case .maskRemover: 220.0
        }
    }

    public var defaultWater: Float {
        switch self {
        case .watercolorRound: 0.65
        case .watercolorMop: 0.84
        case .watercolorFlat: 0.58
        case .watercolorLiner: 0.54
        case .watercolorFilbert: 0.68
        case .watercolorFan: 0.48
        case .watercolorDryBristle: 0.14
        case .watercolorSplatter: 0.82
        case .waterBrush: 0.78
        case .absorbentSponge: 0.0
        case .gouacheOpaque: 0.32
        case .sumiCalligraphy: 0.56
        case .dipPenInk: 0.36
        case .graphite2H, .graphite2B, .graphite6B, .willowCharcoal, .kneadedEraser: 0.0
        case .maskingFluid, .maskRemover: 0.0
        }
    }

    public var defaultLoad: Float {
        switch self {
        case .watercolorRound: 0.72
        case .watercolorMop: 0.58
        case .watercolorFlat: 0.76
        case .watercolorLiner: 0.86
        case .watercolorFilbert: 0.68
        case .watercolorFan: 0.78
        case .watercolorDryBristle: 0.82
        case .watercolorSplatter: 0.76
        case .waterBrush: 0.0
        case .absorbentSponge: 0.0
        case .gouacheOpaque: 0.94
        case .sumiCalligraphy: 0.96
        case .dipPenInk: 0.98
        case .graphite2H: 0.52
        case .graphite2B: 0.74
        case .graphite6B: 0.92
        case .willowCharcoal: 0.98
        case .kneadedEraser: 0.0
        case .maskingFluid, .maskRemover: 0.0
        }
    }

    public var cursorBaseAspect: Double {
        switch self {
        case .watercolorMop: 1.08
        case .watercolorFlat: 3.2
        case .watercolorLiner: 1.15
        case .watercolorFilbert: 1.85
        case .watercolorFan: 3.6
        case .watercolorDryBristle: 2.1
        case .absorbentSponge: 1.12
        case .gouacheOpaque: 1.35
        case .sumiCalligraphy: 1.25
        case .dipPenInk: 1.30
        case .graphite6B: 1.05
        case .willowCharcoal: 1.25
        case .kneadedEraser: 1.15
        default: 1.0
        }
    }

    public var ffiValue: UInt32 {
        switch self {
        case .watercolorRound: UInt32(AvppToolKind_WatercolorRound.rawValue)
        case .waterBrush: UInt32(AvppToolKind_WaterBrush.rawValue)
        case .absorbentSponge: UInt32(AvppToolKind_AbsorbentSponge.rawValue)
        case .watercolorMop: UInt32(AvppToolKind_WatercolorMop.rawValue)
        case .watercolorFlat: UInt32(AvppToolKind_WatercolorFlat.rawValue)
        case .watercolorLiner: UInt32(AvppToolKind_WatercolorLiner.rawValue)
        case .graphite2H: UInt32(AvppToolKind_Graphite2H.rawValue)
        case .graphite2B: UInt32(AvppToolKind_Graphite2B.rawValue)
        case .graphite6B: UInt32(AvppToolKind_Graphite6B.rawValue)
        case .kneadedEraser: UInt32(AvppToolKind_KneadedEraser.rawValue)
        case .watercolorFilbert: UInt32(AvppToolKind_WatercolorFilbert.rawValue)
        case .watercolorFan: UInt32(AvppToolKind_WatercolorFan.rawValue)
        case .watercolorDryBristle: UInt32(AvppToolKind_WatercolorDryBristle.rawValue)
        case .watercolorSplatter: UInt32(AvppToolKind_WatercolorSplatter.rawValue)
        case .gouacheOpaque: UInt32(AvppToolKind_GouacheOpaque.rawValue)
        case .sumiCalligraphy: UInt32(AvppToolKind_SumiCalligraphy.rawValue)
        case .dipPenInk: UInt32(AvppToolKind_DipPenInk.rawValue)
        case .willowCharcoal: UInt32(AvppToolKind_WillowCharcoal.rawValue)
        case .maskingFluid: UInt32(AvppToolKind_MaskingFluid.rawValue)
        case .maskRemover: UInt32(AvppToolKind_MaskRemover.rawValue)
        }
    }
}

/// Fine-grained brush dynamics configurable from the compact Brush Dynamics popover.
public struct BrushDynamicsModel: Equatable, Codable, Sendable {
    public static let `default` = BrushDynamicsModel()

    public var opacity: Float
    public var flow: Float
    public var granulationBoost: Float
    public var spacingScale: Float
    public var jitter: Float

    public init(
        opacity: Float = 1.0,
        flow: Float = 1.0,
        granulationBoost: Float = 0.0,
        spacingScale: Float = 1.0,
        jitter: Float = 0.0
    ) {
        self.opacity = Self.clamp(opacity, fallback: 1.0, lo: 0.05, hi: 1.0)
        self.flow = Self.clamp(flow, fallback: 1.0, lo: 0.10, hi: 1.0)
        self.granulationBoost = Self.clamp(granulationBoost, fallback: 0.0, lo: 0.0, hi: 1.0)
        self.spacingScale = Self.clamp(spacingScale, fallback: 1.0, lo: 0.40, hi: 2.50)
        self.jitter = Self.clamp(jitter, fallback: 0.0, lo: 0.0, hi: 1.0)
    }

    public init(cValue: AvppBrushDynamicsC) {
        self.init(
            opacity: cValue.opacity,
            flow: cValue.flow,
            granulationBoost: cValue.granulation_boost,
            spacingScale: cValue.spacing_scale,
            jitter: cValue.jitter
        )
    }

    private static func clamp(_ v: Float, fallback: Float, lo: Float, hi: Float) -> Float {
        v.isFinite ? min(max(v, lo), hi) : fallback
    }

    public var sanitized: BrushDynamicsModel {
        BrushDynamicsModel(
            opacity: opacity,
            flow: flow,
            granulationBoost: granulationBoost,
            spacingScale: spacingScale,
            jitter: jitter
        )
    }

    public var isDefault: Bool {
        abs(opacity - 1.0) < 1e-3
            && abs(flow - 1.0) < 1e-3
            && abs(granulationBoost) < 1e-3
            && abs(spacingScale - 1.0) < 1e-3
            && abs(jitter) < 1e-3
    }

    public var ffiValue: AvppBrushDynamicsC {
        let s = sanitized
        return AvppBrushDynamicsC(
            opacity: s.opacity,
            flow: s.flow,
            granulation_boost: s.granulationBoost,
            spacing_scale: s.spacingScale,
            jitter: s.jitter
        )
    }
}

public struct ToolMemory: Equatable, Codable, Sendable {
    public var size: Float
    public var water: Float
    public var load: Float
    public var dynamics: BrushDynamicsModel

    public init(
        size: Float,
        water: Float,
        load: Float,
        dynamics: BrushDynamicsModel = .default
    ) {
        self.size = size
        self.water = water
        self.load = load
        self.dynamics = dynamics.sanitized
    }
}

// MARK: - Stabilization, Pressure Spline & Input Enums

public enum StabilizationChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case directOneEuro = 0
    case smoothCircular = 1

    public var id: UInt32 { rawValue }

    public var label: String {
        switch self {
        case .directOneEuro: StudioL10n.string("Directo 1€")
        case .smoothCircular: StudioL10n.string("Suave")
        }
    }

    public var ffiValue: UInt32 {
        switch self {
        case .directOneEuro: UInt32(AvppStabilizationMode_DirectOneEuro.rawValue)
        case .smoothCircular: UInt32(AvppStabilizationMode_SmoothCircular.rawValue)
        }
    }
}

public enum PressurePresetChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case soft = 0
    case balanced = 1
    case firm = 2

    public var id: UInt32 { rawValue }

    public var label: String {
        switch self {
        case .soft: StudioL10n.string("Suave")
        case .balanced: StudioL10n.string("Equilibrada")
        case .firm: StudioL10n.string("Firme")
        }
    }

    public var ffiValue: UInt32 {
        switch self {
        case .soft: UInt32(AvppPressurePreset_Soft.rawValue)
        case .balanced: UInt32(AvppPressurePreset_Balanced.rawValue)
        case .firm: UInt32(AvppPressurePreset_Firm.rawValue)
        }
    }
}

public struct PressureSplineState: Equatable, Sendable {
    public var p1x: Float
    public var p1y: Float
    public var p2x: Float
    public var p2y: Float
    public var deadzone: Float

    public init(
        p1x: Float = 0.33,
        p1y: Float = 0.33,
        p2x: Float = 0.66,
        p2y: Float = 0.66,
        deadzone: Float = 0.02
    ) {
        self.p1x = p1x
        self.p1y = p1y
        self.p2x = p2x
        self.p2y = p2y
        self.deadzone = deadzone
    }

    public static func fromPreset(_ preset: PressurePresetChoice, deadzone: Float = 0.02) -> PressureSplineState {
        switch preset {
        case .soft:
            PressureSplineState(p1x: 0.25, p1y: 0.39, p2x: 0.65, p2y: 0.80, deadzone: deadzone)
        case .balanced:
            PressureSplineState(p1x: 0.33, p1y: 0.33, p2x: 0.66, p2y: 0.66, deadzone: deadzone)
        case .firm:
            PressureSplineState(p1x: 0.42, p1y: 0.22, p2x: 0.76, p2y: 0.60, deadzone: deadzone)
        }
    }

    public func evaluate(at raw: Float) -> Float {
        let p = min(max(raw, 0.0), 1.0)
        if p <= deadzone { return 0.0 }
        let denom = max(1.0 - deadzone, 1e-5)
        let norm = min(max((p - deadzone) / denom, 0.0), 1.0)
        let x1 = min(max(p1x, 0.02), 0.90)
        let y1 = min(max(p1y, 0.0), 1.0)
        let x2 = min(max(p2x, x1 + 0.02), 0.98)
        let y2 = min(max(p2y, 0.0), 1.0)

        var lo: Float = 0.0
        var hi: Float = 1.0
        for _ in 0..<12 {
            let t = 0.5 * (lo + hi)
            let mt = 1.0 - t
            let x = 3.0 * mt * mt * t * x1 + 3.0 * mt * t * t * x2 + t * t * t
            if x < norm {
                lo = t
            } else {
                hi = t
            }
        }
        let t = 0.5 * (lo + hi)
        let mt = 1.0 - t
        return min(max(3.0 * mt * mt * t * y1 + 3.0 * mt * t * t * y2 + t * t * t, 0.0), 1.0)
    }
}

public enum StrokePhaseChoice: Sendable {
    case down
    case move
    case up
    case hover
    case cancel

    public var ffiValue: UInt8 {
        switch self {
        case .down: UInt8(AvppStrokePhase_Down.rawValue)
        case .move: UInt8(AvppStrokePhase_Move.rawValue)
        case .up: UInt8(AvppStrokePhase_Up.rawValue)
        case .hover: UInt8(AvppStrokePhase_Hover.rawValue)
        case .cancel: UInt8(AvppStrokePhase_Cancel.rawValue)
        }
    }
}

public enum PointerKindChoice: Sendable {
    case pen
    case eraser
    case mouse
    case trackpad

    public var isStylus: Bool {
        self == .pen || self == .eraser
    }

    public var ffiValue: UInt8 {
        switch self {
        case .pen: UInt8(AvppPointerKind_Pen.rawValue)
        case .eraser: UInt8(AvppPointerKind_Eraser.rawValue)
        case .mouse: UInt8(AvppPointerKind_Mouse.rawValue)
        case .trackpad: UInt8(AvppPointerKind_Trackpad.rawValue)
        }
    }
}

// MARK: - BrushSettingsStore

/// Dedicated `@MainActor @Observable` store owning tool selection, favorites, per-tool memory,
/// brush dynamics, stabilization, pressure spline curves, and debounced `UserDefaults` persistence.
@MainActor
@Observable
public final class BrushSettingsStore {
    public static let minBrushSize: Float = 2.0
    public static let maxBrushSize: Float = 320.0
    public static let maxFavoriteTools: Int = 6

    private static let dryBrushFrictionMinSpacing: Float = 1.38
    private static let dryBrushFrictionMinJitter: Float = 0.24
    private static let favoriteToolsDefaultsKey = "avpp.favoriteTools"
    static let toolMemoriesDefaultsKey = "avpp.toolMemoriesV2"

    @ObservationIgnored
    private let engineBridge: EngineBridge

    @ObservationIgnored
    private let userDefaults: UserDefaults

    @ObservationIgnored
    private let toolMemoryDebounceInterval: Duration

    @ObservationIgnored
    private var toolMemoryPersistTask: Task<Void, Never>?

    @ObservationIgnored
    private var hasPendingToolMemoryPersistence: Bool = false

    @ObservationIgnored
    private var suppressToolMemoryPersistence: Bool = false

    /// Set to `true` during high-frequency continuous drags (e.g. Option+drag brush sizing at
    /// 120–240 Hz) so tool-memory changes mark dirty without cancelling/spawning a debounce
    /// `Task` on every pointer event; setting back to `false` schedules a single debounced write.
    @ObservationIgnored
    public var isInteractiveBrushAdjustmentActive: Bool = false {
        didSet {
            if oldValue && !isInteractiveBrushAdjustmentActive && hasPendingToolMemoryPersistence {
                scheduleToolMemoryPersistence()
            }
        }
    }

    @ObservationIgnored
    private var preFrictionDynamicsByTool: [ToolChoice: (spacingScale: Float, jitter: Float)] = [:]

    @ObservationIgnored
    public var onBrushVisualChanged: (() -> Void)?

    @ObservationIgnored
    public var onWaterChanged: ((Float) -> Void)?

    @ObservationIgnored
    public var onLoadChanged: ((Float) -> Void)?

    @ObservationIgnored
    public var onToolSelected: ((ToolChoice) -> Void)?

    @ObservationIgnored
    public var onToast: ((_ message: String, _ detail: String?) -> Void)?

    public var selectedTool: ToolChoice = .watercolorRound
    public var lastWatercolorPaintTool: ToolChoice = .watercolorRound
    public var recentTools: [ToolChoice] = [.watercolorRound, .watercolorMop, .graphite2B]
    public var favoriteTools: [ToolChoice] = ToolChoice.favoriteStudioTools
    private var toolMemories: [ToolChoice: ToolMemory]
    public internal(set) var customBrushes: [CustomBrush] = [] {
        didSet {
            guard oldValue != customBrushes, let data = try? JSONEncoder().encode(customBrushes) else { return }
            userDefaults.set(data, forKey: Self.customBrushesDefaultsKey)
        }
    }
    public var stylusEraserActive: Bool = false
    public var liveStylusPressure: Float = 0.0

    public var brushDynamics: BrushDynamicsModel = .default {
        didSet {
            let clean = brushDynamics.sanitized
            if clean != brushDynamics {
                brushDynamics = clean
                return
            }
            toolMemories[selectedTool]?.dynamics = clean
            if !suppressToolMemoryPersistence {
                scheduleToolMemoryPersistence()
            }
            engineBridge.setBrushDynamics(clean)
        }
    }

    public var brushSize: Float = 48.0 {
        didSet {
            let lo = selectedTool.minSize
            let hi = selectedTool.maxSize
            let clamped = min(max(brushSize, lo), hi)
            if clamped != brushSize {
                brushSize = clamped
                return
            }
            toolMemories[selectedTool]?.size = clamped
            if !suppressToolMemoryPersistence {
                scheduleToolMemoryPersistence()
            }
            engineBridge.setBrushSize(clamped)
            onBrushVisualChanged?()
        }
    }

    public var brushWater: Float = 0.65 {
        didSet {
            let clamped = min(max(brushWater, 0.0), 1.0)
            if clamped != brushWater {
                brushWater = clamped
                return
            }
            toolMemories[selectedTool]?.water = clamped
            if !suppressToolMemoryPersistence {
                scheduleToolMemoryPersistence()
            }
            onWaterChanged?(clamped)
            engineBridge.setBrushWater(clamped)
        }
    }

    public var brushLoad: Float = 0.72 {
        didSet {
            let clamped = min(max(brushLoad, 0.0), 1.0)
            if clamped != brushLoad {
                brushLoad = clamped
                return
            }
            toolMemories[selectedTool]?.load = clamped
            if !suppressToolMemoryPersistence {
                scheduleToolMemoryPersistence()
            }
            onLoadChanged?(clamped)
            engineBridge.setBrushLoad(clamped)
        }
    }

    public var stabilization: StabilizationChoice = .directOneEuro {
        didSet { engineBridge.setStabilization(stabilization) }
    }

    public var pressurePreset: PressurePresetChoice = .balanced
    public var pressureSpline: PressureSplineState = .fromPreset(.balanced)

    public init(
        engineBridge: EngineBridge = EngineBridge(),
        userDefaults: UserDefaults = .standard,
        toolMemoryDebounceInterval: Duration = .milliseconds(275)
    ) {
        self.engineBridge = engineBridge
        self.userDefaults = userDefaults
        self.toolMemoryDebounceInterval = toolMemoryDebounceInterval

        let loadedMemories = Self.loadToolMemories(from: userDefaults)
        self.toolMemories = loadedMemories
        self.favoriteTools = Self.loadFavoriteTools(from: userDefaults)
        self.customBrushes = Self.loadCustomBrushes(from: userDefaults)

        self.suppressToolMemoryPersistence = true
        if let initialMemory = loadedMemories[self.selectedTool] {
            self.brushSize = initialMemory.size
            self.brushWater = initialMemory.water
            self.brushLoad = initialMemory.load
            self.brushDynamics = initialMemory.dynamics
        }
        self.suppressToolMemoryPersistence = false
    }

    // MARK: - Persistence

    private static func defaultToolMemories() -> [ToolChoice: ToolMemory] {
        var memories: [ToolChoice: ToolMemory] = [:]
        for tool in ToolChoice.allCases {
            memories[tool] = ToolMemory(
                size: tool.defaultSize,
                water: tool.defaultWater,
                load: tool.defaultLoad,
                dynamics: .default
            )
        }
        return memories
    }

    private static func loadToolMemories(from defaults: UserDefaults) -> [ToolChoice: ToolMemory] {
        var memories = defaultToolMemories()
        guard let data = defaults.data(forKey: toolMemoriesDefaultsKey),
              let decoded = try? JSONDecoder().decode([String: ToolMemory].self, from: data) else {
            return memories
        }
        for (rawKey, stored) in decoded {
            guard let rawInt = UInt32(rawKey), let tool = ToolChoice(rawValue: rawInt) else { continue }
            let cleanSize = stored.size.isFinite
                ? min(max(stored.size, tool.minSize), tool.maxSize)
                : tool.defaultSize
            let cleanWater = stored.water.isFinite
                ? min(max(stored.water, 0.0), 1.0)
                : tool.defaultWater
            let cleanLoad = stored.load.isFinite
                ? min(max(stored.load, 0.0), 1.0)
                : tool.defaultLoad
            memories[tool] = ToolMemory(
                size: cleanSize,
                water: cleanWater,
                load: cleanLoad,
                dynamics: stored.dynamics.sanitized
            )
        }
        return memories
    }

    /// Schedules a debounced JSON write of per-tool memories so high-frequency slider drags
    /// coalesce cleanly into a single `UserDefaults` write.
    /// Captures `self` strongly for the short debounce window (cleared immediately on flush or
    /// cancellation) so an imminent owner release never silently drops unsaved tool memories.
    private func scheduleToolMemoryPersistence() {
        hasPendingToolMemoryPersistence = true
        guard !isInteractiveBrushAdjustmentActive else { return }
        toolMemoryPersistTask?.cancel()
        let delay = toolMemoryDebounceInterval
        toolMemoryPersistTask = Task {
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self.flushPendingToolMemoryPersistence()
        }
    }

    /// Immediately writes any pending debounced tool-memory changes to `UserDefaults`.
    public func flushPendingToolMemoryPersistence() {
        toolMemoryPersistTask?.cancel()
        toolMemoryPersistTask = nil
        guard hasPendingToolMemoryPersistence else { return }
        hasPendingToolMemoryPersistence = false
        persistToolMemoriesNow()
    }

    public func persistToolMemoriesNow() {
        toolMemoryPersistTask?.cancel()
        toolMemoryPersistTask = nil
        hasPendingToolMemoryPersistence = false
        var encoded: [String: ToolMemory] = [:]
        encoded.reserveCapacity(toolMemories.count)
        for (tool, memory) in toolMemories {
            encoded[String(tool.rawValue)] = memory
        }
        if let data = try? JSONEncoder().encode(encoded) {
            userDefaults.set(data, forKey: Self.toolMemoriesDefaultsKey)
        }
    }

    private static func loadFavoriteTools(from defaults: UserDefaults) -> [ToolChoice] {
        guard let stored = defaults.array(forKey: favoriteToolsDefaultsKey) as? [Int] else {
            return ToolChoice.favoriteStudioTools
        }
        var seen = Set<ToolChoice>()
        var decoded: [ToolChoice] = []
        for raw in stored where raw >= 0 {
            if let tool = ToolChoice(rawValue: UInt32(raw)), !seen.contains(tool) {
                seen.insert(tool)
                decoded.append(tool)
                if decoded.count == maxFavoriteTools {
                    break
                }
            }
        }
        return decoded.isEmpty ? ToolChoice.favoriteStudioTools : decoded
    }

    private func persistFavoriteTools() {
        userDefaults.set(favoriteTools.map { Int($0.rawValue) }, forKey: Self.favoriteToolsDefaultsKey)
    }

    // MARK: - Derived Properties

    public var currentMedium: MediumFamily {
        selectedTool.medium
    }

    public var activeBrushSizeTier: Int {
        let minSize = selectedTool.minSize
        let maxSize = selectedTool.maxSize
        let normalized = (brushSize - minSize) / max(maxSize - minSize, 1e-4)
        if normalized < 0.33 {
            return 0
        } else if normalized < 0.65 {
            return 1
        } else {
            return 2
        }
    }

    public var dryBrushFrictionEnabled: Bool {
        get {
            brushDynamics.spacingScale >= Self.dryBrushFrictionMinSpacing - 1e-4
                && brushDynamics.jitter >= Self.dryBrushFrictionMinJitter - 1e-4
        }
        set {
            let currentlyActive = dryBrushFrictionEnabled
            if newValue {
                guard !currentlyActive else { return }
                preFrictionDynamicsByTool[selectedTool] = (
                    spacingScale: brushDynamics.spacingScale,
                    jitter: brushDynamics.jitter
                )
                var next = brushDynamics
                next.spacingScale = max(next.spacingScale, Self.dryBrushFrictionMinSpacing)
                next.jitter = max(next.jitter, Self.dryBrushFrictionMinJitter)
                brushDynamics = next
            } else {
                guard currentlyActive else {
                    preFrictionDynamicsByTool.removeValue(forKey: selectedTool)
                    return
                }
                let restored = preFrictionDynamicsByTool.removeValue(forKey: selectedTool)
                    ?? (
                        spacingScale: BrushDynamicsModel.default.spacingScale,
                        jitter: BrushDynamicsModel.default.jitter
                    )
                var next = brushDynamics
                next.spacingScale = restored.spacingScale
                next.jitter = restored.jitter
                brushDynamics = next
            }
        }
    }

    /// Exactly 3 distinct recent tools strictly excluding `selectedTool`, falling back
    /// deterministically to favorite tools and the studio catalog so all 3 radial slots
    /// are always distinct, valid instruments.
    public var radialRecentTools: [ToolChoice] {
        var result: [ToolChoice] = []
        result.reserveCapacity(3)
        let candidates = recentTools + favoriteTools + ToolChoice.favoriteStudioTools + ToolChoice.allCases
        for candidate in candidates {
            if candidate != selectedTool && !result.contains(candidate) {
                result.append(candidate)
                if result.count == 3 {
                    break
                }
            }
        }
        return result
    }

    // MARK: - Actions

    public func isFavoriteTool(_ tool: ToolChoice) -> Bool {
        favoriteTools.contains(tool)
    }

    public func favoriteSlotNumber(for tool: ToolChoice) -> Int? {
        favoriteTools.firstIndex(of: tool).map { $0 + 1 }
    }

    public func toggleFavoriteTool(_ tool: ToolChoice) {
        if let existingIdx = favoriteTools.firstIndex(of: tool) {
            guard favoriteTools.count > 1 else {
                onToast?(StudioL10n.string("Debe quedar al menos un útil favorito"), nil)
                return
            }
            favoriteTools.remove(at: existingIdx)
            persistFavoriteTools()
            onToast?(StudioL10n.string("Quitado de favoritos"), tool.name)
            return
        }

        if favoriteTools.count >= Self.maxFavoriteTools {
            favoriteTools.removeLast()
        }
        favoriteTools.append(tool)
        persistFavoriteTools()
        let slot = favoriteTools.count
        onToast?(StudioL10n.string("Fijado en favoritos (tecla \(slot))"), tool.name)
    }

    public func resetFavoriteTools() {
        favoriteTools = ToolChoice.favoriteStudioTools
        persistFavoriteTools()
    }

    public func resetBrushDynamics() {
        preFrictionDynamicsByTool.removeValue(forKey: selectedTool)
        brushDynamics = .default
        persistToolMemoriesNow()
        onToast?(StudioL10n.string("Dinámica restablecida"), selectedTool.name)
    }

    public func selectTool(_ tool: ToolChoice) {
        if selectedTool != tool {
            toolMemories[selectedTool] = ToolMemory(
                size: brushSize,
                water: brushWater,
                load: brushLoad,
                dynamics: brushDynamics
            )
            scheduleToolMemoryPersistence()
        }

        selectedTool = tool
        if tool.usesPigmentLoad {
            lastWatercolorPaintTool = tool
        }

        recentTools.removeAll { $0 == tool }
        recentTools.insert(tool, at: 0)
        if recentTools.count > 6 {
            recentTools.removeLast(recentTools.count - 6)
        }

        let memory = toolMemories[tool] ?? ToolMemory(
            size: tool.defaultSize,
            water: tool.defaultWater,
            load: tool.defaultLoad,
            dynamics: .default
        )
        engineBridge.setTool(tool)
        suppressToolMemoryPersistence = true
        brushSize = memory.size
        brushWater = memory.water
        brushLoad = memory.load
        brushDynamics = memory.dynamics
        suppressToolMemoryPersistence = false
        onToolSelected?(tool)
        onBrushVisualChanged?()
    }

    public func toggleRoundAndWaterBrush() {
        let next: ToolChoice = (selectedTool == .waterBrush) ? lastWatercolorPaintTool : .waterBrush
        selectTool(next)
    }

    public func adjustBrushSize(byMultiplier multiplier: Float) {
        let next = (brushSize * multiplier).rounded()
        let nudged: Float
        if next == brushSize {
            nudged = multiplier > 1.0 ? brushSize + 1.0 : brushSize - 1.0
        } else {
            nudged = next
        }
        brushSize = min(max(nudged, selectedTool.minSize), selectedTool.maxSize)
    }

    public func selectBrushSizeTier(_ tier: Int) {
        let clampedTier = min(max(tier, 0), 2)
        let fraction: Float = switch clampedTier {
        case 0: 0.18
        case 1: 0.48
        default: 0.82
        }
        let minSize = selectedTool.minSize
        let maxSize = selectedTool.maxSize
        brushSize = minSize + (maxSize - minSize) * fraction
    }

    public func isToolModifiedFromDefault(_ tool: ToolChoice) -> Bool {
        let def = ToolMemory(
            size: tool.defaultSize,
            water: tool.defaultWater,
            load: tool.defaultLoad,
            dynamics: .default
        )
        if tool == selectedTool {
            return abs(brushSize - def.size) > 0.5
                || abs(brushWater - def.water) > 0.015
                || abs(brushLoad - def.load) > 0.015
                || brushDynamics != def.dynamics
        }
        guard let mem = toolMemories[tool] else { return false }
        return abs(mem.size - def.size) > 0.5
            || abs(mem.water - def.water) > 0.015
            || abs(mem.load - def.load) > 0.015
            || mem.dynamics != def.dynamics
    }

    public func resetActiveToolToDefaults() {
        preFrictionDynamicsByTool.removeValue(forKey: selectedTool)
        let def = ToolMemory(
            size: selectedTool.defaultSize,
            water: selectedTool.defaultWater,
            load: selectedTool.defaultLoad,
            dynamics: .default
        )
        toolMemories[selectedTool] = def
        suppressToolMemoryPersistence = true
        brushSize = def.size
        brushWater = def.water
        brushLoad = def.load
        brushDynamics = def.dynamics
        suppressToolMemoryPersistence = false
        persistToolMemoriesNow()
        onToast?(StudioL10n.string("Útil restablecido"), selectedTool.name)
    }

    public func applyPressurePreset(_ preset: PressurePresetChoice) {
        pressurePreset = preset
        let spline = PressureSplineState.fromPreset(preset, deadzone: pressureSpline.deadzone)
        pressureSpline = spline
        engineBridge.setPressurePreset(preset)
        engineBridge.setPressureSpline(spline)
    }

    public func updatePressureSpline(_ spline: PressureSplineState) {
        pressureSpline = spline
        engineBridge.setPressureSpline(spline)
    }

    public func syncToEngine() {
        engineBridge.setTool(selectedTool)
        engineBridge.setBrushSize(brushSize)
        engineBridge.setBrushWater(brushWater)
        engineBridge.setBrushLoad(brushLoad)
        engineBridge.setBrushDynamics(brushDynamics)
        engineBridge.setStabilization(stabilization)
        engineBridge.setPressureSpline(pressureSpline)
    }
}
