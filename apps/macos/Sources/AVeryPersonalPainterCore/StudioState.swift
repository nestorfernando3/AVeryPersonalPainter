import AppKit
import CAvppEngine
import CoreGraphics
import CoreImage
import Foundation
import Observation
import SwiftUI

/// Safely decodes a fixed-size null-terminated UTF-8 byte tuple imported from C.
public func decodeCUTF8<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { raw in
        let bytes = raw.prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self)
    }
}

// MARK: - Studio Appearance, Handedness & Cursor Preferences

public enum StudioThemeChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case lightStone = 0
    case darkNeutral = 1

    public var id: UInt32 { rawValue }

    public var label: String {
        switch self {
        case .lightStone: "Claro piedra"
        case .darkNeutral: "Oscuro neutro"
        }
    }

    public var colorScheme: ColorScheme {
        switch self {
        case .lightStone: .light
        case .darkNeutral: .dark
        }
    }

    public var windowBackgroundColor: NSColor {
        switch self {
        case .lightStone:
            NSColor(displayP3Red: 0.905, green: 0.896, blue: 0.878, alpha: 1.0)
        case .darkNeutral:
            NSColor(displayP3Red: 0.16, green: 0.155, blue: 0.148, alpha: 1.0)
        }
    }

    public var ffiValue: UInt32 {
        switch self {
        case .lightStone: UInt32(AvppStudioTheme_LightStone.rawValue)
        case .darkNeutral: UInt32(AvppStudioTheme_DarkNeutral.rawValue)
        }
    }
}

public enum HandednessChoice: String, CaseIterable, Identifiable, Sendable {
    case rightHanded = "right"
    case leftHanded = "left"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .rightHanded: "Diestro"
        case .leftHanded: "Zurdo"
        }
    }

    public var isRailOnRight: Bool {
        self == .leftHanded
    }
}

public enum CursorStyleChoice: String, CaseIterable, Identifiable, Sendable {
    case brushContour = "contour"
    case fineDot = "dot"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .brushContour: "Contorno del útil"
        case .fineDot: "Punto fino"
        }
    }
}

// MARK: - Curated 18-Instrument Medium, Category & Tool Catalog

public enum MediumFamily: String, CaseIterable, Identifiable, Sendable {
    case watercolor
    case graphite

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .watercolor: "Acuarela"
        case .graphite: "Grafito y Secos"
        }
    }
}

public enum ToolCategoryChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case watercolor = 0
    case gouacheInk = 1
    case dryMedia = 2

    public var id: UInt32 { rawValue }

    public var label: String {
        switch self {
        case .watercolor: "Acuarela"
        case .gouacheInk: "Gouache y Tinta"
        case .dryMedia: "Grafito y Secos"
        }
    }

    public var shortLabel: String {
        switch self {
        case .watercolor: "Acuarela"
        case .gouacheInk: "Gouache/Tinta"
        case .dryMedia: "Secos"
        }
    }

    public var symbolName: String {
        switch self {
        case .watercolor: "drop.fill"
        case .gouacheInk: "paintbrush.fill"
        case .dryMedia: "pencil"
        }
    }

    public var tools: [ToolChoice] {
        switch self {
        case .watercolor: ToolChoice.watercolorTools
        case .gouacheInk: ToolChoice.gouacheInkTools
        case .dryMedia: ToolChoice.dryMediaTools
        }
    }
}

public enum MixingTrayModeChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case mixBrush = 0
    case waterDropper = 1
    case cleanWipe = 2
    case sampleOnly = 3

    public var id: UInt32 { rawValue }

    public var label: String {
        switch self {
        case .mixBrush: "Mezclar"
        case .waterDropper: "Agua"
        case .cleanWipe: "Esponja"
        case .sampleOnly: "Muestrear"
        }
    }

    public var menuLabel: String {
        switch self {
        case .mixBrush: "Mezclar con pincel"
        case .waterDropper: "Gota de agua"
        case .cleanWipe: "Esponja limpiadora"
        case .sampleOnly: "Muestrear receta"
        }
    }

    public var symbolName: String {
        switch self {
        case .mixBrush: "paintbrush.pointed.fill"
        case .waterDropper: "drop.fill"
        case .cleanWipe: "eraser.line.dashed"
        case .sampleOnly: "eyedropper"
        }
    }

    public var hintText: String {
        switch self {
        case .mixBrush:
            "Arrastra para mezclar sobre la porcelana · clic derecho o ⌥+clic para muestrear"
        case .waterDropper:
            "Toca o arrastra para soltar agua limpia y diluir los lavados en la porcelana"
        case .cleanWipe:
            "Arrastra para limpiar una zona concreta hasta recuperar la porcelana blanca"
        case .sampleOnly:
            "Haz clic sobre cualquier charco para cargar la receta sin alterar la mezcla"
        }
    }

    public var ffiValue: UInt32 {
        switch self {
        case .mixBrush: UInt32(AvppMixingTrayMode_MixBrush.rawValue)
        case .waterDropper: UInt32(AvppMixingTrayMode_WaterDropper.rawValue)
        case .cleanWipe: UInt32(AvppMixingTrayMode_CleanWipe.rawValue)
        case .sampleOnly: UInt32(AvppMixingTrayMode_SampleOnly.rawValue)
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
        default:
            .watercolor
        }
    }

    public var medium: MediumFamily {
        switch self {
        case .graphite2H, .graphite2B, .graphite6B, .willowCharcoal, .kneadedEraser:
            .graphite
        default:
            .watercolor
        }
    }

    public var isDryMedia: Bool { medium == .graphite }
    public var isGraphite: Bool { isDryMedia }

    public var usesWater: Bool {
        !isDryMedia && self != .absorbentSponge
    }

    public var usesPigmentLoad: Bool {
        !isDryMedia && self != .waterBrush && self != .absorbentSponge
    }

    public var name: String {
        switch self {
        case .watercolorRound: "Pincel Redondo"
        case .watercolorMop: "Mopa / Aguada"
        case .watercolorFlat: "Pincel Plano"
        case .watercolorLiner: "Delineador"
        case .watercolorFilbert: "Lengua de Gato"
        case .watercolorFan: "Abanico"
        case .watercolorDryBristle: "Cerda Seca"
        case .watercolorSplatter: "Salpicadura"
        case .waterBrush: "Pincel de Agua"
        case .absorbentSponge: "Esponja Porosa"
        case .gouacheOpaque: "Gouache Cubriente"
        case .sumiCalligraphy: "Pincel Sumi"
        case .dipPenInk: "Plumilla de Tinta"
        case .graphite2H: "Lápiz 2H"
        case .graphite2B: "Lápiz 2B"
        case .graphite6B: "Lápiz 6B"
        case .willowCharcoal: "Carboncillo Natural"
        case .kneadedEraser: "Borrador Moldeable"
        }
    }

    public var shortName: String {
        switch self {
        case .watercolorRound: "Redondo"
        case .watercolorMop: "Mopa"
        case .watercolorFlat: "Plano"
        case .watercolorLiner: "Delineador"
        case .watercolorFilbert: "Lengua"
        case .watercolorFan: "Abanico"
        case .watercolorDryBristle: "Cerda Seca"
        case .watercolorSplatter: "Salpicadura"
        case .waterBrush: "Agua"
        case .absorbentSponge: "Esponja"
        case .gouacheOpaque: "Gouache"
        case .sumiCalligraphy: "Sumi"
        case .dipPenInk: "Plumilla"
        case .graphite2H: "2H"
        case .graphite2B: "2B"
        case .graphite6B: "6B"
        case .willowCharcoal: "Carboncillo"
        case .kneadedEraser: "Borrador"
        }
    }

    public var compactChipLabel: String {
        switch self {
        case .willowCharcoal: "Carbón"
        case .kneadedEraser: "Borrador"
        default: shortName
        }
    }

    public var subtitle: String {
        switch self {
        case .watercolorRound: "Marta natural · punta fina y vientre equilibrado"
        case .watercolorMop: "Pelo de ardilla · gran carga para cielos y lavados"
        case .watercolorFlat: "Cincel angular · aristas nítidas y arquitectura"
        case .watercolorLiner: "Rigger largo · líneas finas y detalles botánicos"
        case .watercolorFilbert: "Punta almendrada · pétalos y veladuras suaves"
        case .watercolorFan: "Cerdas separadas · follaje, hierba y reflejos"
        case .watercolorDryBristle: "Pincel seco rugoso · atrapa las crestas del algodón"
        case .watercolorSplatter: "Gotas y rocío húmedo · textura orgánica libre"
        case .waterBrush: "Agua limpia · rehumedece, funde y crea floraciones"
        case .absorbentSponge: "Esponja marina · levanta charcos, nubes y luces"
        case .gouacheOpaque: "Cuerpo cremoso y mate · cubre sobre veladuras secas"
        case .sumiCalligraphy: "Tinta oriental · gran contraste y barrido seco veloz"
        case .dipPenInk: "Acero fino · trazo nítido con mordida capilar sutil"
        case .graphite2H: "Mina dura · encaje fino bajo veladuras de acuarela"
        case .graphite2B: "Grafito equilibrado · sombreado expresivo y grano"
        case .graphite6B: "Mina blanda oscura · bruñido satinado al presionar"
        case .willowCharcoal: "Sauce carbonizado · negro mate aterciopelado y grano"
        case .kneadedEraser: "Goma maleable · levanta solo grafito y carboncillo"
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

/// One saved 16-slot physical pigment mixture stored in the 8 glazed-ceramic mini-wells below the tray.
/// Persists weights keyed by `PigmentMetadata.stableKey` (immune to pigment-set switches and duplicate CI codes)
/// alongside legacy `recipeSlots` and LRU `lastUsedTimestamp` for safe replacement.
public struct SavedMixtureSlot: Identifiable, Equatable, Codable, Sendable {
    public let id: Int
    public var name: String
    public var recipeSlots: [Float]
    public var water: Float
    public var load: Float
    public var previewR: Float
    public var previewG: Float
    public var previewB: Float
    public var pigmentWeightsByKey: [String: Float]?
    public var lastUsedTimestamp: Double

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case recipeSlots
        case water
        case load
        case previewR
        case previewG
        case previewB
        case pigmentWeightsByKey
        case lastUsedTimestamp
    }

    public init(
        id: Int,
        name: String,
        recipe: PigmentRecipeModel,
        previewR: Float,
        previewG: Float,
        previewB: Float,
        pigmentWeightsByKey: [String: Float]? = nil,
        lastUsedTimestamp: Double = Date().timeIntervalSinceReferenceDate
    ) {
        self.id = id
        self.name = name
        self.recipeSlots = recipe.slots
        self.water = recipe.water
        self.load = recipe.load
        self.previewR = previewR.isFinite ? min(max(previewR, 0.0), 1.0) : 0.25
        self.previewG = previewG.isFinite ? min(max(previewG, 0.0), 1.0) : 0.35
        self.previewB = previewB.isFinite ? min(max(previewB, 0.0), 1.0) : 0.65
        self.pigmentWeightsByKey = pigmentWeightsByKey
        self.lastUsedTimestamp = lastUsedTimestamp.isFinite ? lastUsedTimestamp : 0.0
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(Int.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.recipeSlots = try container.decode([Float].self, forKey: .recipeSlots)
        self.water = try container.decode(Float.self, forKey: .water)
        self.load = try container.decode(Float.self, forKey: .load)
        self.previewR = try container.decode(Float.self, forKey: .previewR)
        self.previewG = try container.decode(Float.self, forKey: .previewG)
        self.previewB = try container.decode(Float.self, forKey: .previewB)
        self.pigmentWeightsByKey = try container.decodeIfPresent([String: Float].self, forKey: .pigmentWeightsByKey)
        self.lastUsedTimestamp = try container.decodeIfPresent(Double.self, forKey: .lastUsedTimestamp) ?? 0.0
    }

    public var recipe: PigmentRecipeModel {
        PigmentRecipeModel(slots: recipeSlots, water: water, load: load)
    }

    /// Resolves this saved mixture's 16-slot physical recipe using stable pigment keys first,
    /// falling back transparently to legacy `recipeSlots` JSON when keys are absent.
    public func resolvedRecipe(
        catalog: [PigmentMetadata],
        customPigments: [Int: PigmentMetadata] = [:]
    ) -> PigmentRecipeModel {
        guard let weights = pigmentWeightsByKey, !weights.isEmpty else {
            return recipe
        }
        var keyToSlot: [String: Int] = [
            "custom:14": 14,
            "custom:15": 15,
        ]
        for pigment in catalog {
            keyToSlot[pigment.stableKey] = pigment.id
        }
        for (slot, pigment) in customPigments {
            keyToSlot[pigment.stableKey] = slot
        }

        var resolvedSlots = Array(repeating: Float(0.0), count: PigmentRecipeModel.slotCount)
        var total: Float = 0.0
        for (key, rawWeight) in weights {
            guard rawWeight.isFinite, rawWeight > 1e-4 else { continue }
            let slotIndex: Int?
            if let mapped = keyToSlot[key] {
                slotIndex = mapped
            } else if key.hasPrefix("slot:"), let parsed = Int(key.dropFirst(5)) {
                slotIndex = parsed
            } else {
                slotIndex = nil
            }
            if let idx = slotIndex, idx >= 0, idx < PigmentRecipeModel.slotCount {
                resolvedSlots[idx] += rawWeight
                total += rawWeight
            }
        }
        guard total > 1e-4 else {
            return recipe
        }
        return PigmentRecipeModel(slots: resolvedSlots, water: water, load: load)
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
}

// MARK: - Pigments, Factory Sets, Custom Pigments & Recipes

public enum PigmentSetChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case classic14 = 0
    case limitedTriad = 1
    case earthBotanical = 2

    public var id: UInt32 { rawValue }

    public var label: String {
        switch self {
        case .classic14: "Clásico (14)"
        case .limitedTriad: "Paisaje"
        case .earthBotanical: "Botánico"
        }
    }

    public var shortLabel: String {
        switch self {
        case .classic14: "Clásico"
        case .limitedTriad: "Paisaje"
        case .earthBotanical: "Botánico"
        }
    }

    public var pigmentIndices: [Int] {
        switch self {
        case .classic14:
            Array(0..<14)
        case .limitedTriad:
            [0, 1, 6, 2]
        case .earthBotanical:
            [4, 10, 2, 9, 1, 0, 6, 11]
        }
    }
}

public enum CustomOpacityChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case transparent = 0
    case semiOpaque = 1
    case opaque = 2

    public var id: UInt32 { rawValue }

    public var label: String {
        switch self {
        case .transparent: "Transparente"
        case .semiOpaque: "Semiopaco"
        case .opaque: "Cubriente"
        }
    }

    public var ffiValue: UInt32 {
        switch self {
        case .transparent: UInt32(AvppCustomOpacityLevel_Transparent.rawValue)
        case .semiOpaque: UInt32(AvppCustomOpacityLevel_SemiOpaque.rawValue)
        case .opaque: UInt32(AvppCustomOpacityLevel_Opaque.rawValue)
        }
    }
}

public struct PigmentMetadata: Identifiable, Equatable, Sendable {
    public let id: Int
    public let name: String
    public let code: String
    public let previewR: Float
    public let previewG: Float
    public let previewB: Float
    public let granulation: Float
    public let staining: Float
    public let transparency: Float
    public let isCustom: Bool
    public let customOpacity: CustomOpacityChoice?
    public let hasUserAssignedName: Bool

    public init(
        id: Int,
        name: String,
        code: String,
        previewR: Float,
        previewG: Float,
        previewB: Float,
        granulation: Float,
        staining: Float,
        transparency: Float,
        isCustom: Bool,
        customOpacity: CustomOpacityChoice?,
        hasUserAssignedName: Bool = true
    ) {
        self.id = id
        self.name = name
        self.code = code
        self.previewR = previewR
        self.previewG = previewG
        self.previewB = previewB
        self.granulation = granulation
        self.staining = staining
        self.transparency = transparency
        self.isCustom = isCustom
        self.customOpacity = customOpacity
        self.hasUserAssignedName = hasUserAssignedName
    }

    public var isGranulating: Bool { granulation >= 0.50 }
    public var isHighStaining: Bool { staining >= 0.65 }

    /// Stable pigment identifier immune to pigment-set switches and duplicate CI codes (e.g. `PBr7`).
    public var stableKey: String {
        switch id {
        case 0: "PB29:ultramarine"
        case 1: "PY110:indian_yellow"
        case 2: "PBr7:burnt_umber"
        case 3: "PY3:lemon_yellow"
        case 4: "PY43:yellow_ochre"
        case 5: "PR254:pyrrol_red"
        case 6: "PR177:alizarin_crimson"
        case 7: "PB28:cobalt_blue"
        case 8: "PB15:3:phthalo_blue"
        case 9: "PG18:viridian_green"
        case 10: "PBr7:burnt_sienna"
        case 11: "PB29+PBk9:paynes_grey"
        case 12: "PV23:dioxazine_violet"
        case 13: "PW6:titanium_white"
        case 14: "custom:14"
        case 15: "custom:15"
        default: "slot:\(id)"
        }
    }

    /// Clean human-readable short pan name (never ambiguous duplicate CI codes like double `PBr7`).
    public var shortDisplayName: String {
        if isCustom {
            guard hasUserAssignedName else {
                return id == 14 ? "Mío 1" : "Mío 2"
            }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return id == 14 ? "Mío 1" : "Mío 2"
            }
            if trimmed.count <= 10 {
                return trimmed
            }
            return String(trimmed.prefix(9)) + "…"
        }
        switch id {
        case 0: return "Ultramar"
        case 1: return "Amarillo I."
        case 2: return "Sombra T."
        case 3: return "Limón"
        case 4: return "Ocre"
        case 5: return "Pirrol"
        case 6: return "Alizarina"
        case 7: return "Cobalto"
        case 8: return "Ftalo"
        case 9: return "Viridian"
        case 10: return "Siena T."
        case 11: return "Gris Payne"
        case 12: return "Violeta"
        case 13: return "Titanio"
        default: return code
        }
    }

    public var swatchColor: Color {
        Color(
            .displayP3,
            red: Double(min(max(previewR, 0), 1)),
            green: Double(min(max(previewG, 0), 1)),
            blue: Double(min(max(previewB, 0), 1)),
            opacity: 1.0
        )
    }

    public var swatchHighlight: Color {
        Color(
            .displayP3,
            red: Double(min(previewR * 1.18 + 0.08, 1.0)),
            green: Double(min(previewG * 1.18 + 0.08, 1.0)),
            blue: Double(min(previewB * 1.18 + 0.08, 1.0)),
            opacity: 1.0
        )
    }

    public var swatchDeep: Color {
        Color(
            .displayP3,
            red: Double(max(previewR * 0.62, 0.02)),
            green: Double(max(previewG * 0.62, 0.02)),
            blue: Double(max(previewB * 0.62, 0.02)),
            opacity: 1.0
        )
    }

    public var traitCaption: String {
        var parts: [String] = []
        if isGranulating {
            parts.append("Granulación")
        }
        if isHighStaining {
            parts.append("Tinción alta")
        } else if staining < 0.35 {
            parts.append("Levantamiento fácil")
        }
        if transparency >= 0.72 {
            parts.append("Transparente")
        } else if transparency >= 0.38 {
            parts.append("Semiopaco")
        } else {
            parts.append("Cubriente")
        }
        return parts.joined(separator: " · ")
    }

    public static func loadFactoryCatalog() -> [PigmentMetadata] {
        (0..<14).compactMap { idx in
            let c = engine_get_pigment_meta(UInt32(idx))
            guard c.valid else { return nil }
            return PigmentMetadata(
                id: Int(c.id),
                name: decodeCUTF8(c.name),
                code: decodeCUTF8(c.code),
                previewR: c.preview_r,
                previewG: c.preview_g,
                previewB: c.preview_b,
                granulation: c.granulation,
                staining: c.staining,
                transparency: c.transparency,
                isCustom: false,
                customOpacity: nil
            )
        }
    }
}

public struct PigmentRecipeModel: Equatable, Sendable {
    public static let slotCount = 16

    public var slots: [Float]
    public var water: Float
    public var load: Float

    public init(slots: [Float], water: Float, load: Float) {
        if slots.count == Self.slotCount {
            self.slots = slots
        } else {
            var padded = Array(repeating: Float(0.0), count: Self.slotCount)
            for i in 0..<min(slots.count, Self.slotCount) {
                padded[i] = max(0.0, slots[i].isFinite ? slots[i] : 0.0)
            }
            self.slots = padded
        }
        self.water = min(max(water.isFinite ? water : 0.65, 0.0), 1.0)
        self.load = min(max(load.isFinite ? load : 0.72, 0.0), 1.0)
    }

    public init(cValue: AvppRecipeC) {
        let extracted: [Float] = withUnsafeBytes(of: cValue.slots) { raw in
            let floats = raw.bindMemory(to: Float.self)
            return (0..<Self.slotCount).map { idx in
                let v = floats[idx]
                return v.isFinite ? max(0.0, v) : 0.0
            }
        }
        self.init(slots: extracted, water: cValue.water, load: cValue.load)
    }

    public static func single(slot: Int, water: Float, load: Float) -> PigmentRecipeModel {
        var s = Array(repeating: Float(0.0), count: slotCount)
        if slot >= 0 && slot < slotCount {
            s[slot] = 1.0
        }
        return PigmentRecipeModel(slots: s, water: water, load: load)
    }

    public static func cleanWater(water: Float = 0.78) -> PigmentRecipeModel {
        PigmentRecipeModel(
            slots: Array(repeating: Float(0.0), count: slotCount),
            water: water,
            load: 0.0
        )
    }

    public var totalWeight: Float {
        slots.reduce(0.0) { $0 + max($1, 0.0) }
    }

    public var isCleanWater: Bool {
        load <= 0.01 || totalWeight <= 0.001
    }

    public var topComponents: [(slot: Int, fraction: Float)] {
        let total = totalWeight
        guard total > 1e-4 else { return [] }
        return slots.enumerated()
            .filter { $0.element / total >= 0.04 }
            .sorted { $0.element > $1.element }
            .prefix(3)
            .map { (slot: $0.offset, fraction: $0.element / total) }
    }

    public var dominantSlot: Int? {
        topComponents.first?.slot
    }

    public var ffiValue: AvppRecipeC {
        var c = AvppRecipeC()
        withUnsafeMutableBytes(of: &c.slots) { raw in
            let floats = raw.bindMemory(to: Float.self)
            for i in 0..<Self.slotCount {
                floats[i] = i < slots.count ? slots[i] : 0.0
            }
        }
        c.water = water
        c.load = load
        return c
    }
}

public struct SampledRecipeResultModel: Equatable, Sendable {
    public let recipe: PigmentRecipeModel
    public let previewR: Float
    public let previewG: Float
    public let previewB: Float
    public let perceptualDelta: Float
    public let exactWetSample: Bool
    public let usedCustomFallback: Bool

    public init(cValue: AvppSampledRecipeC) {
        self.recipe = PigmentRecipeModel(cValue: cValue.recipe)
        self.previewR = cValue.preview_r.isFinite ? min(max(cValue.preview_r, 0), 1) : 0.94
        self.previewG = cValue.preview_g.isFinite ? min(max(cValue.preview_g, 0), 1) : 0.93
        self.previewB = cValue.preview_b.isFinite ? min(max(cValue.preview_b, 0), 1) : 0.91
        self.perceptualDelta = cValue.perceptual_delta.isFinite ? max(cValue.perceptual_delta, 0) : 0
        self.exactWetSample = cValue.exact_wet_sample
        self.usedCustomFallback = cValue.used_custom_fallback
    }

    public var previewColor: Color {
        Color(
            .displayP3,
            red: Double(previewR),
            green: Double(previewG),
            blue: Double(previewB),
            opacity: 1.0
        )
    }
}

// MARK: - Supports, Canvas Formats, Export Formats

public enum SupportKindChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case coldPress = 0
    case rough = 1
    case hotPress = 2
    case warmCream = 3

    public var id: UInt32 { rawValue }

    public var label: String {
        switch self {
        case .coldPress: "Grano Fino"
        case .rough: "Grano Grueso"
        case .hotPress: "Satinado"
        case .warmCream: "Crema Cálido"
        }
    }

    public var shortLabel: String {
        switch self {
        case .coldPress: "Fino"
        case .rough: "Grueso"
        case .hotPress: "Satinado"
        case .warmCream: "Crema"
        }
    }

    public var paperTextureFilename: String {
        switch self {
        case .coldPress: "paper_cold_press"
        case .rough: "paper_rough"
        case .hotPress: "paper_hot_press"
        case .warmCream: "paper_warm_cream"
        }
    }

    public var caption: String {
        switch self {
        case .coldPress: "Grano equilibrado · algodón versátil"
        case .rough: "Valles profundos · granulación marcada"
        case .hotPress: "Grano fino satinado · veladuras limpias"
        case .warmCream: "Algodón marfil cálido de archivo"
        }
    }

    public var defaultWarmth: Float {
        switch self {
        case .coldPress: 0.35
        case .rough: 0.38
        case .hotPress: 0.24
        case .warmCream: 0.80
        }
    }

    public var swatchTint: Color {
        switch self {
        case .coldPress: Color(.displayP3, red: 0.96, green: 0.955, blue: 0.935, opacity: 1.0)
        case .rough: Color(.displayP3, red: 0.95, green: 0.942, blue: 0.92, opacity: 1.0)
        case .hotPress: Color(.displayP3, red: 0.975, green: 0.974, blue: 0.965, opacity: 1.0)
        case .warmCream: Color(.displayP3, red: 0.955, green: 0.925, blue: 0.855, opacity: 1.0)
        }
    }

    public var ffiValue: UInt32 {
        switch self {
        case .coldPress: UInt32(AvppSupportKind_ColdPressCotton.rawValue)
        case .rough: UInt32(AvppSupportKind_RoughCotton.rawValue)
        case .hotPress: UInt32(AvppSupportKind_HotPressCotton.rawValue)
        case .warmCream: UInt32(AvppSupportKind_WarmCreamCotton.rawValue)
        }
    }

    public init(ffiRawValue: UInt32) {
        switch ffiRawValue {
        case UInt32(AvppSupportKind_RoughCotton.rawValue): self = .rough
        case UInt32(AvppSupportKind_HotPressCotton.rawValue): self = .hotPress
        case UInt32(AvppSupportKind_WarmCreamCotton.rawValue): self = .warmCream
        default: self = .coldPress
        }
    }
}

public enum CanvasPresetChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case preset2K = 0
    case preset4K = 1
    case a4Portrait = 2
    case a4Landscape = 3
    case ratio3x2 = 4

    public var id: UInt32 { rawValue }

    public var label: String {
        switch self {
        case .preset2K: "2K Cuadrado"
        case .preset4K: "4K Cuadrado"
        case .a4Portrait: "A4 Vertical"
        case .a4Landscape: "A4 Horizontal"
        case .ratio3x2: "3:2 Paisaje"
        }
    }

    public var shortLabel: String {
        switch self {
        case .preset2K: "2K"
        case .preset4K: "4K"
        case .a4Portrait: "A4 V"
        case .a4Landscape: "A4 H"
        case .ratio3x2: "3:2"
        }
    }

    public var detailLabel: String {
        switch self {
        case .preset2K: "2048 × 2048"
        case .preset4K: "4096 × 4096"
        case .a4Portrait: "2048 × 2880"
        case .a4Landscape: "2880 × 2048"
        case .ratio3x2: "3072 × 2048"
        }
    }

    public var pixelSize: CGSize {
        switch self {
        case .preset2K: CGSize(width: 2048, height: 2048)
        case .preset4K: CGSize(width: 4096, height: 4096)
        case .a4Portrait: CGSize(width: 2048, height: 2880)
        case .a4Landscape: CGSize(width: 2880, height: 2048)
        case .ratio3x2: CGSize(width: 3072, height: 2048)
        }
    }

    public var ffiValue: UInt32 {
        switch self {
        case .preset2K: UInt32(AvppCanvasPreset_Canvas2K.rawValue)
        case .preset4K: UInt32(AvppCanvasPreset_Canvas4K.rawValue)
        case .a4Portrait: UInt32(AvppCanvasPreset_CanvasA4Portrait.rawValue)
        case .a4Landscape: UInt32(AvppCanvasPreset_CanvasA4Landscape.rawValue)
        case .ratio3x2: UInt32(AvppCanvasPreset_Canvas3x2Landscape.rawValue)
        }
    }

    public static func matchingDimensions(width: UInt32, height: UInt32) -> CanvasPresetChoice? {
        allCases.first {
            UInt32($0.pixelSize.width) == width && UInt32($0.pixelSize.height) == height
        }
    }
}

public enum ExportFormatChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case png8DisplayP3 = 0
    case png16DisplayP3 = 1
    case png8Srgb = 2
    case jpegDisplayP3 = 3
    case jpegSrgb = 4

    public var id: UInt32 { rawValue }

    public var label: String {
        switch self {
        case .png8DisplayP3: "PNG 8-bit · Display P3"
        case .png16DisplayP3: "PNG 16-bit · Display P3"
        case .png8Srgb: "PNG 8-bit · sRGB perceptual"
        case .jpegDisplayP3: "JPEG · Display P3"
        case .jpegSrgb: "JPEG · sRGB perceptual"
        }
    }

    public var caption: String {
        switch self {
        case .png8DisplayP3: "Gama amplia con perfil ICC Display P3 embebido"
        case .png16DisplayP3: "16 bits por canal · ideal para archivo e impresión"
        case .png8Srgb: "Conversión perceptual OKLCh → sRGB fiel para web"
        case .jpegDisplayP3: "Compresión ligera con perfil ICC Display P3"
        case .jpegSrgb: "Compatibilidad universal con mapeo perceptual OKLCh"
        }
    }

    public var fileExtension: String {
        switch self {
        case .png8DisplayP3, .png16DisplayP3, .png8Srgb: "png"
        case .jpegDisplayP3, .jpegSrgb: "jpg"
        }
    }

    public var ffiValue: UInt32 {
        switch self {
        case .png8DisplayP3: UInt32(AvppExportFormat_Png8DisplayP3.rawValue)
        case .png16DisplayP3: UInt32(AvppExportFormat_Png16DisplayP3.rawValue)
        case .png8Srgb: UInt32(AvppExportFormat_Png8Srgb.rawValue)
        case .jpegDisplayP3: UInt32(AvppExportFormat_JpegDisplayP3.rawValue)
        case .jpegSrgb: UInt32(AvppExportFormat_JpegSrgb.rawValue)
        }
    }
}

// MARK: - Stabilization, Pressure Spline & Input Enums

public enum StabilizationChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case directOneEuro = 0
    case smoothCircular = 1

    public var id: UInt32 { rawValue }

    public var label: String {
        switch self {
        case .directOneEuro: "Directo 1€"
        case .smoothCircular: "Suave"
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
        case .soft: "Suave"
        case .balanced: "Equilibrada"
        case .firm: "Firme"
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

public enum WetStatus: UInt32, Sendable {
    case dry = 0
    case wetActive = 1
    case wetPaused = 2

    public init(rawEngineValue: UInt32) {
        switch rawEngineValue {
        case 1: self = .wetActive
        case 2: self = .wetPaused
        default: self = .dry
        }
    }

    public var label: String {
        switch self {
        case .dry: "Seco"
        case .wetActive: "Húmedo"
        case .wetPaused: "Húmedo (pausa)"
        }
    }

    public var layerBadgeLabel: String {
        switch self {
        case .dry: "Seca"
        case .wetActive: "Húmeda activa"
        case .wetPaused: "Húmeda en pausa"
        }
    }
}

// MARK: - Layers, Viewport, Telemetry & Transient Overlays

public enum LayerBlendModeChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case normal = 0
    case multiplyGlaze = 1
    case screenLight = 2

    public var id: UInt32 { rawValue }

    public var label: String {
        switch self {
        case .normal: "Normal"
        case .multiplyGlaze: "Multiplicar · Veladura"
        case .screenLight: "Pantalla · Luz"
        }
    }

    public var shortLabel: String {
        switch self {
        case .normal: "Normal"
        case .multiplyGlaze: "Veladura"
        case .screenLight: "Luz"
        }
    }

    public var ffiValue: UInt32 {
        switch self {
        case .normal: UInt32(AvppLayerBlendMode_Normal.rawValue)
        case .multiplyGlaze: UInt32(AvppLayerBlendMode_MultiplyGlaze.rawValue)
        case .screenLight: UInt32(AvppLayerBlendMode_ScreenLight.rawValue)
        }
    }

    public init(rawEngineValue: UInt8) {
        switch rawEngineValue {
        case 1: self = .multiplyGlaze
        case 2: self = .screenLight
        default: self = .normal
        }
    }
}

public enum ReferenceToneMode: String, CaseIterable, Identifiable, Sendable {
    case original
    case grayscale
    case posterize3
    case posterize5

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .original: "Color"
        case .grayscale: "Grises"
        case .posterize3: "3 tonos"
        case .posterize5: "5 tonos"
        }
    }
}

public struct LayerItem: Identifiable, Equatable, Sendable {
    public let index: Int
    public let id: UInt64
    public var name: String
    public var visible: Bool
    public var opacity: Float
    public var locked: Bool
    public var blendMode: LayerBlendModeChoice
    public var wetStatus: WetStatus
    public var hasGraphite: Bool
    public var hasPaint: Bool

    public init?(index: Int, cValue: AvppLayerInfoC) {
        guard cValue.valid else { return nil }
        self.index = index
        self.id = cValue.id
        let decoded = decodeCUTF8(cValue.name)
        self.name = decoded.isEmpty ? "Capa \(index + 1)" : decoded
        self.visible = cValue.visible
        self.opacity = cValue.opacity.isFinite ? min(max(cValue.opacity, 0.0), 1.0) : 1.0
        self.locked = cValue.locked
        self.blendMode = LayerBlendModeChoice(rawEngineValue: cValue.blend_mode)
        self.wetStatus = WetStatus(rawEngineValue: cValue.wet_state)
        self.hasGraphite = cValue.has_graphite
        self.hasPaint = cValue.has_paint
    }
}

/// Safe viewport margins occupied by floating studio chrome (top bar, studio rail) in logical points.
public struct ViewportSafeInsetsModel: Equatable, Sendable {
    public static let zero = ViewportSafeInsetsModel()

    public var top: Double
    public var left: Double
    public var bottom: Double
    public var right: Double

    public init(
        top: Double = 0.0,
        left: Double = 0.0,
        bottom: Double = 0.0,
        right: Double = 0.0
    ) {
        self.top = top.isFinite ? min(max(top, 0.0), 2000.0) : 0.0
        self.left = left.isFinite ? min(max(left, 0.0), 2000.0) : 0.0
        self.bottom = bottom.isFinite ? min(max(bottom, 0.0), 2000.0) : 0.0
        self.right = right.isFinite ? min(max(right, 0.0), 2000.0) : 0.0
    }

    public var sanitized: ViewportSafeInsetsModel {
        ViewportSafeInsetsModel(top: top, left: left, bottom: bottom, right: right)
    }

    public var ffiValue: AvppSafeInsetsC {
        let s = sanitized
        return AvppSafeInsetsC(
            top: Float(s.top),
            left: Float(s.left),
            bottom: Float(s.bottom),
            right: Float(s.right)
        )
    }
}

public struct ViewportCamera: Equatable, Sendable {
    public static let fitMarginFactor: Double = 0.90
    public static let minZoom: Float = 0.15
    public static let maxZoom: Float = 12.0
    public static let rotationSnapThresholdRad: Float = 3.5 * .pi / 180.0

    public var panX: Float
    public var panY: Float
    public var zoom: Float
    public var rotationRad: Float
    public var flipX: Bool
    public var safeInsets: ViewportSafeInsetsModel

    public init(
        panX: Float = 0.0,
        panY: Float = 0.0,
        zoom: Float = 1.0,
        rotationRad: Float = 0.0,
        flipX: Bool = false,
        safeInsets: ViewportSafeInsetsModel = .zero
    ) {
        self.panX = panX
        self.panY = panY
        self.zoom = zoom
        self.rotationRad = rotationRad
        self.flipX = flipX
        self.safeInsets = safeInsets.sanitized
    }

    public var isDefault: Bool {
        abs(panX) < 0.5 && abs(panY) < 0.5 && abs(zoom - 1.0) < 0.005 && abs(rotationRad) < 0.001 && !flipX
    }

    public var rotationDegrees: Double {
        let deg = Double(rotationRad) * 180.0 / .pi
        var normalized = deg.truncatingRemainder(dividingBy: 360.0)
        if normalized > 180.0 { normalized -= 360.0 }
        if normalized < -180.0 { normalized += 360.0 }
        return normalized
    }

    public var ffiState: ViewportStateC {
        ViewportStateC(
            pan_x: panX,
            pan_y: panY,
            zoom: zoom,
            rotation_rad: rotationRad,
            flip_x: flipX ? 1 : 0,
            _pad: (0, 0, 0)
        )
    }

    public mutating func reset() {
        panX = 0.0
        panY = 0.0
        zoom = 1.0
        rotationRad = 0.0
        flipX = false
    }

    /// Exact unobstructed safe-desk metrics matching `engine-gpu` and `viewport.wgsl`.
    public func safeMetrics(in viewSize: CGSize) -> (width: Double, height: Double, centerX: Double, centerY: Double) {
        let insets = safeInsets.sanitized
        let safeW = max(Double(viewSize.width) - insets.left - insets.right, 64.0)
        let safeH = max(Double(viewSize.height) - insets.top - insets.bottom, 64.0)
        let centerX = insets.left + safeW * 0.5
        let centerY = insets.top + safeH * 0.5
        return (safeW, safeH, centerX, centerY)
    }

    public func safeCenter(in viewSize: CGSize) -> CGPoint {
        let m = safeMetrics(in: viewSize)
        return CGPoint(x: m.centerX, y: m.centerY)
    }

    public func fitScale(viewSize: CGSize, canvasSize: CGSize) -> Double {
        guard viewSize.width > 0, viewSize.height > 0,
              canvasSize.width > 0, canvasSize.height > 0 else {
            return 1.0
        }
        let m = safeMetrics(in: viewSize)
        return Self.fitMarginFactor * min(
            m.width / Double(canvasSize.width),
            m.height / Double(canvasSize.height)
        )
    }

    public func effectiveScreenScale(viewSize: CGSize, canvasSize: CGSize) -> Double {
        max(fitScale(viewSize: viewSize, canvasSize: canvasSize) * Double(zoom), 1e-6)
    }

    public func screenToCanvas(
        screenPointYDown: CGPoint,
        viewSize: CGSize,
        canvasSize: CGSize
    ) -> CGPoint {
        let m = safeMetrics(in: viewSize)
        let scale = effectiveScreenScale(viewSize: viewSize, canvasSize: canvasSize)
        var dx = (Double(screenPointYDown.x) - m.centerX) / scale
        let dy = (Double(screenPointYDown.y) - m.centerY) / scale
        if flipX {
            dx = -dx
        }
        let c = cos(Double(rotationRad))
        let s = sin(Double(rotationRad))
        let rx = dx * c + dy * s
        let ry = -dx * s + dy * c
        let cx = Double(canvasSize.width) * 0.5 + rx - Double(panX)
        let cy = Double(canvasSize.height) * 0.5 + ry - Double(panY)
        return CGPoint(x: cx, y: cy)
    }

    /// Exact inverse of `screenToCanvas` mapping a canvas pixel coordinate back to Y-down screen points.
    public func canvasToScreen(
        canvasPoint: CGPoint,
        viewSize: CGSize,
        canvasSize: CGSize
    ) -> CGPoint {
        let m = safeMetrics(in: viewSize)
        let scale = effectiveScreenScale(viewSize: viewSize, canvasSize: canvasSize)
        let rx = Double(canvasPoint.x) - Double(canvasSize.width) * 0.5 + Double(panX)
        let ry = Double(canvasPoint.y) - Double(canvasSize.height) * 0.5 + Double(panY)
        let c = cos(Double(rotationRad))
        let s = sin(Double(rotationRad))
        var dx = rx * c - ry * s
        let dy = rx * s + ry * c
        if flipX {
            dx = -dx
        }
        let sx = m.centerX + dx * scale
        let sy = m.centerY + dy * scale
        return CGPoint(x: sx, y: sy)
    }

    public mutating func anchorCanvasPoint(
        _ canvasPoint: CGPoint,
        at screenPointYDown: CGPoint,
        viewSize: CGSize,
        canvasSize: CGSize
    ) {
        let m = safeMetrics(in: viewSize)
        let scale = effectiveScreenScale(viewSize: viewSize, canvasSize: canvasSize)
        var dx = (Double(screenPointYDown.x) - m.centerX) / scale
        let dy = (Double(screenPointYDown.y) - m.centerY) / scale
        if flipX {
            dx = -dx
        }
        let c = cos(Double(rotationRad))
        let s = sin(Double(rotationRad))
        let rx = dx * c + dy * s
        let ry = -dx * s + dy * c
        panX = Float(Double(canvasSize.width) * 0.5 + rx - Double(canvasPoint.x))
        panY = Float(Double(canvasSize.height) * 0.5 + ry - Double(canvasPoint.y))
    }

    public mutating func panByScreenDelta(
        dx screenDX: Double,
        dy screenDY: Double,
        viewSize: CGSize,
        canvasSize: CGSize
    ) {
        let scale = effectiveScreenScale(viewSize: viewSize, canvasSize: canvasSize)
        var dx = screenDX / scale
        let dy = screenDY / scale
        if flipX {
            dx = -dx
        }
        let c = cos(Double(rotationRad))
        let s = sin(Double(rotationRad))
        let rx = dx * c + dy * s
        let ry = -dx * s + dy * c
        panX += Float(rx)
        panY += Float(ry)
    }

    public func azimuthToCanvasSpace(_ screenAzimuthRad: Float) -> Float {
        var ux = cos(Double(screenAzimuthRad))
        let uy = sin(Double(screenAzimuthRad))
        if flipX {
            ux = -ux
        }
        let c = cos(Double(rotationRad))
        let s = sin(Double(rotationRad))
        let cx = ux * c + uy * s
        let cy = -ux * s + uy * c
        var angle = atan2(cy, cx)
        if angle < 0 {
            angle += 2.0 * .pi
        }
        return Float(angle)
    }

    public static func normalizedAngle(_ radians: Float) -> Float {
        let twoPi = Float.pi * 2.0
        var r = radians.truncatingRemainder(dividingBy: twoPi)
        if r > .pi { r -= twoPi }
        if r < -.pi { r += twoPi }
        return r
    }
}

public struct TelemetrySnapshot: Equatable, Sendable {
    public var fps: Float = 0.0
    public var gpuFrameMs: Float = 0.0
    public var simHz: Float = 60.0
    public var activeTiles: UInt32 = 0
    public var totalTiles: UInt32 = 1024
    public var wetStatus: WetStatus = .dry
    public var canvasWidth: UInt32 = 2048
    public var canvasHeight: UInt32 = 2048
    public var vramBytes: UInt64 = 0
    public var brushWaterRemaining: Float = 1.0
    public var brushPigmentRemaining: Float = 1.0
    public var layerCount: UInt32 = 1
    public var activeLayerIndex: UInt32 = 0
    public var canUndo: Bool = false
    public var canRedo: Bool = false
    public var undoSteps: UInt32 = 0
    public var redoSteps: UInt32 = 0
    public var undoRamBytes: UInt64 = 0
    public var activeRecipeR: Float = 0.14
    public var activeRecipeG: Float = 0.24
    public var activeRecipeB: Float = 0.65

    public var vramMiB: Double {
        Double(vramBytes) / (1024.0 * 1024.0)
    }

    public var undoRamMiB: Double {
        Double(undoRamBytes) / (1024.0 * 1024.0)
    }

    public var activeRecipeColor: Color {
        Color(
            .displayP3,
            red: Double(min(max(activeRecipeR, 0), 1)),
            green: Double(min(max(activeRecipeG, 0), 1)),
            blue: Double(min(max(activeRecipeB, 0), 1)),
            opacity: 1.0
        )
    }

    public init() {}

    public init(cValue: EngineTelemetryC) {
        self.fps = cValue.fps.isFinite ? cValue.fps : 0.0
        self.gpuFrameMs = cValue.gpu_frame_ms.isFinite ? cValue.gpu_frame_ms : 0.0
        self.simHz = cValue.sim_hz.isFinite ? cValue.sim_hz : 0.0
        self.activeTiles = cValue.active_tiles
        self.totalTiles = cValue.total_tiles
        self.wetStatus = WetStatus(rawEngineValue: cValue.wet_state)
        self.canvasWidth = cValue.canvas_width
        self.canvasHeight = cValue.canvas_height
        self.vramBytes = cValue.vram_bytes
        self.brushWaterRemaining = cValue.brush_water_remaining.isFinite
            ? min(max(cValue.brush_water_remaining, 0.0), 1.0)
            : 0.0
        self.brushPigmentRemaining = cValue.brush_pigment_remaining.isFinite
            ? min(max(cValue.brush_pigment_remaining, 0.0), 1.0)
            : 0.0
        self.layerCount = max(cValue.layer_count, 1)
        self.activeLayerIndex = cValue.active_layer_index
        self.canUndo = cValue.can_undo
        self.canRedo = cValue.can_redo
        self.undoSteps = cValue.undo_steps
        self.redoSteps = cValue.redo_steps
        self.undoRamBytes = cValue.undo_ram_bytes
        self.activeRecipeR = cValue.active_recipe_r.isFinite ? min(max(cValue.active_recipe_r, 0), 1) : 0.14
        self.activeRecipeG = cValue.active_recipe_g.isFinite ? min(max(cValue.active_recipe_g, 0), 1) : 0.24
        self.activeRecipeB = cValue.active_recipe_b.isFinite ? min(max(cValue.active_recipe_b, 0), 1) : 0.65
    }
}

public struct StudioToast: Identifiable, Equatable, Sendable {
    public let id = UUID()
    public let message: String
    public let detail: String?
    public let swatchR: Float?
    public let swatchG: Float?
    public let swatchB: Float?

    public init(
        message: String,
        detail: String?,
        swatchR: Float? = nil,
        swatchG: Float? = nil,
        swatchB: Float? = nil
    ) {
        self.message = message
        self.detail = detail
        self.swatchR = swatchR
        self.swatchG = swatchG
        self.swatchB = swatchB
    }

    public var swatchColor: Color? {
        guard let r = swatchR, let g = swatchG, let b = swatchB else { return nil }
        return Color(.displayP3, red: Double(r), green: Double(g), blue: Double(b), opacity: 1.0)
    }
}

public struct OptionDragHUDState: Equatable, Sendable {
    public var locationYDown: CGPoint
    public var sizePx: Float
    public var water: Float
    public var showWater: Bool

    public init(locationYDown: CGPoint, sizePx: Float, water: Float, showWater: Bool) {
        self.locationYDown = locationYDown
        self.sizePx = sizePx
        self.water = water
        self.showWater = showWater
    }
}

public enum RadialMenuReleaseOutcome: Equatable, Sendable {
    case keepOpenInCenter
    case selectSector(Int)
    case cancelOutside
}

public struct RadialMenuState: Equatable, Sendable {
    public static let sectorCount: Int = 8
    public static let defaultRingRadius: CGFloat = 96
    public static let defaultEdgeMargin: CGFloat = 46
    public static let defaultInnerDeadzoneRadius: CGFloat = 34
    public static let defaultOuterCancelRadius: CGFloat = 175

    public var isOpen: Bool
    public var centerYDown: CGPoint
    public var hoveredIndex: Int?
    public var isDragActive: Bool

    public var center: CGPoint {
        get { centerYDown }
        set { centerYDown = newValue }
    }

    public init(
        isOpen: Bool = false,
        centerYDown: CGPoint = .zero,
        hoveredIndex: Int? = nil,
        isDragActive: Bool = false
    ) {
        self.isOpen = isOpen
        self.centerYDown = centerYDown
        self.hoveredIndex = hoveredIndex
        self.isDragActive = isDragActive
    }

    /// Computes the exact single clamped radial origin used by BOTH `RadialMenuView` rendering
    /// and `CanvasNSView` angle/sector hit-testing.
    public static func clampedCenter(
        for point: CGPoint,
        in containerSize: CGSize,
        outerRadius: CGFloat = defaultRingRadius,
        margin: CGFloat = defaultEdgeMargin
    ) -> CGPoint {
        let pad = max(outerRadius + margin, 0)
        let w = max(containerSize.width, 0)
        let h = max(containerSize.height, 0)
        let px = point.x.isFinite ? point.x : w * 0.5
        let py = point.y.isFinite ? point.y : h * 0.5
        let cx = w <= pad * 2 ? w * 0.5 : min(max(px, pad), w - pad)
        let cy = h <= pad * 2 ? h * 0.5 : min(max(py, pad), h - pad)
        return CGPoint(x: cx, y: cy)
    }

    /// Fixed 8-sector muscle-memory petal angles (45° per sector):
    /// 0 (N, -90°), 1 (NE, -45°), 2 (E, 0°), 3 (SE, +45°),
    /// 4 (S, +90°), 5 (SW, +135°), 6 (W, 180°), 7 (NW, -135°).
    public static func angleRadians(forSector index: Int) -> Double {
        -Double.pi * 0.5 + (Double(index) / Double(sectorCount)) * (Double.pi * 2.0)
    }

    /// Resolves which of the 8 fixed sectors a pointer point lands on relative to the clamped center.
    public static func resolveSectorIndex(
        from origin: CGPoint,
        pointer: CGPoint,
        minRadius: CGFloat = defaultInnerDeadzoneRadius,
        maxRadius: CGFloat = defaultOuterCancelRadius
    ) -> Int? {
        let dx = Double(pointer.x - origin.x)
        let dy = Double(pointer.y - origin.y)
        let dist = hypot(dx, dy)
        guard dist >= Double(minRadius), dist <= Double(maxRadius) else { return nil }
        var angle = atan2(dy, dx) + Double.pi * 0.5
        while angle < 0 { angle += Double.pi * 2.0 }
        let sector = (Double.pi * 2.0) / Double(sectorCount)
        let shifted = (angle + sector * 0.5).truncatingRemainder(dividingBy: Double.pi * 2.0)
        let idx = Int(shifted / sector) % sectorCount
        return max(0, min(sectorCount - 1, idx))
    }

    /// Classifies where a right-click / barrel-button drag gesture ended:
    /// - inside inner dead-zone (`< minRadius`): stay open in tap mode
    /// - within radial band (`minRadius...maxRadius`): commit that sector and close
    /// - far outside (`> maxRadius`): cancel gesture and close cleanly
    public static func resolveReleaseOutcome(
        from origin: CGPoint,
        pointer: CGPoint,
        minRadius: CGFloat = defaultInnerDeadzoneRadius,
        maxRadius: CGFloat = defaultOuterCancelRadius
    ) -> RadialMenuReleaseOutcome {
        let dist = hypot(Double(pointer.x - origin.x), Double(pointer.y - origin.y))
        if dist < Double(minRadius) {
            return .keepOpenInCenter
        }
        if let sector = resolveSectorIndex(
            from: origin,
            pointer: pointer,
            minRadius: minRadius,
            maxRadius: maxRadius
        ) {
            return .selectSector(sector)
        }
        return .cancelOutside
    }
}

/// Pre-decoded, resized (max edge 2048 px) Display P3 RGBA8 bitmap for zero-latency 5×5 eyedropper sampling.
public struct ReferenceSamplingBitmap: Equatable, Sendable {
    public static let maxEdge: Int = 2048

    public let width: Int
    public let height: Int
    public let rgba8: [UInt8]

    public init?(width: Int, height: Int, rgba8: [UInt8]) {
        guard width > 0, height > 0, rgba8.count == width * height * 4 else { return nil }
        self.width = width
        self.height = height
        self.rgba8 = rgba8
    }

    /// Averages a 5×5 pixel neighborhood in linear Display P3 light around normalized `(u, v) in [0, 1]²`.
    public func sampleAverage5x5DisplayP3(
        normalizedX u: Double,
        normalizedY v: Double
    ) -> (r: Float, g: Float, b: Float)? {
        guard width > 0, height > 0, u.isFinite, v.isFinite,
              u >= 0.0, u <= 1.0, v >= 0.0, v <= 1.0 else {
            return nil
        }
        let cx = min(max(Int((u * Double(width)).rounded(.down)), 0), width - 1)
        let cy = min(max(Int((v * Double(height)).rounded(.down)), 0), height - 1)

        var sumR = 0.0
        var sumG = 0.0
        var sumB = 0.0
        var count = 0

        for dy in -2...2 {
            let py = min(max(cy + dy, 0), height - 1)
            let rowOffset = py * width * 4
            for dx in -2...2 {
                let px = min(max(cx + dx, 0), width - 1)
                let idx = rowOffset + px * 4
                let r = Double(rgba8[idx]) / 255.0
                let g = Double(rgba8[idx + 1]) / 255.0
                let b = Double(rgba8[idx + 2]) / 255.0
                sumR += StudioModel.displayP3ToLinear(r)
                sumG += StudioModel.displayP3ToLinear(g)
                sumB += StudioModel.displayP3ToLinear(b)
                count += 1
            }
        }
        guard count > 0 else { return nil }
        let inv = 1.0 / Double(count)
        return (
            Float(StudioModel.linearToDisplayP3(sumR * inv)),
            Float(StudioModel.linearToDisplayP3(sumG * inv)),
            Float(StudioModel.linearToDisplayP3(sumB * inv))
        )
    }
}

// MARK: - Main Studio Model

@MainActor
@Observable
public final class StudioModel {
    public static let minBrushSize: Float = 2.0
    public static let maxBrushSize: Float = 320.0
    public static let autosaveIntervalSeconds: Int = 60
    public static let maxFavoriteTools: Int = 6
    public static let savedMixtureSlotCount: Int = 8
    public static let brushPreviewWidth: Int = 420
    public static let brushPreviewHeight: Int = 96

    private static let dryBrushFrictionMinSpacing: Float = 1.38
    private static let dryBrushFrictionMinJitter: Float = 0.24

    private static let favoriteToolsDefaultsKey = "avpp.favoriteTools"
    private static let savedMixturesDefaultsKey = "avpp.savedMixtures"
    static let toolMemoriesDefaultsKey = "avpp.toolMemoriesV2"
    private static let limitedHarmonyDefaultsKey = "avpp.limitedHarmony"
    private static let referenceBookmarkDefaultsKey = "avpp.referenceImageBookmark"

    private static let referenceCIContext: CIContext = {
        let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        return CIContext(options: [
            .workingColorSpace: p3,
            .outputColorSpace: p3,
        ])
    }()

    public let engineBridge = EngineBridge()
    public let factoryPigments: [PigmentMetadata]
    public let recentDocumentsStore: RecentDocumentsStore
    public let autosaveManager: AutosaveManager

    @ObservationIgnored
    private let userDefaults: UserDefaults

    @ObservationIgnored
    private let toolMemoryDebounceInterval: Duration

    @ObservationIgnored
    private let systemRecentDocumentRecorder: @MainActor (URL) -> Void

    @ObservationIgnored
    private var toolMemoryPersistTask: Task<Void, Never>?

    @ObservationIgnored
    private var hasPendingToolMemoryPersistence: Bool = false

    @ObservationIgnored
    private var suppressToolMemoryPersistence: Bool = false

    @ObservationIgnored
    private var pendingRecoveryURL: URL? = nil

    @ObservationIgnored
    private var restoredRecoveryURL: URL? = nil

    @ObservationIgnored
    private var nextTrayWellIndex: Int = 0

    @ObservationIgnored
    private var brushPreviewGeneration: UInt64 = 1

    @ObservationIgnored
    private var brushPreviewRenderedGeneration: [ToolChoice: UInt64] = [:]

    @ObservationIgnored
    private var brushPreviewTask: Task<Void, Never>?

    @ObservationIgnored
    private var activeSecurityScopedReferenceURL: URL?

    @ObservationIgnored
    private var referenceDisplayCGImage: CGImage?

    @ObservationIgnored
    private var referenceToneCache: [ReferenceToneMode: CGImage] = [:]

    @ObservationIgnored
    public private(set) var referenceSamplingBitmap: ReferenceSamplingBitmap?

    @ObservationIgnored
    private var preFrictionDynamicsByTool: [ToolChoice: (spacingScale: Float, jitter: Float)] = [:]

    public var customPigments: [Int: PigmentMetadata] = [:]
    public var selectedPigmentSet: PigmentSetChoice = .classic14

    public var activeRecipe: PigmentRecipeModel = .single(slot: 0, water: 0.65, load: 0.72)
    public var activeRecipeSwatchColor: Color = Color(.displayP3, red: 0.14, green: 0.24, blue: 0.65, opacity: 1.0)
    public var hasCustomSampledSwatch: Bool = false

    public var selectedTool: ToolChoice = .watercolorRound
    public var lastWatercolorPaintTool: ToolChoice = .watercolorRound
    public var recentTools: [ToolChoice] = [.watercolorRound, .watercolorMop, .graphite2B]
    public var favoriteTools: [ToolChoice] = ToolChoice.favoriteStudioTools
    public var savedMixtures: [SavedMixtureSlot?] = Array(repeating: nil, count: StudioModel.savedMixtureSlotCount)
    private var toolMemories: [ToolChoice: ToolMemory]

    public var stylusEraserActive: Bool = false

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
            activeRecipe.water = clamped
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
            activeRecipe.load = clamped
            engineBridge.setBrushLoad(clamped)
        }
    }

    /// Active canvas format preset. Mutated strictly through clean document creation or loading —
    /// never via a destructive property setter.
    public private(set) var canvasPreset: CanvasPresetChoice = .preset2K

    /// Staged format requested by the user in «Formato del pliego», awaiting explicit confirmation
    /// before replacing the current canvas via `createNewDocument(...)`.
    public var pendingCanvasPresetChange: CanvasPresetChoice? = nil

    public var supportKind: SupportKindChoice = .coldPress
    public var supportWarmth: Float = 0.35

    public var paperHumidity: Float = 0.35 {
        didSet {
            let clamped: Float = paperHumidity.isFinite
                ? min(max(paperHumidity, 0.0), 1.0)
                : (oldValue.isFinite ? min(max(oldValue, 0.0), 1.0) : 0.35)
            if clamped != paperHumidity {
                paperHumidity = clamped
            }
        }
    }

    public var renderMoistureMap: Bool = false {
        didSet { engineBridge.setRenderMode(moistureMap: renderMoistureMap) }
    }

    public var dryingPaused: Bool = false {
        didSet { engineBridge.setDryingPaused(dryingPaused) }
    }

    public var dryingSpeed: Float = 1.0 {
        didSet {
            let clamped = min(max(dryingSpeed, 0.4), 2.5)
            if clamped != dryingSpeed {
                dryingSpeed = clamped
                return
            }
            engineBridge.setDryingSpeed(clamped)
        }
    }

    public var stabilization: StabilizationChoice = .directOneEuro {
        didSet { engineBridge.setStabilization(stabilization) }
    }

    public var pressurePreset: PressurePresetChoice = .balanced
    public var pressureSpline: PressureSplineState = .fromPreset(.balanced)

    public var studioTheme: StudioThemeChoice {
        didSet {
            userDefaults.set(Int(studioTheme.rawValue), forKey: "avpp.studioTheme")
            engineBridge.setStudioTheme(studioTheme)
            onThemeChanged?(studioTheme)
        }
    }

    public var handedness: HandednessChoice {
        didSet {
            userDefaults.set(handedness.rawValue, forKey: "avpp.handedness")
        }
    }

    public var cursorStyle: CursorStyleChoice {
        didSet {
            userDefaults.set(cursorStyle.rawValue, forKey: "avpp.cursorStyle")
            onBrushVisualChanged?()
        }
    }

    public var showTelemetryHUD: Bool {
        didSet {
            userDefaults.set(showTelemetryHUD, forKey: "avpp.showTelemetryHUD")
            if showTelemetryHUD {
                engineBridge.onCanvasNeedsRedraw?()
            }
        }
    }

    public var gravityX: Float = 0.0
    public var gravityY: Float = 0.0
    public var isGravityExpanded: Bool = false

    // Chrome & collapsible palette states
    public var isFocusMode: Bool = false
    public var isActivelyPainting: Bool = false
    public var isPaletteOpen: Bool = false
    public var isPalettePinned: Bool = false
    public var isToolDrawerExpanded: Bool = false
    public var isBrushGalleryOpen: Bool = false
    public var isShortcutsGuideOpen: Bool = false
    public var selectedGalleryCategory: ToolCategoryChoice = .watercolor
    public var mixingTrayMode: MixingTrayModeChoice = .mixBrush

    /// Lazily cached GPU-rendered real-media brushstroke preview strips (`engine_render_brush_preview_rgba8`).
    public var brushPreviews: [ToolChoice: CGImage] = [:]

    /// Live viewport bounds size in points, synced by `CanvasNSView` for exact 100 % zoom math.
    public var viewportViewSize: CGSize = CGSize(width: 1440, height: 900)

    // Popovers, Sheets & Transient Dialog Drafts (kept in @Observable for full Swift 6 CLT portability)
    public var isLayersPopoverOpen: Bool = false
    public var isSupportPopoverOpen: Bool = false
    public var isPreferencesPopoverOpen: Bool = false
    public var isBrushDynamicsPopoverOpen: Bool = false {
        didSet {
            if !isBrushDynamicsPopoverOpen && liveStylusPressure != 0.0 {
                liveStylusPressure = 0.0
            }
        }
    }
    public var isNewDocumentSheetOpen: Bool = false
    public var isExportImageSheetOpen: Bool = false
    public var isCustomPigmentPopoverOpen: Bool = false

    // Floating Reference Image Panel state
    public var isReferenceWindowOpen: Bool = false
    public var referenceImage: NSImage? = nil
    public var referenceImageURL: URL? = nil
    public var referenceOpacity: Double = 1.0
    public var referenceGrayscale: Bool = false {
        didSet {
            guard oldValue != referenceGrayscale else { return }
            if referenceGrayscale && referenceToneMode == .original {
                referenceToneMode = .grayscale
            } else if !referenceGrayscale && referenceToneMode != .original {
                referenceToneMode = .original
            }
        }
    }
    public var referenceToneMode: ReferenceToneMode = .original {
        didSet {
            guard oldValue != referenceToneMode else { return }
            let shouldBeGrayscale = referenceToneMode != .original
            if referenceGrayscale != shouldBeGrayscale {
                referenceGrayscale = shouldBeGrayscale
            }
        }
    }
    public var referenceFlipHorizontal: Bool = false
    public var referenceZoom: Double = 1.0
    public var referencePanOffset: CGSize = .zero
    public var referenceAlwaysOnTop: Bool = true
    public var isReferenceEyedropperActive: Bool = false
    public var lastReferenceSampledColor: Color? = nil
    public var lastReferenceAchievedColor: Color? = nil
    public var lastReferenceDeltaE: Double? = nil
    public var referenceDragStartOffset: CGSize? = nil
    public var referenceZoomAtGestureStart: Double? = nil
    public var referenceLastViewportSize: CGSize = .zero
    public var referenceLastFittedSize: CGSize = .zero
    public var isReferenceDropTargeted: Bool = false
    public var onOpenReferencePanelRequested: (() -> Void)? = nil

    // Wave 2 Atelier studio delights (limited harmony, live stylus pressure, saved mix rename, text-field undo guard)
    public var liveStylusPressure: Float = 0.0
    public var isLimitedHarmonyEnabled: Bool {
        didSet {
            if oldValue != isLimitedHarmonyEnabled {
                userDefaults.set(isLimitedHarmonyEnabled, forKey: Self.limitedHarmonyDefaultsKey)
            }
        }
    }
    public var isEditingTextField: Bool = false
    public var renamingSavedMixtureIndex: Int? = nil
    public var savedMixtureRenameDraft: String = ""

    public var customPigmentNameDraft: String = ""
    public var customPigmentColorDraft: Color = Color(.displayP3, red: 0.24, green: 0.56, blue: 0.52, opacity: 1.0)
    public var customPigmentOpacityDraft: CustomOpacityChoice = .transparent
    public var customPigmentSlotDraft: Int = 14

    public var renamingLayerID: UInt64? = nil
    public var layerRenameDraft: String = ""

    public var newDocPresetDraft: CanvasPresetChoice = .preset2K
    public var newDocSupportDraft: SupportKindChoice = .coldPress
    public var newDocWarmthDraft: Float = 0.35

    public var exportFormatDraft: ExportFormatChoice = .png8DisplayP3
    public var aboutShowsLicense: Bool = false

    // Layers & Mixing Tray
    public var layers: [LayerItem] = []
    public var activeLayerIndex: Int = 0
    public var mixingTrayImage: CGImage?
    public var mixingTrayRevision: Int = 0

    // Document Lifecycle, Finder Cold-Launch Queue, Recents & Crash Recovery
    public var currentDocumentURL: URL? {
        didSet {
            if oldValue != currentDocumentURL {
                notifyWindowMetadataChanged()
            }
        }
    }

    public var hasUnsavedChanges: Bool = false {
        didSet {
            if oldValue != hasUnsavedChanges {
                notifyWindowMetadataChanged()
            }
        }
    }

    public var pendingOpenDocumentURLs: [URL] = []
    public var recentDocumentURLs: [URL] = []
    public var isRecoveryBannerVisible: Bool = false
    public var recoveryTimestamp: Date? = nil

    public var camera: ViewportCamera = ViewportCamera()
    public var telemetry: TelemetrySnapshot = TelemetrySnapshot()
    /// Fine-grained discrete engine status properties decoupled from 12–30 Hz `fps`/`gpuFrameMs`
    /// telemetry polling so chrome bars, commands, and `RadialMenuView` never re-evaluate on frame-time jitter.
    public var canUndo: Bool = false
    public var canRedo: Bool = false
    public var wetStatus: WetStatus = .dry
    public var telemetryLayerCount: UInt32 = 1
    public var telemetryActiveRecipeR: Float = 0.14
    public var telemetryActiveRecipeG: Float = 0.24
    public var telemetryActiveRecipeB: Float = 0.65
    public var radialMenu: RadialMenuState = RadialMenuState()
    public var optionDragHUD: OptionDragHUDState?
    public var toast: StudioToast?

    @ObservationIgnored
    private var toastTask: Task<Void, Never>?

    @ObservationIgnored
    private var autosaveTask: Task<Void, Never>?

    @ObservationIgnored
    public var onBrushVisualChanged: (() -> Void)?

    @ObservationIgnored
    public var onThemeChanged: ((StudioThemeChoice) -> Void)?

    @ObservationIgnored
    public var onWindowMetadataChanged: ((_ title: String, _ isEdited: Bool) -> Void)?

    @ObservationIgnored
    public var onOpenAboutWindow: (() -> Void)?

    @ObservationIgnored
    public var onRequestCanvasSample: (() -> Void)?

    public init(
        userDefaults: UserDefaults = .standard,
        recentDocumentsStore: RecentDocumentsStore? = nil,
        autosaveManager: AutosaveManager? = nil,
        toolMemoryDebounceInterval: Duration = .milliseconds(275),
        systemRecentDocumentRecorder: (@MainActor (URL) -> Void)? = nil
    ) {
        self.userDefaults = userDefaults
        self.toolMemoryDebounceInterval = toolMemoryDebounceInterval
        self.systemRecentDocumentRecorder = systemRecentDocumentRecorder ?? { url in
            NSDocumentController.shared.noteNewRecentDocumentURL(url)
        }
        let resolvedRecents = recentDocumentsStore ?? RecentDocumentsStore(defaults: userDefaults)
        self.recentDocumentsStore = resolvedRecents
        self.autosaveManager = autosaveManager ?? AutosaveManager()

        let catalog = PigmentMetadata.loadFactoryCatalog()
        self.factoryPigments = catalog

        let loadedMemories = Self.loadToolMemories(from: userDefaults)
        self.toolMemories = loadedMemories

        let savedTheme = userDefaults.object(forKey: "avpp.studioTheme") as? Int
        self.studioTheme = savedTheme.flatMap { StudioThemeChoice(rawValue: UInt32($0)) } ?? .lightStone

        let savedHand = userDefaults.string(forKey: "avpp.handedness")
        self.handedness = savedHand.flatMap { HandednessChoice(rawValue: $0) } ?? .rightHanded

        let savedCursor = userDefaults.string(forKey: "avpp.cursorStyle")
        self.cursorStyle = savedCursor.flatMap { CursorStyleChoice(rawValue: $0) } ?? .brushContour

        if userDefaults.object(forKey: "avpp.showTelemetryHUD") != nil {
            self.showTelemetryHUD = userDefaults.bool(forKey: "avpp.showTelemetryHUD")
        } else {
            self.showTelemetryHUD = false
        }

        self.isLimitedHarmonyEnabled = userDefaults.bool(forKey: Self.limitedHarmonyDefaultsKey)

        self.favoriteTools = Self.loadFavoriteTools(from: userDefaults)
        self.savedMixtures = Self.loadSavedMixtures(from: userDefaults)
        self.recentDocumentURLs = resolvedRecents.recentURLs()

        self.suppressToolMemoryPersistence = true
        if let initialMemory = loadedMemories[self.selectedTool] {
            self.brushSize = initialMemory.size
            self.brushWater = initialMemory.water
            self.brushLoad = initialMemory.load
            self.brushDynamics = initialMemory.dynamics
            self.activeRecipe.water = initialMemory.water
            self.activeRecipe.load = initialMemory.load
        }
        self.suppressToolMemoryPersistence = false

        if let pb29 = catalog.first {
            self.activeRecipeSwatchColor = pb29.swatchColor
        }
    }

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
    private func scheduleToolMemoryPersistence() {
        hasPendingToolMemoryPersistence = true
        toolMemoryPersistTask?.cancel()
        let delay = toolMemoryDebounceInterval
        toolMemoryPersistTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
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

    private func persistToolMemoriesNow() {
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

    private func performStudioAnimation(_ animation: Animation?, _ body: () -> Void) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            body()
        } else {
            withAnimation(animation, body)
        }
    }

    /// True while any transient popover or floating parameter panel is open over the studio.
    public var hasOpenTransientPopover: Bool {
        isLayersPopoverOpen
            || isSupportPopoverOpen
            || isPreferencesPopoverOpen
            || isCustomPigmentPopoverOpen
            || isBrushDynamicsPopoverOpen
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

    private static func loadSavedMixtures(from defaults: UserDefaults) -> [SavedMixtureSlot?] {
        guard let data = defaults.data(forKey: savedMixturesDefaultsKey),
              let decoded = try? JSONDecoder().decode([SavedMixtureSlot?].self, from: data) else {
            return Array(repeating: nil, count: savedMixtureSlotCount)
        }
        var normalized: [SavedMixtureSlot?] = Array(repeating: nil, count: savedMixtureSlotCount)
        for (idx, item) in decoded.prefix(savedMixtureSlotCount).enumerated() {
            normalized[idx] = item
        }
        return normalized
    }

    private func persistSavedMixtures() {
        if let data = try? JSONEncoder().encode(savedMixtures) {
            userDefaults.set(data, forKey: Self.savedMixturesDefaultsKey)
        }
    }

    // MARK: - Derived Properties

    public var activeCanvasSize: CGSize {
        if telemetry.canvasWidth > 0 && telemetry.canvasHeight > 0 {
            return CGSize(width: CGFloat(telemetry.canvasWidth), height: CGFloat(telemetry.canvasHeight))
        }
        return canvasPreset.pixelSize
    }

    public var gravityAngleDegrees: Double {
        let mag = min(hypot(Double(gravityX), Double(gravityY)), 1.0)
        return mag * 45.0
    }

    public var gravityTiltFraction: Float {
        min(max(Float(gravityAngleDegrees / 45.0), 0.0), 1.0)
    }

    public var wetOnWetFlowEnabled: Bool {
        get { dryingPaused }
        set { dryingPaused = newValue }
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

    public var currentMedium: MediumFamily {
        selectedTool.medium
    }

    public var activeDisplayRecipeColor: Color {
        if activeRecipe.isCleanWater {
            return Color(.displayP3, red: 0.78, green: 0.90, blue: 0.98, opacity: 0.85)
        }
        if hasCustomSampledSwatch {
            return activeRecipeSwatchColor
        }
        return Color(
            .displayP3,
            red: Double(min(max(telemetryActiveRecipeR, 0), 1)),
            green: Double(min(max(telemetryActiveRecipeG, 0), 1)),
            blue: Double(min(max(telemetryActiveRecipeB, 0), 1)),
            opacity: 1.0
        )
    }

    public var activeSwatchColor: Color {
        activeDisplayRecipeColor
    }

    public var activeRecipeTitle: String {
        if activeRecipe.isCleanWater {
            return "Agua limpia"
        }
        let comps = activeRecipe.topComponents
        if comps.isEmpty {
            return "Agua limpia"
        }
        if comps.count == 1, let meta = pigmentMetadata(forSlot: comps[0].slot) {
            return meta.name
        }
        let names = comps.prefix(2).compactMap { pigmentMetadata(forSlot: $0.slot)?.code }
        return names.isEmpty ? "Mezcla activa" : "Mezcla · " + names.joined(separator: " + ")
    }

    public var activeRecipeSubtitle: String {
        if activeRecipe.isCleanWater {
            return "Vaso de agua · \(Int((brushWater * 100).rounded()))% humedad"
        }
        let comps = activeRecipe.topComponents
        if comps.count == 1, let meta = pigmentMetadata(forSlot: comps[0].slot) {
            return "\(meta.code) · \(Int((brushWater * 100).rounded()))% agua"
        }
        return comps.map { comp in
            let code = pigmentMetadata(forSlot: comp.slot)?.code ?? "S\(comp.slot + 1)"
            return "\(code) \(Int((comp.fraction * 100).rounded()))%"
        }.joined(separator: " · ")
    }

    public var pausedWetLayerCount: Int {
        layers.filter { $0.wetStatus == .wetPaused }.count
    }

    public var showsLayerMemoryAdvisory: Bool {
        layers.count > 12 || pausedWetLayerCount > 3
    }

    public var activeLayer: LayerItem? {
        guard activeLayerIndex >= 0, activeLayerIndex < layers.count else {
            return layers.first
        }
        return layers[activeLayerIndex]
    }

    public var documentDisplayTitle: String {
        currentDocumentURL?.deletingPathExtension().lastPathComponent ?? "Obra sin título"
    }

    /// Schedules coalesced, frame-sliced Retina (`420×96`) GPU brushstroke previews with off-main-thread
    /// `CGImage` construction so the UI never stutters.
    public func ensureBrushPreviewsLoaded(for tools: [ToolChoice]? = nil) {
        guard engineBridge.isAttached else { return }
        let generation = brushPreviewGeneration
        let requested = tools ?? ToolChoice.allCases
        let staleTools = requested.filter { tool in
            brushPreviews[tool] == nil || brushPreviewRenderedGeneration[tool] != generation
        }
        guard !staleTools.isEmpty else { return }

        scheduleBrushPreviewBatch(tools: staleTools, generation: generation, debounceMilliseconds: 0)
    }

    /// Invalidates cached brushstroke previews (e.g. when pigment recipe or cotton paper changes)
    /// and smoothly refreshes visible previews in the background without blanking existing images.
    public func invalidateBrushPreviews(debounceMilliseconds: UInt64 = 140) {
        brushPreviewGeneration &+= 1
        guard engineBridge.isAttached else { return }

        var priorityTools: [ToolChoice] = [selectedTool]
        if isBrushGalleryOpen {
            for tool in selectedGalleryCategory.tools where !priorityTools.contains(tool) {
                priorityTools.append(tool)
            }
        }
        scheduleBrushPreviewBatch(
            tools: priorityTools,
            generation: brushPreviewGeneration,
            debounceMilliseconds: debounceMilliseconds
        )
    }

    private func scheduleBrushPreviewBatch(
        tools: [ToolChoice],
        generation: UInt64,
        debounceMilliseconds: UInt64
    ) {
        brushPreviewTask?.cancel()
        brushPreviewTask = Task { [weak self] in
            if debounceMilliseconds > 0 {
                try? await Task.sleep(for: .milliseconds(debounceMilliseconds))
            }
            for tool in tools {
                guard !Task.isCancelled, let self else { return }
                guard self.engineBridge.isAttached, self.brushPreviewGeneration == generation else { return }

                // Pause background preview rendering while the artist is actively painting a stroke.
                while self.isActivelyPainting {
                    try? await Task.sleep(for: .milliseconds(32))
                    guard !Task.isCancelled, self.brushPreviewGeneration == generation else { return }
                }

                await Task.yield()
                guard !Task.isCancelled, self.brushPreviewGeneration == generation else { return }
                if self.brushPreviewRenderedGeneration[tool] == generation && self.brushPreviews[tool] != nil {
                    continue
                }

                guard let raw = self.engineBridge.renderBrushPreviewRGBA8(
                    tool: tool,
                    width: Self.brushPreviewWidth,
                    height: Self.brushPreviewHeight
                ) else {
                    continue
                }

                let image = await Self.buildRetinaPreviewImageOffMain(
                    rgba8Data: raw.data,
                    width: raw.width,
                    height: raw.height
                )

                guard !Task.isCancelled, self.brushPreviewGeneration == generation else { return }
                if let image {
                    self.brushPreviews[tool] = image
                    self.brushPreviewRenderedGeneration[tool] = generation
                }

                // Yield cleanly between cards so 120 Hz Metal presentation stays butter-smooth
                // while taking advantage of ~5 ms single-encoder GPU brush previews.
                try? await Task.sleep(for: .milliseconds(2))
            }
        }
    }

    private nonisolated static func buildRetinaPreviewImageOffMain(
        rgba8Data: Data,
        width: Int,
        height: Int
    ) async -> CGImage? {
        EngineBridge.makeDisplayP3Image(rgba8Data: rgba8Data, width: width, height: height)
    }

    public func pigmentMetadata(forSlot slot: Int) -> PigmentMetadata? {
        if slot >= 0 && slot < factoryPigments.count {
            return factoryPigments[slot]
        }
        return customPigments[slot]
    }

    public func visibleFactoryPigments() -> [PigmentMetadata] {
        selectedPigmentSet.pigmentIndices.compactMap { idx in
            idx < factoryPigments.count ? factoryPigments[idx] : nil
        }
    }

    // MARK: - Window Metadata & Dirty Tracking

    public func markDocumentDirty() {
        if !hasUnsavedChanges {
            hasUnsavedChanges = true
        }
    }

    public func notifyWindowMetadataChanged() {
        onWindowMetadataChanged?(documentDisplayTitle, hasUnsavedChanges)
    }

    // MARK: - Finder Cold-Launch Queue, Recents & Crash-Safe Autosave

    /// Queues `.avpp` URLs received before the Metal engine is attached (Finder cold launch).
    public func enqueueOpenDocumentURLs(_ urls: [URL]) {
        let avppURLs = urls
            .map(\.standardizedFileURL)
            .filter { $0.isFileURL && $0.pathExtension.lowercased() == "avpp" }
        guard !avppURLs.isEmpty else { return }
        for url in avppURLs where !pendingOpenDocumentURLs.contains(url) {
            pendingOpenDocumentURLs.append(url)
        }
    }

    /// Invoked immediately after `CanvasNSView` attaches the Rust Metal engine and syncs config.
    /// 1. Drains and loads any Finder cold-launch `.avpp` URLs;
    /// 2. Otherwise checks for a crash-recovery snapshot and surfaces the recovery banner;
    /// 3. Arms the 60 s crash-safe periodic autosave loop and syncs window metadata.
    public func handleEngineAttached() {
        startAutosaveLoop()
        ensureBrushPreviewsLoaded(for: [selectedTool] + favoriteTools)
        if referenceImage == nil {
            restoreSavedReferenceImageIfAvailable()
        }

        if !pendingOpenDocumentURLs.isEmpty {
            let queued = pendingOpenDocumentURLs
            pendingOpenDocumentURLs.removeAll()
            for url in queued where url.pathExtension.lowercased() == "avpp" {
                _ = loadDocument(from: url)
            }
        } else if let candidateURL = autosaveManager.activeRecoverySnapshotURL {
            pendingRecoveryURL = candidateURL
            recoveryTimestamp = autosaveManager.recoveryTimestamp(for: candidateURL)
            isRecoveryBannerVisible = true
        }

        notifyWindowMetadataChanged()
    }

    public func refreshRecentDocuments() {
        let updated = recentDocumentsStore.recentURLs()
        if updated != recentDocumentURLs {
            recentDocumentURLs = updated
        }
    }

    public func clearRecentDocuments() {
        recentDocumentsStore.clear()
        recentDocumentURLs = []
    }

    private func startAutosaveLoop() {
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(StudioModel.autosaveIntervalSeconds))
                guard !Task.isCancelled, let self else { break }
                self.performPeriodicAutosaveIfNeeded()
            }
        }
    }

    @discardableResult
    public func performPeriodicAutosaveIfNeeded() -> Bool {
        guard hasUnsavedChanges,
              engineBridge.isAttached,
              !isActivelyPainting,
              !isRecoveryBannerVisible else {
            return false
        }
        return autosaveManager.writeRecoveryAtomically { path in
            engineBridge.saveAvpp(path: path)
        }
    }

    @discardableResult
    public func restoreAutosaveRecovery() -> Bool {
        guard let recoveryURL = pendingRecoveryURL ?? autosaveManager.activeRecoverySnapshotURL else {
            isRecoveryBannerVisible = false
            recoveryTimestamp = nil
            pendingRecoveryURL = nil
            return false
        }

        let ok = engineBridge.loadAvpp(path: recoveryURL.path)
        if ok {
            currentDocumentURL = nil
            autosaveManager.bindToDocument(url: nil)
            restoredRecoveryURL = recoveryURL
            pendingRecoveryURL = nil
            syncDocumentStateAfterLoad()
            isRecoveryBannerVisible = false
            recoveryTimestamp = nil
            hasUnsavedChanges = true
            notifyWindowMetadataChanged()
            showToast(message: "Recuperación automática restaurada", detail: "Guarda tu obra con ⌘S")
        } else {
            autosaveManager.clearSnapshot(at: recoveryURL)
            pendingRecoveryURL = nil
            isRecoveryBannerVisible = false
            recoveryTimestamp = nil
            showToast(message: "No se pudo restaurar la recuperación automática", detail: nil)
        }
        return ok
    }

    public func discardAutosaveRecovery() {
        if let recoveryURL = pendingRecoveryURL ?? autosaveManager.activeRecoverySnapshotURL {
            autosaveManager.clearSnapshot(at: recoveryURL)
        } else {
            autosaveManager.clearRecovery()
        }
        pendingRecoveryURL = nil
        isRecoveryBannerVisible = false
        recoveryTimestamp = nil
        showToast(message: "Recuperación automática descartada", detail: nil)
    }

    /// Flushes debounced persistence, cancels periodic autosave, and removes the active session's
    /// recovery file on normal clean termination so the recovery banner appears only after an unexpected crash.
    public func prepareForCleanTermination() {
        flushPendingToolMemoryPersistence()
        brushPreviewTask?.cancel()
        brushPreviewTask = nil
        autosaveTask?.cancel()
        autosaveTask = nil
        if let scopedURL = activeSecurityScopedReferenceURL {
            scopedURL.stopAccessingSecurityScopedResource()
            activeSecurityScopedReferenceURL = nil
        }
        autosaveManager.clearRecovery()
        if let restoredURL = restoredRecoveryURL {
            autosaveManager.clearSnapshot(at: restoredURL)
            restoredRecoveryURL = nil
        }
        pendingRecoveryURL = nil
        isRecoveryBannerVisible = false
        recoveryTimestamp = nil
    }

    // MARK: - Tool Selection, Customizable Favorites & Brush Dynamics

    public func isFavoriteTool(_ tool: ToolChoice) -> Bool {
        favoriteTools.contains(tool)
    }

    public func favoriteSlotNumber(for tool: ToolChoice) -> Int? {
        favoriteTools.firstIndex(of: tool).map { $0 + 1 }
    }

    public func toggleFavoriteTool(_ tool: ToolChoice) {
        if let existingIdx = favoriteTools.firstIndex(of: tool) {
            guard favoriteTools.count > 1 else {
                showToast(message: "Debe quedar al menos un útil favorito", detail: nil)
                return
            }
            favoriteTools.remove(at: existingIdx)
            persistFavoriteTools()
            showToast(message: "Quitado de favoritos", detail: tool.name)
            return
        }

        if favoriteTools.count >= Self.maxFavoriteTools {
            favoriteTools.removeLast()
        }
        favoriteTools.append(tool)
        persistFavoriteTools()
        let slot = favoriteTools.count
        showToast(message: "Fijado en favoritos (tecla \(slot))", detail: tool.name)
    }

    public func resetFavoriteTools() {
        favoriteTools = ToolChoice.favoriteStudioTools
        persistFavoriteTools()
    }

    public func resetBrushDynamics() {
        preFrictionDynamicsByTool.removeValue(forKey: selectedTool)
        brushDynamics = .default
        persistToolMemoriesNow()
        showToast(message: "Dinámica restablecida", detail: selectedTool.name)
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

    /// Opens the fixed 8-sector radial quick menu, computing the clamped center ONCE so
    /// both `RadialMenuView` rendering and `CanvasNSView` angle hit-testing share the exact origin.
    public func openRadialMenu(
        at point: CGPoint,
        in containerSize: CGSize,
        isDragActive: Bool = false
    ) {
        let clamped = RadialMenuState.clampedCenter(for: point, in: containerSize)
        radialMenu = RadialMenuState(
            isOpen: true,
            centerYDown: clamped,
            hoveredIndex: nil,
            isDragActive: isDragActive
        )
    }

    /// Atomically closes the radial menu and clears any hovered sector or drag state.
    public func closeRadialMenu() {
        guard radialMenu.isOpen || radialMenu.hoveredIndex != nil || radialMenu.isDragActive else { return }
        radialMenu.isOpen = false
        radialMenu.hoveredIndex = nil
        radialMenu.isDragActive = false
    }

    public func selectTool(_ tool: ToolChoice) {
        if selectedTool != tool {
            toolMemories[selectedTool] = ToolMemory(
                size: brushSize,
                water: brushWater,
                load: brushLoad,
                dynamics: brushDynamics
            )
            persistToolMemoriesNow()
        }

        selectedTool = tool
        selectedGalleryCategory = tool.category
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
        ensureBrushPreviewsLoaded(for: [tool])
        onBrushVisualChanged?()
    }

    public func toggleBrushGallery() {
        performStudioAnimation(.snappy(duration: 0.22)) {
            isBrushGalleryOpen.toggle()
            if isBrushGalleryOpen {
                isFocusMode = false
                if !isPalettePinned {
                    isPaletteOpen = false
                }
                selectedGalleryCategory = selectedTool.category
                ensureBrushPreviewsLoaded(for: selectedGalleryCategory.tools)
            }
        }
    }

    public func closeBrushDynamicsPopover() {
        guard isBrushDynamicsPopoverOpen else { return }
        performStudioAnimation(.easeOut(duration: 0.14)) {
            isBrushDynamicsPopoverOpen = false
        }
    }

    /// Dismisses the highest-priority open studio overlay on `Esc`:
    /// radial quick menu → brush dynamics panel → brush gallery → physical palette.
    @discardableResult
    public func dismissActiveOverlayOnEscape() -> Bool {
        if radialMenu.isOpen {
            performStudioAnimation(.easeOut(duration: 0.11)) {
                closeRadialMenu()
            }
            return true
        }
        if isBrushDynamicsPopoverOpen {
            closeBrushDynamicsPopover()
            return true
        }
        if isBrushGalleryOpen {
            toggleBrushGallery()
            return true
        }
        if isPaletteOpen {
            togglePalette()
            return true
        }
        return false
    }

    public func openPreferences() {
        if isFocusMode {
            isFocusMode = false
        }
        isPreferencesPopoverOpen = true
    }

    public func requestPhysicalCanvasSample() {
        if let handler = onRequestCanvasSample {
            handler()
        } else {
            showToast(
                message: "Muestreo físico (I)",
                detail: "Mantén pulsada la tecla I y haz clic sobre el soporte"
            )
        }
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

    public func selectQuickStrokeStyle(_ style: Int) {
        switch style {
        case 0:
            let next: ToolChoice = (selectedTool == .watercolorMop) ? .watercolorRound : .watercolorMop
            selectTool(next)
        case 1:
            let next: ToolChoice = (selectedTool == .graphite2B) ? .watercolorDryBristle : .graphite2B
            selectTool(next)
        case 2:
            toggleBrushGallery()
        default:
            break
        }
    }

    // MARK: - Pigments, Recipes, Custom Pigments & Mixing Tray

    public func selectPigmentWell(slot: Int) {
        if !selectedTool.usesPigmentLoad {
            selectTool(lastWatercolorPaintTool)
        }
        let targetLoad = brushLoad < 0.15 ? max(selectedTool.defaultLoad, 0.72) : brushLoad
        let targetWater = brushWater < 0.08 ? selectedTool.defaultWater : brushWater
        let recipe = PigmentRecipeModel.single(slot: slot, water: targetWater, load: targetLoad)
        applyRecipe(recipe, customSwatch: pigmentMetadata(forSlot: slot)?.swatchColor)
        if slot < 14 {
            engineBridge.setPigmentIndex(UInt32(slot))
        }
    }

    public func applyRecipe(_ recipe: PigmentRecipeModel, customSwatch: Color? = nil) {
        activeRecipe = recipe
        if let swatch = customSwatch {
            activeRecipeSwatchColor = swatch
            hasCustomSampledSwatch = true
        } else {
            hasCustomSampledSwatch = false
        }
        engineBridge.setPigmentRecipe(recipe)
        brushWater = recipe.water
        brushLoad = recipe.load
        if let dom = recipe.dominantSlot, dom < 14 {
            engineBridge.setPigmentIndex(UInt32(dom))
        }
        invalidateBrushPreviews()
    }

    // MARK: - 8 Saved Mixture Mini-Wells & Direct Pan-to-Well Deposit

    private func resolvedPreviewRGB(for recipe: PigmentRecipeModel) -> (Float, Float, Float) {
        if recipe.isCleanWater {
            return (0.78, 0.90, 0.98)
        }
        if hasCustomSampledSwatch,
           let ns = NSColor(activeRecipeSwatchColor).usingColorSpace(.displayP3) {
            return (
                Float(min(max(ns.redComponent, 0), 1)),
                Float(min(max(ns.greenComponent, 0), 1)),
                Float(min(max(ns.blueComponent, 0), 1))
            )
        }
        if engineBridge.isAttached {
            let t = engineBridge.pollTelemetry()
            return (t.activeRecipeR, t.activeRecipeG, t.activeRecipeB)
        }
        // Analytical Beer-Lambert optical preview fallback when headless / in unit tests
        let total = recipe.totalWeight
        guard total > 1e-4 else { return (0.78, 0.90, 0.98) }
        var logR: Double = 0.0
        var logG: Double = 0.0
        var logB: Double = 0.0
        for (slot, weight) in recipe.slots.enumerated() where weight > 1e-4 {
            let frac = Double(weight / total)
            if let meta = pigmentMetadata(forSlot: slot) {
                logR += frac * log(max(Double(meta.previewR), 0.03))
                logG += frac * log(max(Double(meta.previewG), 0.03))
                logB += frac * log(max(Double(meta.previewB), 0.03))
            }
        }
        let strength = Double(min(max(recipe.load * (1.0 - recipe.water * 0.35), 0.20), 1.0))
        let r = Float(min(max(0.96 * exp(logR * strength), 0.02), 1.0))
        let g = Float(min(max(0.95 * exp(logG * strength), 0.02), 1.0))
        let b = Float(min(max(0.93 * exp(logB * strength), 0.02), 1.0))
        return (r, g, b)
    }

    private func nextMonotonicMixtureTimestamp() -> Double {
        let now = Date().timeIntervalSinceReferenceDate
        let currentMax = savedMixtures.compactMap { $0?.lastUsedTimestamp }.max() ?? 0.0
        return max(now, currentMax + 0.001)
    }

    private func pigmentWeightsByStableKey(for recipe: PigmentRecipeModel) -> [String: Float] {
        var keyed: [String: Float] = [:]
        for (slot, weight) in recipe.slots.enumerated() where weight.isFinite && weight > 1e-4 {
            let key = pigmentMetadata(forSlot: slot)?.stableKey ?? "slot:\(slot)"
            keyed[key, default: 0.0] += weight
        }
        return keyed
    }

    @discardableResult
    public func saveActiveMixture(into slotIndex: Int? = nil) -> Int? {
        guard !activeRecipe.isCleanWater else {
            showToast(message: "Prepara un pigmento antes de guardar", detail: "El útil tiene agua limpia")
            return nil
        }
        let target: Int
        if let explicit = slotIndex {
            guard explicit >= 0 && explicit < Self.savedMixtureSlotCount else { return nil }
            target = explicit
        } else if let firstEmpty = savedMixtures.firstIndex(where: { $0 == nil }) {
            target = firstEmpty
        } else {
            // All 8 slots full: replace the least-recently-used slot cleanly (never blindly slot 1).
            var lruIndex = 0
            var lruTimestamp = Double.greatestFiniteMagnitude
            for idx in 0..<Self.savedMixtureSlotCount {
                let ts = savedMixtures[idx]?.lastUsedTimestamp ?? -Double.greatestFiniteMagnitude
                if ts < lruTimestamp {
                    lruTimestamp = ts
                    lruIndex = idx
                }
            }
            target = lruIndex
        }

        let replacedName = savedMixtures[target]?.name
        let (r, g, b) = resolvedPreviewRGB(for: activeRecipe)
        let entry = SavedMixtureSlot(
            id: target,
            name: activeRecipeTitle,
            recipe: activeRecipe,
            previewR: r,
            previewG: g,
            previewB: b,
            pigmentWeightsByKey: pigmentWeightsByStableKey(for: activeRecipe),
            lastUsedTimestamp: nextMonotonicMixtureTimestamp()
        )
        savedMixtures[target] = entry
        persistSavedMixtures()

        if let oldName = replacedName {
            showToast(
                message: "Pocillo \(target + 1) reemplazado",
                detail: "Reemplazó «\(oldName)»",
                swatch: (r, g, b)
            )
        } else {
            showToast(
                message: "Mezcla guardada · pocillo \(target + 1)",
                detail: entry.name,
                swatch: (r, g, b)
            )
        }
        return target
    }

    @discardableResult
    public func loadSavedMixture(at index: Int) -> Bool {
        guard index >= 0 && index < Self.savedMixtureSlotCount,
              var saved = savedMixtures[index] else {
            return false
        }
        saved.lastUsedTimestamp = nextMonotonicMixtureTimestamp()
        savedMixtures[index] = saved
        persistSavedMixtures()

        if !selectedTool.usesPigmentLoad {
            selectTool(lastWatercolorPaintTool)
        }
        let resolved = saved.resolvedRecipe(catalog: factoryPigments, customPigments: customPigments)
        applyRecipe(resolved, customSwatch: saved.swatchColor)
        showToast(
            message: "Mezcla cargada · pocillo \(index + 1)",
            detail: saved.name,
            swatch: (saved.previewR, saved.previewG, saved.previewB)
        )
        return true
    }

    public func clearSavedMixture(at index: Int) {
        guard index >= 0 && index < Self.savedMixtureSlotCount else { return }
        guard savedMixtures[index] != nil else { return }
        savedMixtures[index] = nil
        persistSavedMixtures()
        showToast(message: "Pocillo \(index + 1) vaciado", detail: nil)
    }

    public func depositPigmentOnTray(slot: Int, x: Float? = nil, y: Float? = nil) {
        guard slot >= 0 && slot < PigmentRecipeModel.slotCount else { return }
        let fallbackCenters: [(Float, Float)] = [
            (72.96, 128.0),
            (190.72, 128.0),
            (321.28, 128.0),
            (439.04, 128.0),
            (256.0, 373.76),
        ]
        let fetchedCenters = EngineBridge.mixingTrayWellCenters()
        let wellCenters = fetchedCenters.isEmpty ? fallbackCenters : fetchedCenters

        let chosen: (Float, Float)
        if let x, let y, x.isFinite, y.isFinite {
            let snapped = EngineBridge.snapMixingTrayPoint(x: x, y: y)
            chosen = (snapped.x, snapped.y)
        } else {
            chosen = wellCenters[nextTrayWellIndex % wellCenters.count]
            nextTrayWellIndex += 1
        }

        let depositWater = min(max(brushWater, 0.50), 0.90)
        let depositLoad = min(max(brushLoad, 0.78), 1.0)
        engineBridge.depositPigmentOnTray(
            slot: UInt32(slot),
            x: chosen.0,
            y: chosen.1,
            water: depositWater,
            load: depositLoad
        )

        if engineBridge.isAttached {
            let updated = engineBridge.activePigmentRecipe()
            applyRecipe(updated, customSwatch: pigmentMetadata(forSlot: slot)?.swatchColor)
        } else {
            let single = PigmentRecipeModel.single(slot: slot, water: depositWater, load: depositLoad)
            applyRecipe(single, customSwatch: pigmentMetadata(forSlot: slot)?.swatchColor)
        }
        markDocumentDirty()
        refreshMixingTrayImage()
        refreshTelemetrySoon()

        if let meta = pigmentMetadata(forSlot: slot) {
            showToast(
                message: "Depositado en porcelana",
                detail: "\(meta.name) (\(meta.code))",
                swatch: (meta.previewR, meta.previewG, meta.previewB)
            )
        }
    }

    // MARK: - Wave 2 Frozen Studio Contracts (Expanded by Core/State Worker)

    public func openReferencePanel() {
        isReferenceWindowOpen = true
        onOpenReferencePanelRequested?()
    }

    public func snapMixingTrayPoint(x: Float, y: Float) -> (x: Float, y: Float, wellID: UInt32) {
        EngineBridge.snapMixingTrayPoint(x: x, y: y)
    }

    public func commitMixingTrayStroke() {
        engineBridge.commitMixingTrayStroke()
        refreshTelemetrySoon()
    }

    public func renameSavedMixture(at index: Int, name: String) {
        guard index >= 0 && index < Self.savedMixtureSlotCount, var existing = savedMixtures[index] else {
            return
        }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        existing.name = String(trimmed.prefix(24))
        savedMixtures[index] = existing
        persistSavedMixtures()
    }

    public func setLimitedHarmonyEnabled(_ enabled: Bool) {
        isLimitedHarmonyEnabled = enabled
    }

    public func isPigmentInActiveHarmony(slot: Int) -> Bool {
        guard isLimitedHarmonyEnabled else { return true }
        let harmonySlots: Set<Int> = switch selectedPigmentSet {
        case .classic14: [0, 1, 6, 2]       // Ultramar + Amarillo Indio + Alizarina + Sombra Tostada
        case .limitedTriad: [0, 1, 6, 2]    // Paisaje clásico
        case .earthBotanical: [0, 4, 10, 9] // Botánico tierra/verde
        }
        return harmonySlots.contains(slot)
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
        showToast(message: "Útil restablecido", detail: selectedTool.name)
    }

    public func setLayerBlendMode(at index: Int, mode: LayerBlendModeChoice) {
        guard index >= 0 && index < layers.count else { return }
        guard engineBridge.setLayerBlendMode(at: UInt32(index), mode: mode) else { return }
        layers[index].blendMode = mode
        markDocumentDirty()
        refreshLayersFromEngine()
        showToast(message: "Modo de capa", detail: mode.label)
    }

    public func setZoomPreset(_ zoom: Float) {
        camera.zoom = min(max(zoom, ViewportCamera.minZoom), ViewportCamera.maxZoom)
        engineBridge.setViewport(camera)
    }

    public func dismissTransientPopoversForStroke() {
        if isLayersPopoverOpen { isLayersPopoverOpen = false }
        if isSupportPopoverOpen { isSupportPopoverOpen = false }
        if isPreferencesPopoverOpen { isPreferencesPopoverOpen = false }
        if isBrushDynamicsPopoverOpen { isBrushDynamicsPopoverOpen = false }
        if isCustomPigmentPopoverOpen { isCustomPigmentPopoverOpen = false }
        if isGravityExpanded { isGravityExpanded = false }
    }

    private func refreshTelemetrySoon() {
        if engineBridge.isAttached {
            handlePolledTelemetry(engineBridge.pollTelemetry())
        }
    }

    // MARK: - Reference Image Caching, Tone Study, Security Bookmark & Linear Beer-Lambert Matcher

    public func resetReferenceView() {
        referenceZoom = 1.0
        referencePanOffset = .zero
    }

    /// Clamps reference image pan offset so at least 25% of the image (or 100% of the viewport when
    /// zoomed >= 4x) ALWAYS remains visible inside the viewport.
    public static func clampedReferencePanOffset(
        _ offset: CGSize,
        fittedSize: CGSize,
        zoom: Double,
        viewportSize: CGSize
    ) -> CGSize {
        guard fittedSize.width > 0, fittedSize.height > 0,
              viewportSize.width > 0, viewportSize.height > 0 else {
            return .zero
        }
        let z = CGFloat(min(max(zoom.isFinite ? zoom : 1.0, 1.0), 4.0))
        let scaledW = fittedSize.width * z
        let scaledH = fittedSize.height * z
        let minVisibleW = min(scaledW * 0.25, viewportSize.width)
        let minVisibleH = min(scaledH * 0.25, viewportSize.height)
        let maxOffsetX = max((viewportSize.width + scaledW) * 0.5 - minVisibleW, 0.0)
        let maxOffsetY = max((viewportSize.height + scaledH) * 0.5 - minVisibleH, 0.0)
        let ox = offset.width.isFinite ? min(max(offset.width, -maxOffsetX), maxOffsetX) : 0.0
        let oy = offset.height.isFinite ? min(max(offset.height, -maxOffsetY), maxOffsetY) : 0.0
        return CGSize(width: ox, height: oy)
    }

    @discardableResult
    public func loadReferenceImage(from url: URL, persistBookmark: Bool = true) -> Bool {
        guard let img = NSImage(contentsOf: url) else {
            showToast(message: "No se pudo cargar la imagen", detail: url.lastPathComponent)
            return false
        }
        loadReferenceImage(img, sourceURL: url, persistBookmark: persistBookmark)
        return true
    }

    public func loadReferenceImage(
        _ image: NSImage,
        sourceURL: URL? = nil,
        persistBookmark: Bool = false
    ) {
        referenceImage = image
        referenceImageURL = sourceURL
        referenceToneCache.removeAll()
        referenceDisplayCGImage = nil
        referenceSamplingBitmap = nil

        if let decoded = Self.buildCachedDisplayP3SamplingBitmap(from: image) {
            referenceSamplingBitmap = decoded.bitmap
            referenceDisplayCGImage = decoded.cgImage
            referenceToneCache[.original] = decoded.cgImage
        }

        if persistBookmark, let url = sourceURL {
            saveReferenceImageBookmark(for: url)
        }
        resetReferenceView()
    }

    public func setReferenceSamplingBitmapForTesting(_ bitmap: ReferenceSamplingBitmap) {
        referenceSamplingBitmap = bitmap
        referenceToneCache.removeAll()
        referenceDisplayCGImage = nil
    }

    private func saveReferenceImageBookmark(for url: URL) {
        let bookmark = (try? url.bookmarkData(
            options: .withSecurityScope,
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )) ?? (try? url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        ))
        if let bookmark {
            userDefaults.set(bookmark, forKey: Self.referenceBookmarkDefaultsKey)
        }
    }

    public func restoreSavedReferenceImageIfAvailable() {
        guard let bookmark = userDefaults.data(forKey: Self.referenceBookmarkDefaultsKey) else {
            return
        }
        var isStale = false
        var resolvedURL: URL?
        var isSecurityScoped = false

        if let scoped = try? URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) {
            resolvedURL = scoped
            isSecurityScoped = true
        } else if let plain = try? URL(
            resolvingBookmarkData: bookmark,
            options: [],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        ) {
            resolvedURL = plain
        }

        guard let url = resolvedURL else {
            userDefaults.removeObject(forKey: Self.referenceBookmarkDefaultsKey)
            return
        }

        var didStartAccess = false
        if isSecurityScoped {
            didStartAccess = url.startAccessingSecurityScopedResource()
        }

        guard FileManager.default.fileExists(atPath: url.path),
              let img = NSImage(contentsOf: url) else {
            if didStartAccess {
                url.stopAccessingSecurityScopedResource()
            }
            userDefaults.removeObject(forKey: Self.referenceBookmarkDefaultsKey)
            return
        }

        if let prev = activeSecurityScopedReferenceURL, prev != url {
            prev.stopAccessingSecurityScopedResource()
        }
        activeSecurityScopedReferenceURL = didStartAccess ? url : nil
        loadReferenceImage(img, sourceURL: url, persistBookmark: isStale)
    }

    private static func buildCachedDisplayP3SamplingBitmap(
        from image: NSImage
    ) -> (bitmap: ReferenceSamplingBitmap, cgImage: CGImage)? {
        guard let sourceCG = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            return nil
        }
        let srcW = sourceCG.width
        let srcH = sourceCG.height
        guard srcW > 0, srcH > 0 else { return nil }

        let maxDim = max(srcW, srcH)
        let scale = maxDim > ReferenceSamplingBitmap.maxEdge
            ? Double(ReferenceSamplingBitmap.maxEdge) / Double(maxDim)
            : 1.0
        let dstW = max(Int((Double(srcW) * scale).rounded()), 1)
        let dstH = max(Int((Double(srcH) * scale).rounded()), 1)

        let bytesPerRow = dstW * 4
        var rgba = [UInt8](repeating: 255, count: bytesPerRow * dstH)
        let p3 = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)

        let renderedCG: CGImage? = rgba.withUnsafeMutableBytes { rawBuf in
            guard let base = rawBuf.baseAddress,
                  let ctx = CGContext(
                    data: base,
                    width: dstW,
                    height: dstH,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: p3,
                    bitmapInfo: bitmapInfo.rawValue
                  ) else {
                return nil
            }
            ctx.interpolationQuality = .high
            // Composite over clean white backing so transparent PNGs sample predictably.
            ctx.setFillColor(CGColor(colorSpace: p3, components: [1.0, 1.0, 1.0, 1.0])!)
            ctx.fill(CGRect(x: 0, y: 0, width: dstW, height: dstH))
            ctx.draw(sourceCG, in: CGRect(x: 0, y: 0, width: dstW, height: dstH))
            return ctx.makeImage()
        }

        guard let cgImage = renderedCG,
              let bitmap = ReferenceSamplingBitmap(width: dstW, height: dstH, rgba8: rgba) else {
            return nil
        }
        return (bitmap, cgImage)
    }

    /// Returns a cached Display P3 `CGImage` for the requested value-study mode
    /// (`Color`, `Grises`, `3 tonos`, `5 tonos`) so switching modes is instantaneous.
    public func displayReferenceCGImage(for mode: ReferenceToneMode) -> CGImage? {
        if let cached = referenceToneCache[mode] {
            return cached
        }
        guard let baseCG = referenceDisplayCGImage else {
            return nil
        }
        if mode == .original {
            referenceToneCache[.original] = baseCG
            return baseCG
        }

        let inputCI = CIImage(cgImage: baseCG)
        guard let desatFilter = CIFilter(name: "CIColorControls") else {
            return baseCG
        }
        desatFilter.setValue(inputCI, forKey: kCIInputImageKey)
        desatFilter.setValue(0.0, forKey: kCIInputSaturationKey)
        guard var outputCI = desatFilter.outputImage else {
            return baseCG
        }

        if mode == .posterize3 || mode == .posterize5 {
            let levels: Double = mode == .posterize3 ? 3.0 : 5.0
            if let posterize = CIFilter(name: "CIColorPosterize") {
                posterize.setValue(outputCI, forKey: kCIInputImageKey)
                posterize.setValue(levels, forKey: "inputLevels")
                if let posterized = posterize.outputImage {
                    outputCI = posterized
                }
            }
        }

        let extent = inputCI.extent
        guard let rendered = Self.referenceCIContext.createCGImage(outputCI, from: extent) else {
            return baseCG
        }
        referenceToneCache[mode] = rendered
        return rendered
    }

    /// Exact Display P3 / sRGB electro-optical transfer function (gamma-encoded -> linear light).
    public nonisolated static func displayP3ToLinear(_ c: Double) -> Double {
        let x = min(max(c.isFinite ? c : 0.0, 0.0), 1.0)
        if x <= 0.04045 {
            return x / 12.92
        }
        return pow((x + 0.055) / 1.055, 2.4)
    }

    /// Exact Display P3 / sRGB opto-electronic transfer function (linear light -> gamma-encoded).
    public nonisolated static func linearToDisplayP3(_ c: Double) -> Double {
        let x = min(max(c.isFinite ? c : 0.0, 0.0), 1.0)
        if x <= 0.0031308 {
            return x * 12.92
        }
        return 1.055 * pow(x, 1.0 / 2.4) - 0.055
    }

    /// CIE76 perceptual `ΔE` computed between two Display P3 colors via D65 CIE XYZ -> CIE L*a*b*.
    public nonisolated static func deltaECIE76DisplayP3(
        r1: Float,
        g1: Float,
        b1: Float,
        r2: Float,
        g2: Float,
        b2: Float
    ) -> Double {
        func p3ToLab(_ r: Float, _ g: Float, _ b: Float) -> (Double, Double, Double) {
            let lr = displayP3ToLinear(Double(r))
            let lg = displayP3ToLinear(Double(g))
            let lb = displayP3ToLinear(Double(b))

            let x = 0.4865709486482162 * lr + 0.26566769316909306 * lg + 0.1982172852343625 * lb
            let y = 0.2289745640697488 * lr + 0.6917385218365064 * lg + 0.079286914093745 * lb
            let z = 0.04511338185890264 * lg + 1.043944368900976 * lb

            func f(_ t: Double) -> Double {
                t > 0.008856 ? cbrt(t) : (7.787 * t + 16.0 / 116.0)
            }
            let fx = f(x / 0.95047)
            let fy = f(y / 1.00000)
            let fz = f(z / 1.08883)
            return (116.0 * fy - 16.0, 500.0 * (fx - fy), 200.0 * (fy - fz))
        }

        let lab1 = p3ToLab(r1, g1, b1)
        let lab2 = p3ToLab(r2, g2, b2)
        let dL = lab1.0 - lab2.0
        let da = lab1.1 - lab2.1
        let db = lab1.2 - lab2.2
        return sqrt(dL * dL + da * da + db * db)
    }

    /// Active cotton paper reflectance in gamma-encoded Display P3 matching `SupportKindChoice`.
    public func activePaperDisplayP3() -> (r: Double, g: Double, b: Double) {
        let base: (Double, Double, Double) = switch supportKind {
        case .coldPress: (0.960, 0.955, 0.935)
        case .rough: (0.950, 0.942, 0.920)
        case .hotPress: (0.975, 0.974, 0.965)
        case .warmCream: (0.955, 0.925, 0.855)
        }
        let warmthDelta = Double(supportWarmth - supportKind.defaultWarmth)
        let r = min(max(base.0 + warmthDelta * 0.012, 0.82), 0.995)
        let g = min(max(base.1 - warmthDelta * 0.018, 0.78), 0.995)
        let b = min(max(base.2 - warmthDelta * 0.060, 0.70), 0.995)
        return (r, g, b)
    }

    /// Computes a physically grounded 1- or 2-pigment recipe plus achieved Display P3 color and ΔE
    /// using linearized Beer-Lambert optical absorbance over the active cotton paper reflectance.
    /// Excludes Titanium White (slot 13) for all watercolor/ink glazes; includes slot 13 ONLY for `.gouacheOpaque`.
    public func matchPhysicalRecipeDetailed(
        displayP3Red r: Float,
        green g: Float,
        blue b: Float
    ) -> (recipe: PigmentRecipeModel, achievedP3: (Float, Float, Float), deltaE: Double) {
        let cr = Double(min(max(r.isFinite ? r : 0.5, 0.0), 1.0))
        let cg = Double(min(max(g.isFinite ? g : 0.5, 0.0), 1.0))
        let cb = Double(min(max(b.isFinite ? b : 0.5, 0.0), 1.0))

        let paperP3 = activePaperDisplayP3()
        let paperLin = (
            max(Self.displayP3ToLinear(paperP3.r), 1e-4),
            max(Self.displayP3ToLinear(paperP3.g), 1e-4),
            max(Self.displayP3ToLinear(paperP3.b), 1e-4)
        )
        let targetLin = (
            max(Self.displayP3ToLinear(cr), 1e-4),
            max(Self.displayP3ToLinear(cg), 1e-4),
            max(Self.displayP3ToLinear(cb), 1e-4)
        )
        let targetD = (
            max(-log(targetLin.0 / paperLin.0), 0.0),
            max(-log(targetLin.1 / paperLin.1), 0.0),
            max(-log(targetLin.2 / paperLin.2), 0.0)
        )
        let targetNormSq = targetD.0 * targetD.0 + targetD.1 * targetD.1 + targetD.2 * targetD.2

        let allowOpaqueWhite = (selectedTool == .gouacheOpaque)
        if targetNormSq < 0.0015 {
            if allowOpaqueWhite, let pw6 = factoryPigments.first(where: { $0.id == 13 }) {
                let recipe = PigmentRecipeModel.single(slot: 13, water: 0.32, load: 0.90)
                let ach = (pw6.previewR, pw6.previewG, pw6.previewB)
                let dE = Self.deltaECIE76DisplayP3(
                    r1: Float(cr), g1: Float(cg), b1: Float(cb),
                    r2: ach.0, g2: ach.1, b2: ach.2
                )
                return (recipe, ach, dE)
            }
            let clean = PigmentRecipeModel.cleanWater(water: 0.85)
            let ach = (Float(paperP3.r), Float(paperP3.g), Float(paperP3.b))
            let dE = Self.deltaECIE76DisplayP3(
                r1: Float(cr), g1: Float(cg), b1: Float(cb),
                r2: ach.0, g2: ach.1, b2: ach.2
            )
            return (clean, ach, dE)
        }

        // Truly exclude Titanium White (slot 13) for all watercolor/ink glazes.
        let candidates = factoryPigments.filter { allowOpaqueWhite || $0.id != 13 }
        guard !candidates.isEmpty else {
            let fallback = PigmentRecipeModel.single(slot: 0, water: 0.65, load: 0.72)
            return (fallback, (Float(cr), Float(cg), Float(cb)), 0.0)
        }

        let densities: [(Double, Double, Double)] = candidates.map { p in
            let pr = max(Self.displayP3ToLinear(Double(p.previewR)), 1e-4)
            let pg = max(Self.displayP3ToLinear(Double(p.previewG)), 1e-4)
            let pb = max(Self.displayP3ToLinear(Double(p.previewB)), 1e-4)
            return (
                max(-log(pr / paperLin.0), 0.0),
                max(-log(pg / paperLin.1), 0.0),
                max(-log(pb / paperLin.2), 0.0)
            )
        }

        func dot3(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
            a.0 * b.0 + a.1 * b.1 + a.2 * b.2
        }

        func forwardP3(absorbance d: (Double, Double, Double)) -> (Float, Float, Float) {
            let rLin = paperLin.0 * exp(-max(d.0, 0.0))
            let gLin = paperLin.1 * exp(-max(d.1, 0.0))
            let bLin = paperLin.2 * exp(-max(d.2, 0.0))
            return (
                Float(Self.linearToDisplayP3(rLin)),
                Float(Self.linearToDisplayP3(gLin)),
                Float(Self.linearToDisplayP3(bLin))
            )
        }

        var bestScore = Double.greatestFiniteMagnitude
        var bestSlotA = candidates[0].id
        var bestSlotB: Int? = nil
        var bestCoeffA = 1.0
        var bestCoeffB = 0.0
        var bestAchieved: (Float, Float, Float) = (
            candidates[0].previewR,
            candidates[0].previewG,
            candidates[0].previewB
        )
        var bestDeltaE = Double.greatestFiniteMagnitude

        // 1-pigment optimal non-negative Beer-Lambert fit
        for i in 0..<candidates.count {
            let di = densities[i]
            let aii = dot3(di, di)
            guard aii > 1e-6 else { continue }
            let ci = min(max(dot3(di, targetD) / aii, 0.02), 2.5)
            let ach = forwardP3(absorbance: (ci * di.0, ci * di.1, ci * di.2))
            let dE = Self.deltaECIE76DisplayP3(
                r1: Float(cr), g1: Float(cg), b1: Float(cb),
                r2: ach.0, g2: ach.1, b2: ach.2
            )
            if dE < bestScore {
                bestScore = dE
                bestDeltaE = dE
                bestSlotA = candidates[i].id
                bestSlotB = nil
                bestCoeffA = ci
                bestCoeffB = 0.0
                bestAchieved = ach
            }
        }

        // 2-pigment exact 2x2 Beer-Lambert NNLS across all candidate pairs
        for i in 0..<candidates.count {
            let di = densities[i]
            let a11 = dot3(di, di)
            guard a11 > 1e-6 else { continue }
            let b1 = dot3(di, targetD)
            for j in (i + 1)..<candidates.count {
                let dj = densities[j]
                let a22 = dot3(dj, dj)
                guard a22 > 1e-6 else { continue }
                let a12 = dot3(di, dj)
                let b2 = dot3(dj, targetD)
                let det = a11 * a22 - a12 * a12
                guard det > 1e-6 else { continue }
                let ci = (b1 * a22 - b2 * a12) / det
                let cj = (a11 * b2 - a12 * b1) / det
                guard ci > 0.03 && cj > 0.03 && (ci + cj) <= 3.0 else { continue }

                let ach = forwardP3(
                    absorbance: (
                        ci * di.0 + cj * dj.0,
                        ci * di.1 + cj * dj.1,
                        ci * di.2 + cj * dj.2
                    )
                )
                let dE = Self.deltaECIE76DisplayP3(
                    r1: Float(cr), g1: Float(cg), b1: Float(cb),
                    r2: ach.0, g2: ach.1, b2: ach.2
                )
                // Gentle parsimony preference (0.45 ΔE) so pure single pigments aren't split needlessly.
                let score = dE + 0.45
                if score < bestScore {
                    bestScore = score
                    bestDeltaE = dE
                    bestSlotA = candidates[i].id
                    bestSlotB = candidates[j].id
                    bestCoeffA = ci
                    bestCoeffB = cj
                    bestAchieved = ach
                }
            }
        }

        let totalConc = max(bestCoeffA + bestCoeffB, 0.05)
        var slots = Array(repeating: Float(0.0), count: PigmentRecipeModel.slotCount)
        if bestSlotA >= 0 && bestSlotA < PigmentRecipeModel.slotCount {
            slots[bestSlotA] = Float(bestCoeffA / totalConc)
        }
        if let slotB = bestSlotB, slotB >= 0 && slotB < PigmentRecipeModel.slotCount {
            slots[slotB] = Float(bestCoeffB / totalConc)
        }

        let resolvedWater = Float(min(max(0.88 - totalConc * 0.28, 0.22), 0.92))
        let resolvedLoad = Float(min(max(0.28 + totalConc * 0.48, 0.20), 0.96))
        let recipe = PigmentRecipeModel(slots: slots, water: resolvedWater, load: resolvedLoad)
        return (recipe, bestAchieved, bestDeltaE)
    }

    /// Computes a physically grounded 1- or 2-pigment watercolor recipe from `factoryPigments`
    /// approximating a Display P3 reference pixel via linearized Beer-Lambert optical-density NNLS.
    public func matchPhysicalRecipe(
        displayP3Red r: Float,
        green g: Float,
        blue b: Float
    ) -> PigmentRecipeModel {
        matchPhysicalRecipeDetailed(displayP3Red: r, green: g, blue: b).recipe
    }

    /// Samples a 5×5 linear-averaged Display P3 neighborhood from the cached reference bitmap
    /// (zero per-click HEIC/TIFF decode) and applies the matched physical pigment recipe.
    @discardableResult
    public func sampleReferenceColor(atNormalized point: CGPoint) -> (r: Float, g: Float, b: Float)? {
        guard let bitmap = referenceSamplingBitmap,
              let avg = bitmap.sampleAverage5x5DisplayP3(
                normalizedX: Double(point.x),
                normalizedY: Double(point.y)
              ) else {
            return nil
        }
        applyReferenceSampledColor(displayP3Red: avg.r, green: avg.g, blue: avg.b)
        return avg
    }

    public func applyReferenceSampledColor(
        displayP3Red r: Float,
        green g: Float,
        blue b: Float
    ) {
        let clampedR = min(max(r.isFinite ? r : 0.5, 0.0), 1.0)
        let clampedG = min(max(g.isFinite ? g : 0.5, 0.0), 1.0)
        let clampedB = min(max(b.isFinite ? b : 0.5, 0.0), 1.0)
        let sampledColor = Color(
            .displayP3,
            red: Double(clampedR),
            green: Double(clampedG),
            blue: Double(clampedB),
            opacity: 1.0
        )
        lastReferenceSampledColor = sampledColor

        if !selectedTool.usesPigmentLoad {
            selectTool(lastWatercolorPaintTool)
        }
        let matched = matchPhysicalRecipeDetailed(
            displayP3Red: clampedR,
            green: clampedG,
            blue: clampedB
        )

        var achievedRGB = matched.achievedP3
        if engineBridge.isAttached {
            engineBridge.setPigmentRecipe(matched.recipe)
            let snap = engineBridge.pollTelemetry()
            achievedRGB = (snap.activeRecipeR, snap.activeRecipeG, snap.activeRecipeB)
        }

        let achievedColor = Color(
            .displayP3,
            red: Double(achievedRGB.0),
            green: Double(achievedRGB.1),
            blue: Double(achievedRGB.2),
            opacity: 1.0
        )
        let deltaE = Self.deltaECIE76DisplayP3(
            r1: clampedR, g1: clampedG, b1: clampedB,
            r2: achievedRGB.0, g2: achievedRGB.1, b2: achievedRGB.2
        )

        lastReferenceAchievedColor = achievedColor
        lastReferenceDeltaE = deltaE

        // Honest artist feedback: apply the ACTUAL achieved physical mix color as the active swatch.
        applyRecipe(matched.recipe, customSwatch: achievedColor)
        showToast(
            message: "Receta física (ΔE \(deltaE.formatted(.number.precision(.fractionLength(1)))))",
            detail: activeRecipeSubtitle,
            swatch: achievedRGB
        )
    }

    public func defineCustomPigment(
        slot: Int,
        displayP3Red r: Float,
        green g: Float,
        blue b: Float,
        opacity: CustomOpacityChoice,
        name: String
    ) {
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasCustomName = !cleanName.isEmpty
        let finalName = hasCustomName ? cleanName : "Tono personal \(slot - 13)"
        let ok = engineBridge.setCustomPigment(
            slot: UInt32(slot),
            r: r,
            g: g,
            b: b,
            opacity: opacity,
            name: finalName
        )
        guard ok else { return }

        let transparency: Float = switch opacity {
        case .transparent: 0.88
        case .semiOpaque: 0.48
        case .opaque: 0.14
        }
        let meta = PigmentMetadata(
            id: slot,
            name: finalName,
            code: "P\(slot - 13)",
            previewR: r,
            previewG: g,
            previewB: b,
            granulation: opacity == .semiOpaque ? 0.42 : 0.22,
            staining: 0.55,
            transparency: transparency,
            isCustom: true,
            customOpacity: opacity,
            hasUserAssignedName: hasCustomName
        )
        customPigments[slot] = meta
        selectPigmentWell(slot: slot)
        markDocumentDirty()
        showToast(message: "Pigmento personalizado añadido", detail: "\(finalName) (\(opacity.label))", swatch: (r, g, b))
    }

    public func rinseBrush() {
        engineBridge.rinseBrush()
        activeRecipe = .cleanWater(water: 0.78)
        hasCustomSampledSwatch = false
        brushWater = 0.78
        brushLoad = 0.0
        invalidateBrushPreviews()
        showToast(message: "Útil enjuagado en vaso de agua", detail: "Carga 0% · agua limpia")
    }

    public func strokeMixingTray(
        x: Float,
        y: Float,
        prevX: Float,
        prevY: Float,
        pressure: Float,
        isStart: Bool,
        mode: MixingTrayModeChoice? = nil
    ) {
        let resolvedMode = mode ?? mixingTrayMode
        engineBridge.strokeMixingTray(
            x: x,
            y: y,
            prevX: prevX,
            prevY: prevY,
            pressure: pressure,
            isStart: isStart,
            mode: resolvedMode
        )

        switch resolvedMode {
        case .mixBrush:
            if engineBridge.isAttached {
                let updated = engineBridge.activePigmentRecipe()
                if !updated.isCleanWater {
                    activeRecipe = updated
                    hasCustomSampledSwatch = false
                    brushWater = updated.water
                    brushLoad = updated.load
                    invalidateBrushPreviews(debounceMilliseconds: 260)
                }
            }
            markDocumentDirty()
            refreshMixingTrayImage()

        case .waterDropper, .cleanWipe:
            markDocumentDirty()
            refreshMixingTrayImage()

        case .sampleOnly:
            if engineBridge.isAttached {
                let sampled = engineBridge.activePigmentRecipe()
                activeRecipe = sampled
                hasCustomSampledSwatch = false
                brushWater = sampled.water
                brushLoad = sampled.load
                invalidateBrushPreviews(debounceMilliseconds: 180)
            }
            if isStart {
                showToast(message: "Receta tomada de la porcelana", detail: activeRecipeSubtitle)
            }
        }
    }

    public func sampleMixingTrayOnly(x: Float, y: Float) {
        let sampled = engineBridge.sampleMixingTray(x: x, y: y)
        applyRecipe(sampled)
        showToast(message: "Receta tomada de la porcelana", detail: activeRecipeSubtitle)
    }

    public func clearMixingTray() {
        engineBridge.clearMixingTray()
        markDocumentDirty()
        refreshMixingTrayImage()
        showToast(message: "Mesa de mezcla limpia", detail: nil)
    }

    public func refreshMixingTrayImage() {
        if let image = engineBridge.renderMixingTrayImage() {
            mixingTrayImage = image
            mixingTrayRevision += 1
        }
    }

    public func sampleCanvasPhysical(canvasPoint: CGPoint) {
        let result = engineBridge.sampleCanvasPhysical(x: Float(canvasPoint.x), y: Float(canvasPoint.y))
        if !selectedTool.usesPigmentLoad {
            selectTool(lastWatercolorPaintTool)
        }
        applyRecipe(result.recipe, customSwatch: result.previewColor)
        let title = result.exactWetSample
            ? "Muestreo húmedo exacto"
            : (result.usedCustomFallback
                ? "Tono físico sintetizado"
                : "Muestreo físico seco (ΔE \(result.perceptualDelta.formatted(.number.precision(.fractionLength(1)))))")
        showToast(
            message: title,
            detail: activeRecipeTitle,
            swatch: (result.previewR, result.previewG, result.previewB)
        )
    }

    // MARK: - Support, Gravity, Drying & Pressure

    public func setSupport(kind: SupportKindChoice, warmth: Float? = nil) {
        supportKind = kind
        let resolvedWarmth = min(max(warmth ?? kind.defaultWarmth, 0.0), 1.0)
        supportWarmth = resolvedWarmth
        engineBridge.setSupport(kind: kind, warmth: resolvedWarmth)
        markDocumentDirty()
        invalidateBrushPreviews()
    }

    public func setSupportWarmth(_ warmth: Float) {
        let clamped = min(max(warmth, 0.0), 1.0)
        supportWarmth = clamped
        engineBridge.setSupport(kind: supportKind, warmth: clamped)
        markDocumentDirty()
        invalidateBrushPreviews(debounceMilliseconds: 180)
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

    public func setGravity(x: Float, y: Float) {
        let mag = hypot(x, y)
        let clampedX: Float
        let clampedY: Float
        if mag > 1.0 {
            clampedX = x / mag
            clampedY = y / mag
        } else {
            clampedX = x
            clampedY = y
        }
        gravityX = clampedX
        gravityY = clampedY
        engineBridge.setGravity(x: clampedX, y: clampedY)
    }

    public func resetGravity() {
        setGravity(x: 0.0, y: 0.0)
    }

    public func setGravityTiltFraction(_ fraction: Float) {
        let clamped = fraction.isFinite ? min(max(fraction, 0.0), 1.0) : 0.0
        if clamped < 0.04 {
            resetGravity()
            return
        }
        let currentMag = hypot(gravityX, gravityY)
        let dirX: Float
        let dirY: Float
        if currentMag >= 0.04 {
            dirX = gravityX / currentMag
            dirY = gravityY / currentMag
        } else {
            dirX = 0.0
            dirY = 1.0
        }
        setGravity(x: dirX * clamped, y: dirY * clamped)
    }

    public func commitPaperHumidity(_ amount: Float) {
        let clamped = amount.isFinite ? min(max(amount, 0.0), 1.0) : 0.0
        paperHumidity = clamped
        if clamped >= 0.05 {
            wetEntireSupport(amount: clamped)
        } else {
            dryInstantly()
        }
    }

    public func wetEntireSupport(amount: Float = 0.65) {
        let clamped = amount.isFinite ? min(max(amount, 0.0), 1.0) : 0.65
        paperHumidity = clamped
        engineBridge.wetEntireSupport(amount: clamped)
        markDocumentDirty()
        refreshLayersFromEngine()
    }

    public func dryInstantly() {
        paperHumidity = 0.0
        engineBridge.dryInstantly()
        markDocumentDirty()
        refreshLayersFromEngine()
        showToast(message: "Secado físico completado", detail: nil)
    }

    public func clearCanvas() {
        engineBridge.clearCanvas()
        markDocumentDirty()
        refreshLayersFromEngine()
    }

    // MARK: - Camera & Focus / Palette Chrome

    public func updateCamera(_ newCamera: ViewportCamera) {
        camera = newCamera
        engineBridge.setViewport(newCamera)
        onBrushVisualChanged?()
    }

    public func updateViewportSafeInsets(_ insets: ViewportSafeInsetsModel) {
        let clean = insets.sanitized
        guard camera.safeInsets != clean else { return }
        camera.safeInsets = clean
        engineBridge.setViewportSafeInsets(clean)
        onBrushVisualChanged?()
    }

    public func resetRotation() {
        var next = camera
        next.rotationRad = 0.0
        updateCamera(next)
    }

    public func resetCamera() {
        var next = camera
        next.reset()
        updateCamera(next)
    }

    public func zoomIn(factor: Float = 1.25) {
        guard factor.isFinite, factor > 0 else { return }
        var next = camera
        next.zoom = min(max(next.zoom * factor, ViewportCamera.minZoom), ViewportCamera.maxZoom)
        updateCamera(next)
    }

    public func zoomOut(factor: Float = 1.25) {
        guard factor.isFinite, factor > 0 else { return }
        var next = camera
        next.zoom = min(max(next.zoom / factor, ViewportCamera.minZoom), ViewportCamera.maxZoom)
        updateCamera(next)
    }

    public func zoomToActualSize() {
        let viewSize = viewportViewSize.width > 0 && viewportViewSize.height > 0
            ? viewportViewSize
            : CGSize(width: 1440, height: 900)
        let fit = camera.fitScale(viewSize: viewSize, canvasSize: activeCanvasSize)
        let targetZoom = Float(1.0 / max(fit, 0.05))
        var next = camera
        next.zoom = min(max(targetZoom, ViewportCamera.minZoom), ViewportCamera.maxZoom)
        updateCamera(next)
    }

    public func rotateBy(degrees: Double) {
        guard degrees.isFinite else { return }
        var next = camera
        let deltaRad = Float(degrees * .pi / 180.0)
        var rotated = ViewportCamera.normalizedAngle(next.rotationRad + deltaRad)
        if abs(rotated) < (0.8 * Float.pi / 180.0) {
            rotated = 0.0
        }
        next.rotationRad = rotated
        updateCamera(next)
    }

    public func toggleFlipX() {
        var next = camera
        next.flipX.toggle()
        updateCamera(next)
    }

    public func toggleFocusMode() {
        performStudioAnimation(.easeInOut(duration: 0.2)) {
            isFocusMode.toggle()
            if isFocusMode {
                isPaletteOpen = false
                isBrushGalleryOpen = false
                isBrushDynamicsPopoverOpen = false
                closeRadialMenu()
            }
        }
    }

    public func togglePalette() {
        performStudioAnimation(.snappy(duration: 0.20)) {
            isPaletteOpen.toggle()
            if isPaletteOpen {
                isFocusMode = false
                isBrushGalleryOpen = false
                refreshMixingTrayImage()
            }
        }
    }

    public func handleCanvasTouchDown() {
        dismissTransientPopoversForStroke()
        closeRadialMenu()
        if isBrushGalleryOpen {
            performStudioAnimation(.easeOut(duration: 0.16)) {
                isBrushGalleryOpen = false
            }
        }
        if isPaletteOpen && !isPalettePinned {
            performStudioAnimation(.easeOut(duration: 0.16)) {
                isPaletteOpen = false
            }
        }
    }

    // MARK: - Layers Management

    public func refreshLayersFromEngine() {
        guard engineBridge.isAttached else { return }
        let count = Int(engineBridge.layerCount())
        let active = Int(engineBridge.activeLayerIndex())
        var list: [LayerItem] = []
        list.reserveCapacity(count)
        for idx in 0..<count {
            if let item = engineBridge.layerInfo(at: UInt32(idx)) {
                list.append(item)
            }
        }
        if list != layers {
            layers = list
        }
        activeLayerIndex = min(active, max(list.count - 1, 0))
    }

    public func addLayer() {
        let nextNumber = layers.count + 1
        let created = engineBridge.addLayer(name: "Capa \(nextNumber)")
        if created != UInt32.max {
            markDocumentDirty()
        }
        refreshLayersFromEngine()
    }

    public func selectLayer(at index: Int) {
        if engineBridge.selectLayer(at: UInt32(index)) {
            refreshLayersFromEngine()
        }
    }

    public func duplicateLayer(at index: Int) {
        if engineBridge.duplicateLayer(at: UInt32(index)) >= 0 {
            markDocumentDirty()
            refreshLayersFromEngine()
        }
    }

    public func deleteLayer(at index: Int) {
        guard layers.count > 1 else { return }
        if engineBridge.deleteLayer(at: UInt32(index)) {
            markDocumentDirty()
            refreshLayersFromEngine()
        }
    }

    public func moveLayer(from: Int, to: Int) {
        guard from != to, to >= 0, to < layers.count else { return }
        if engineBridge.moveLayer(from: UInt32(from), to: UInt32(to)) {
            markDocumentDirty()
            refreshLayersFromEngine()
        }
    }

    public func setLayerVisibility(at index: Int, visible: Bool) {
        engineBridge.setLayerVisibility(at: UInt32(index), visible: visible)
        markDocumentDirty()
        refreshLayersFromEngine()
    }

    public func setLayerOpacity(at index: Int, opacity: Float) {
        engineBridge.setLayerOpacity(at: UInt32(index), opacity: opacity)
        if index < layers.count {
            layers[index].opacity = opacity
        }
        markDocumentDirty()
    }

    public func setLayerLocked(at index: Int, locked: Bool) {
        engineBridge.setLayerLocked(at: UInt32(index), locked: locked)
        markDocumentDirty()
        refreshLayersFromEngine()
    }

    public func renameLayer(at index: Int, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        engineBridge.renameLayer(at: UInt32(index), name: trimmed)
        markDocumentDirty()
        refreshLayersFromEngine()
    }

    public func mergeLayerDown(at index: Int) {
        guard index > 0 else { return }
        if engineBridge.mergeLayerDown(at: UInt32(index)) {
            markDocumentDirty()
            refreshLayersFromEngine()
            showToast(message: "Capa fusionada hacia abajo", detail: nil)
        }
    }

    public func duplicateActiveLayer() {
        duplicateLayer(at: activeLayerIndex)
    }

    public func deleteActiveLayer() {
        deleteLayer(at: activeLayerIndex)
    }

    public func mergeActiveLayerDown() {
        mergeLayerDown(at: activeLayerIndex)
    }

    public func moveActiveLayer(delta: Int) {
        let target = activeLayerIndex + delta
        moveLayer(from: activeLayerIndex, to: target)
    }

    public func toggleActiveLayerVisibility() {
        guard let current = activeLayer else { return }
        setLayerVisibility(at: current.index, visible: !current.visible)
    }

    public func toggleActiveLayerLock() {
        guard let current = activeLayer else { return }
        setLayerLocked(at: current.index, locked: !current.locked)
    }

    // MARK: - Undo / Redo

    public func undo() {
        if engineBridge.undo() {
            markDocumentDirty()
            refreshLayersFromEngine()
            refreshMixingTrayImage()
            showToast(message: "Deshecho", detail: nil)
        }
    }

    public func redo() {
        if engineBridge.redo() {
            markDocumentDirty()
            refreshLayersFromEngine()
            refreshMixingTrayImage()
            showToast(message: "Rehecho", detail: nil)
        }
    }

    // MARK: - Document Lifecycle (.avpp), Safe Format Change & Image Export

    /// Stages a requested canvas format change without modifying the active canvas, layers, or
    /// undo history until the user explicitly confirms creating a new sheet.
    public func requestCanvasPresetChange(_ preset: CanvasPresetChoice) {
        guard preset != canvasPreset else {
            pendingCanvasPresetChange = nil
            return
        }
        pendingCanvasPresetChange = preset
    }

    /// Cancels a staged canvas format change, preserving the active preset and document untouched.
    public func cancelPendingCanvasPresetChange() {
        pendingCanvasPresetChange = nil
    }

    /// Confirms a requested canvas format change explicitly (immune to SwiftUI `.alert` dismissal
    /// setting `isPresented = false` before invoking button action closures) and routes cleanly
    /// through `createNewDocument`.
    @discardableResult
    public func confirmCanvasPresetChange(to requested: CanvasPresetChoice) -> Bool {
        pendingCanvasPresetChange = nil
        guard requested != canvasPreset else { return false }
        createNewDocument(preset: requested, support: supportKind, warmth: supportWarmth)
        return true
    }

    /// Confirms the staged canvas format change and routes cleanly through `createNewDocument`.
    @discardableResult
    public func confirmPendingCanvasPresetChange() -> Bool {
        guard let requested = pendingCanvasPresetChange else { return false }
        return confirmCanvasPresetChange(to: requested)
    }

    private func syncDocumentStateAfterLoad() {
        let t = engineBridge.pollTelemetry()
        telemetry = t
        if let matched = CanvasPresetChoice.matchingDimensions(width: t.canvasWidth, height: t.canvasHeight) {
            canvasPreset = matched
        }
        supportKind = engineBridge.supportKind()
        supportWarmth = engineBridge.supportWarmth()
        let recipe = engineBridge.activePigmentRecipe()
        activeRecipe = recipe
        brushWater = recipe.water
        brushLoad = recipe.load
        hasCustomSampledSwatch = false
        resetCamera()
        refreshLayersFromEngine()
        refreshMixingTrayImage()
        invalidateBrushPreviews()
        onBrushVisualChanged?()
    }

    public func createNewDocument(preset: CanvasPresetChoice, support: SupportKindChoice, warmth: Float) {
        engineBridge.newDocument(preset: preset, support: support, warmth: warmth)
        pendingCanvasPresetChange = nil
        canvasPreset = preset
        supportKind = support
        supportWarmth = warmth
        currentDocumentURL = nil
        hasUnsavedChanges = false
        autosaveManager.clearRecovery()
        if let restoredURL = restoredRecoveryURL {
            autosaveManager.clearSnapshot(at: restoredURL)
            restoredRecoveryURL = nil
        }
        autosaveManager.bindToDocument(url: nil)
        pendingRecoveryURL = nil
        isRecoveryBannerVisible = false
        recoveryTimestamp = nil
        resetCamera()
        refreshLayersFromEngine()
        refreshMixingTrayImage()
        invalidateBrushPreviews()
        onBrushVisualChanged?()
        notifyWindowMetadataChanged()
        showToast(message: "Nuevo pliego listo", detail: "\(preset.label) · \(support.label)")
    }

    @discardableResult
    public func saveDocument(to url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        let ok = engineBridge.saveAvpp(path: standardized.path)
        if ok {
            currentDocumentURL = standardized
            hasUnsavedChanges = false
            autosaveManager.clearRecovery()
            if let restoredURL = restoredRecoveryURL {
                autosaveManager.clearSnapshot(at: restoredURL)
                restoredRecoveryURL = nil
            }
            autosaveManager.bindToDocument(url: standardized)
            autosaveManager.clearRecovery()
            pendingRecoveryURL = nil
            isRecoveryBannerVisible = false
            recoveryTimestamp = nil
            recentDocumentURLs = recentDocumentsStore.record(standardized)
            systemRecentDocumentRecorder(standardized)
            notifyWindowMetadataChanged()
            showToast(message: "Obra guardada", detail: standardized.lastPathComponent)
        } else {
            showToast(message: "No se pudo guardar el documento", detail: standardized.lastPathComponent)
        }
        return ok
    }

    @discardableResult
    public func loadDocument(from url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        let ok = engineBridge.loadAvpp(path: standardized.path)
        if ok {
            currentDocumentURL = standardized
            autosaveManager.clearRecovery()
            if let restoredURL = restoredRecoveryURL {
                autosaveManager.clearSnapshot(at: restoredURL)
                restoredRecoveryURL = nil
            }
            autosaveManager.bindToDocument(url: standardized)
            syncDocumentStateAfterLoad()
            hasUnsavedChanges = false
            pendingRecoveryURL = nil
            isRecoveryBannerVisible = false
            recoveryTimestamp = nil
            recentDocumentURLs = recentDocumentsStore.record(standardized)
            systemRecentDocumentRecorder(standardized)
            notifyWindowMetadataChanged()
            showToast(message: "Obra abierta", detail: standardized.lastPathComponent)
        } else {
            if !FileManager.default.fileExists(atPath: standardized.path) {
                recentDocumentURLs = recentDocumentsStore.remove(standardized)
            }
            showToast(message: "No se pudo abrir el archivo .avpp", detail: standardized.lastPathComponent)
        }
        return ok
    }

    @discardableResult
    public func exportImage(to url: URL, format: ExportFormatChoice) -> Bool {
        let ok = engineBridge.exportImage(path: url.path, format: format)
        if ok {
            showToast(message: "Imagen exportada", detail: "\(url.lastPathComponent) · \(format.label)")
        } else {
            showToast(message: "No se pudo exportar la imagen", detail: url.lastPathComponent)
        }
        return ok
    }

    // MARK: - Telemetry & Engine Sync

    public func handlePolledTelemetry(_ snapshot: TelemetrySnapshot) {
        let layerMetaChanged = snapshot.layerCount != telemetryLayerCount
            || snapshot.activeLayerIndex != telemetry.activeLayerIndex
            || snapshot.wetStatus != wetStatus

        if canUndo != snapshot.canUndo {
            canUndo = snapshot.canUndo
        }
        if canRedo != snapshot.canRedo {
            canRedo = snapshot.canRedo
        }
        if wetStatus != snapshot.wetStatus {
            wetStatus = snapshot.wetStatus
        }
        if telemetryLayerCount != snapshot.layerCount {
            telemetryLayerCount = snapshot.layerCount
        }
        if abs(telemetryActiveRecipeR - snapshot.activeRecipeR) > 1e-4 {
            telemetryActiveRecipeR = snapshot.activeRecipeR
        }
        if abs(telemetryActiveRecipeG - snapshot.activeRecipeG) > 1e-4 {
            telemetryActiveRecipeG = snapshot.activeRecipeG
        }
        if abs(telemetryActiveRecipeB - snapshot.activeRecipeB) > 1e-4 {
            telemetryActiveRecipeB = snapshot.activeRecipeB
        }

        let functionalTelemetryChanged = layerMetaChanged
            || snapshot.canUndo != telemetry.canUndo
            || snapshot.canRedo != telemetry.canRedo
            || snapshot.undoSteps != telemetry.undoSteps
            || snapshot.redoSteps != telemetry.redoSteps
            || snapshot.canvasWidth != telemetry.canvasWidth
            || snapshot.canvasHeight != telemetry.canvasHeight
            || abs(snapshot.brushWaterRemaining - telemetry.brushWaterRemaining) > 0.002
            || abs(snapshot.brushPigmentRemaining - telemetry.brushPigmentRemaining) > 0.002
            || abs(snapshot.activeRecipeR - telemetry.activeRecipeR) > 1e-4
            || abs(snapshot.activeRecipeG - telemetry.activeRecipeG) > 1e-4
            || abs(snapshot.activeRecipeB - telemetry.activeRecipeB) > 1e-4

        if (showTelemetryHUD && snapshot != telemetry) || functionalTelemetryChanged {
            telemetry = snapshot
        }
        if layerMetaChanged || layers.isEmpty {
            refreshLayersFromEngine()
        }
    }

    public func syncEngineConfiguration() {
        engineBridge.setStudioTheme(studioTheme)
        engineBridge.setSupport(kind: supportKind, warmth: supportWarmth)
        engineBridge.setTool(selectedTool)
        engineBridge.setPigmentRecipe(activeRecipe)
        engineBridge.setBrushSize(brushSize)
        engineBridge.setBrushWater(brushWater)
        engineBridge.setBrushLoad(brushLoad)
        engineBridge.setBrushDynamics(brushDynamics)
        engineBridge.setStabilization(stabilization)
        engineBridge.setPressureSpline(pressureSpline)
        engineBridge.setGravity(x: gravityX, y: gravityY)
        engineBridge.setDryingPaused(dryingPaused)
        engineBridge.setDryingSpeed(dryingSpeed)
        engineBridge.setRenderMode(moistureMap: renderMoistureMap)
        engineBridge.setViewportSafeInsets(camera.safeInsets)
        engineBridge.setViewport(camera)
        refreshLayersFromEngine()
        refreshMixingTrayImage()
        onThemeChanged?(studioTheme)
    }

    // MARK: - Quiet Toast Feedback

    public func showToast(message: String, detail: String?, swatch: (Float, Float, Float)? = nil) {
        toastTask?.cancel()
        let next = StudioToast(
            message: message,
            detail: detail,
            swatchR: swatch?.0,
            swatchG: swatch?.1,
            swatchB: swatch?.2
        )
        performStudioAnimation(.easeOut(duration: 0.16)) {
            toast = next
        }
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            self?.performStudioAnimation(.easeOut(duration: 0.25)) {
                if self?.toast?.id == next.id {
                    self?.toast = nil
                }
            }
        }
    }
}
