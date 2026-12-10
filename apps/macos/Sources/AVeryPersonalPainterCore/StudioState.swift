import AppKit
import CAvppEngine
import CoreGraphics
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
        case .rightHanded: "Diestro (izq.)"
        case .leftHanded: "Zurdo (der.)"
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

// MARK: - Curated 10-Instrument Medium & Tool Catalog

public enum MediumFamily: String, CaseIterable, Identifiable, Sendable {
    case watercolor
    case graphite

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .watercolor: "Acuarela"
        case .graphite: "Grafito"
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

    public static let watercolorTools: [ToolChoice] = [
        .watercolorRound,
        .watercolorMop,
        .watercolorFlat,
        .watercolorLiner,
        .waterBrush,
        .absorbentSponge,
    ]

    public static let graphiteTools: [ToolChoice] = [
        .graphite2H,
        .graphite2B,
        .graphite6B,
        .kneadedEraser,
    ]

    public var id: UInt32 { rawValue }

    public var medium: MediumFamily {
        switch self {
        case .graphite2H, .graphite2B, .graphite6B, .kneadedEraser:
            .graphite
        default:
            .watercolor
        }
    }

    public var isGraphite: Bool { medium == .graphite }

    public var usesWater: Bool {
        medium == .watercolor && self != .absorbentSponge
    }

    public var usesPigmentLoad: Bool {
        switch self {
        case .watercolorRound, .watercolorMop, .watercolorFlat, .watercolorLiner:
            true
        default:
            false
        }
    }

    public var name: String {
        switch self {
        case .watercolorRound: "Pincel Redondo"
        case .watercolorMop: "Mopa / Aguada"
        case .watercolorFlat: "Pincel Plano"
        case .watercolorLiner: "Delineador"
        case .waterBrush: "Pincel de Agua"
        case .absorbentSponge: "Esponja Secante"
        case .graphite2H: "Lápiz 2H"
        case .graphite2B: "Lápiz 2B"
        case .graphite6B: "Lápiz 6B"
        case .kneadedEraser: "Borrador Moldeable"
        }
    }

    public var shortName: String {
        switch self {
        case .watercolorRound: "Redondo"
        case .watercolorMop: "Mopa"
        case .watercolorFlat: "Plano"
        case .watercolorLiner: "Delineador"
        case .waterBrush: "Agua"
        case .absorbentSponge: "Esponja"
        case .graphite2H: "2H"
        case .graphite2B: "2B"
        case .graphite6B: "6B"
        case .kneadedEraser: "Borrador"
        }
    }

    public var symbolName: String {
        switch self {
        case .watercolorRound: "paintbrush.pointed.fill"
        case .watercolorMop: "drop.triangle.fill"
        case .watercolorFlat: "rectangle.portrait.tophalf.filled"
        case .watercolorLiner: "pencil.tip"
        case .waterBrush: "drop.fill"
        case .absorbentSponge: "rectangle.dashed"
        case .graphite2H: "pencil.line"
        case .graphite2B: "pencil"
        case .graphite6B: "scribble.variable"
        case .kneadedEraser: "eraser.fill"
        }
    }

    public var defaultSize: Float {
        switch self {
        case .watercolorRound: 48.0
        case .watercolorMop: 120.0
        case .watercolorFlat: 64.0
        case .watercolorLiner: 14.0
        case .waterBrush: 60.0
        case .absorbentSponge: 84.0
        case .graphite2H: 6.0
        case .graphite2B: 10.0
        case .graphite6B: 18.0
        case .kneadedEraser: 36.0
        }
    }

    public var minSize: Float {
        switch self {
        case .watercolorRound: 6.0
        case .watercolorMop: 24.0
        case .watercolorFlat: 10.0
        case .watercolorLiner: 3.0
        case .waterBrush: 8.0
        case .absorbentSponge: 14.0
        case .graphite2H: 2.0
        case .graphite2B: 2.5
        case .graphite6B: 3.0
        case .kneadedEraser: 6.0
        }
    }

    public var maxSize: Float {
        switch self {
        case .watercolorRound: 260.0
        case .watercolorMop: 320.0
        case .watercolorFlat: 280.0
        case .watercolorLiner: 72.0
        case .waterBrush: 300.0
        case .absorbentSponge: 300.0
        case .graphite2H: 48.0
        case .graphite2B: 72.0
        case .graphite6B: 110.0
        case .kneadedEraser: 160.0
        }
    }

    public var defaultWater: Float {
        switch self {
        case .watercolorRound: 0.65
        case .watercolorMop: 0.84
        case .watercolorFlat: 0.58
        case .watercolorLiner: 0.54
        case .waterBrush: 0.78
        case .absorbentSponge: 0.0
        case .graphite2H, .graphite2B, .graphite6B, .kneadedEraser: 0.0
        }
    }

    public var defaultLoad: Float {
        switch self {
        case .watercolorRound: 0.72
        case .watercolorMop: 0.58
        case .watercolorFlat: 0.76
        case .watercolorLiner: 0.86
        case .waterBrush: 0.0
        case .absorbentSponge: 0.0
        case .graphite2H: 0.52
        case .graphite2B: 0.74
        case .graphite6B: 0.92
        case .kneadedEraser: 0.0
        }
    }

    public var cursorBaseAspect: Double {
        switch self {
        case .watercolorFlat: 2.6
        case .watercolorLiner: 1.15
        case .absorbentSponge, .kneadedEraser: 1.15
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
        }
    }
}

public struct ToolMemory: Equatable, Sendable {
    public var size: Float
    public var water: Float
    public var load: Float

    public init(size: Float, water: Float, load: Float) {
        self.size = size
        self.water = water
        self.load = load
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
        case .classic14: "Acuarela clásica 14"
        case .limitedTriad: "Tríada limitada"
        case .earthBotanical: "Tierras y botánica"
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
        customOpacity: CustomOpacityChoice?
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
    }

    public var isGranulating: Bool { granulation >= 0.50 }
    public var isHighStaining: Bool { staining >= 0.65 }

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
        case .coldPress: "Prensado en frío"
        case .rough: "Grano grueso"
        case .hotPress: "Prensado en caliente"
        case .warmCream: "Crema cálido"
        }
    }

    public var shortLabel: String {
        switch self {
        case .coldPress: "Frío"
        case .rough: "Grueso"
        case .hotPress: "Caliente"
        case .warmCream: "Crema"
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
        case .directOneEuro: "1€ Directo"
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

public struct LayerItem: Identifiable, Equatable, Sendable {
    public let index: Int
    public let id: UInt64
    public var name: String
    public var visible: Bool
    public var opacity: Float
    public var locked: Bool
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
        self.wetStatus = WetStatus(rawEngineValue: cValue.wet_state)
        self.hasGraphite = cValue.has_graphite
        self.hasPaint = cValue.has_paint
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

    public init(
        panX: Float = 0.0,
        panY: Float = 0.0,
        zoom: Float = 1.0,
        rotationRad: Float = 0.0,
        flipX: Bool = false
    ) {
        self.panX = panX
        self.panY = panY
        self.zoom = zoom
        self.rotationRad = rotationRad
        self.flipX = flipX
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

    public func fitScale(viewSize: CGSize, canvasSize: CGSize) -> Double {
        guard viewSize.width > 0, viewSize.height > 0,
              canvasSize.width > 0, canvasSize.height > 0 else {
            return 1.0
        }
        return Self.fitMarginFactor * min(
            Double(viewSize.width) / Double(canvasSize.width),
            Double(viewSize.height) / Double(canvasSize.height)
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
        let scale = effectiveScreenScale(viewSize: viewSize, canvasSize: canvasSize)
        var dx = (Double(screenPointYDown.x) - Double(viewSize.width) * 0.5) / scale
        let dy = (Double(screenPointYDown.y) - Double(viewSize.height) * 0.5) / scale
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
        let sx = Double(viewSize.width) * 0.5 + dx * scale
        let sy = Double(viewSize.height) * 0.5 + dy * scale
        return CGPoint(x: sx, y: sy)
    }

    public mutating func anchorCanvasPoint(
        _ canvasPoint: CGPoint,
        at screenPointYDown: CGPoint,
        viewSize: CGSize,
        canvasSize: CGSize
    ) {
        let scale = effectiveScreenScale(viewSize: viewSize, canvasSize: canvasSize)
        var dx = (Double(screenPointYDown.x) - Double(viewSize.width) * 0.5) / scale
        let dy = (Double(screenPointYDown.y) - Double(viewSize.height) * 0.5) / scale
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

public struct RadialMenuState: Equatable, Sendable {
    public var isOpen: Bool
    public var centerYDown: CGPoint
    public var hoveredIndex: Int?

    public init(isOpen: Bool = false, centerYDown: CGPoint = .zero, hoveredIndex: Int? = nil) {
        self.isOpen = isOpen
        self.centerYDown = centerYDown
        self.hoveredIndex = hoveredIndex
    }
}

// MARK: - Main Studio Model

@MainActor
@Observable
public final class StudioModel {
    public static let minBrushSize: Float = 2.0
    public static let maxBrushSize: Float = 320.0
    public static let autosaveIntervalSeconds: Int = 60

    public let engineBridge = EngineBridge()
    public let factoryPigments: [PigmentMetadata]
    public let recentDocumentsStore: RecentDocumentsStore
    public let autosaveManager: AutosaveManager

    @ObservationIgnored
    private let userDefaults: UserDefaults

    @ObservationIgnored
    private var suppressCanvasPresetSideEffects: Bool = false

    public var customPigments: [Int: PigmentMetadata] = [:]
    public var selectedPigmentSet: PigmentSetChoice = .classic14

    public var activeRecipe: PigmentRecipeModel = .single(slot: 0, water: 0.65, load: 0.72)
    public var activeRecipeSwatchColor: Color = Color(.displayP3, red: 0.14, green: 0.24, blue: 0.65, opacity: 1.0)
    public var hasCustomSampledSwatch: Bool = false

    public var selectedTool: ToolChoice = .watercolorRound
    public var lastWatercolorPaintTool: ToolChoice = .watercolorRound
    public var recentTools: [ToolChoice] = [.watercolorRound, .watercolorMop, .graphite2B]
    private var toolMemories: [ToolChoice: ToolMemory]

    public var stylusEraserActive: Bool = false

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
            activeRecipe.load = clamped
            engineBridge.setBrushLoad(clamped)
        }
    }

    public var canvasPreset: CanvasPresetChoice = .preset2K {
        didSet {
            guard oldValue != canvasPreset, !suppressCanvasPresetSideEffects else { return }
            engineBridge.setCanvasPreset(canvasPreset)
            resetCamera()
            refreshLayersFromEngine()
            markDocumentDirty()
            onBrushVisualChanged?()
        }
    }

    public var supportKind: SupportKindChoice = .coldPress
    public var supportWarmth: Float = 0.35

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

    // Popovers, Sheets & Transient Dialog Drafts (kept in @Observable for full Swift 6 CLT portability)
    public var isLayersPopoverOpen: Bool = false
    public var isSupportPopoverOpen: Bool = false
    public var isPreferencesPopoverOpen: Bool = false
    public var isNewDocumentSheetOpen: Bool = false
    public var isExportImageSheetOpen: Bool = false
    public var isCustomPigmentPopoverOpen: Bool = false

    public var customPigmentNameDraft: String = "Tono personal"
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

    public init(
        userDefaults: UserDefaults = .standard,
        recentDocumentsStore: RecentDocumentsStore? = nil,
        autosaveManager: AutosaveManager? = nil
    ) {
        self.userDefaults = userDefaults
        let resolvedRecents = recentDocumentsStore ?? RecentDocumentsStore(defaults: userDefaults)
        self.recentDocumentsStore = resolvedRecents
        self.autosaveManager = autosaveManager ?? AutosaveManager()

        let catalog = PigmentMetadata.loadFactoryCatalog()
        self.factoryPigments = catalog

        var memories: [ToolChoice: ToolMemory] = [:]
        for tool in ToolChoice.allCases {
            memories[tool] = ToolMemory(
                size: tool.defaultSize,
                water: tool.defaultWater,
                load: tool.defaultLoad
            )
        }
        self.toolMemories = memories

        let savedTheme = userDefaults.object(forKey: "avpp.studioTheme") as? Int
        self.studioTheme = savedTheme.flatMap { StudioThemeChoice(rawValue: UInt32($0)) } ?? .lightStone

        let savedHand = userDefaults.string(forKey: "avpp.handedness")
        self.handedness = savedHand.flatMap { HandednessChoice(rawValue: $0) } ?? .rightHanded

        let savedCursor = userDefaults.string(forKey: "avpp.cursorStyle")
        self.cursorStyle = savedCursor.flatMap { CursorStyleChoice(rawValue: $0) } ?? .brushContour

        if userDefaults.object(forKey: "avpp.showTelemetryHUD") != nil {
            self.showTelemetryHUD = userDefaults.bool(forKey: "avpp.showTelemetryHUD")
        } else {
            self.showTelemetryHUD = true
        }

        self.recentDocumentURLs = resolvedRecents.recentURLs()

        if let pb29 = catalog.first {
            self.activeRecipeSwatchColor = pb29.swatchColor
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
        return telemetry.activeRecipeColor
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

    public var documentDisplayTitle: String {
        currentDocumentURL?.deletingPathExtension().lastPathComponent ?? "Obra sin título"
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

        if !pendingOpenDocumentURLs.isEmpty {
            let queued = pendingOpenDocumentURLs
            pendingOpenDocumentURLs.removeAll()
            for url in queued where url.pathExtension.lowercased() == "avpp" {
                _ = loadDocument(from: url)
            }
        } else if autosaveManager.hasRecoverySnapshot {
            recoveryTimestamp = autosaveManager.recoveryTimestamp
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
        guard autosaveManager.hasRecoverySnapshot else {
            isRecoveryBannerVisible = false
            recoveryTimestamp = nil
            return false
        }

        let ok = engineBridge.loadAvpp(path: autosaveManager.recoveryFileURL.path)
        if ok {
            currentDocumentURL = nil
            syncDocumentStateAfterLoad()
            isRecoveryBannerVisible = false
            recoveryTimestamp = nil
            hasUnsavedChanges = true
            notifyWindowMetadataChanged()
            showToast(message: "Recuperación automática restaurada", detail: "Guarda tu obra con ⌘S")
        } else {
            autosaveManager.clearRecovery()
            isRecoveryBannerVisible = false
            recoveryTimestamp = nil
            showToast(message: "No se pudo restaurar la recuperación automática", detail: nil)
        }
        return ok
    }

    public func discardAutosaveRecovery() {
        autosaveManager.clearRecovery()
        isRecoveryBannerVisible = false
        recoveryTimestamp = nil
        showToast(message: "Recuperación automática descartada", detail: nil)
    }

    /// Cancels periodic autosave and removes `recovery.avpp` on normal clean termination
    /// so the recovery banner appears only after an unexpected crash or forced kill.
    public func prepareForCleanTermination() {
        autosaveTask?.cancel()
        autosaveTask = nil
        autosaveManager.clearRecovery()
        isRecoveryBannerVisible = false
        recoveryTimestamp = nil
    }

    // MARK: - Tool Selection & Memory

    public func selectTool(_ tool: ToolChoice) {
        if selectedTool != tool {
            toolMemories[selectedTool] = ToolMemory(size: brushSize, water: brushWater, load: brushLoad)
        }

        selectedTool = tool
        if tool.usesPigmentLoad {
            lastWatercolorPaintTool = tool
        }

        recentTools.removeAll { $0 == tool }
        recentTools.insert(tool, at: 0)
        if recentTools.count > 3 {
            recentTools.removeLast(recentTools.count - 3)
        }

        let memory = toolMemories[tool] ?? ToolMemory(
            size: tool.defaultSize,
            water: tool.defaultWater,
            load: tool.defaultLoad
        )
        engineBridge.setTool(tool)
        brushSize = memory.size
        brushWater = memory.water
        brushLoad = memory.load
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
        let finalName = cleanName.isEmpty ? "Tono personal \(slot - 13)" : cleanName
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
            customOpacity: opacity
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
        showToast(message: "Útil enjuagado en vaso de agua", detail: "Carga 0% · agua limpia")
    }

    public func strokeMixingTray(
        x: Float,
        y: Float,
        prevX: Float,
        prevY: Float,
        pressure: Float,
        isStart: Bool
    ) {
        engineBridge.strokeMixingTray(
            x: x,
            y: y,
            prevX: prevX,
            prevY: prevY,
            pressure: pressure,
            isStart: isStart
        )
        let sampled = engineBridge.sampleMixingTray(x: x, y: y)
        if !sampled.isCleanWater {
            activeRecipe = sampled
            hasCustomSampledSwatch = false
            brushWater = sampled.water
            brushLoad = sampled.load
        }
        markDocumentDirty()
        refreshMixingTrayImage()
    }

    public func sampleMixingTrayOnly(x: Float, y: Float) {
        let sampled = engineBridge.sampleMixingTray(x: x, y: y)
        applyRecipe(sampled)
        showToast(message: "Receta tomada de la bandeja", detail: activeRecipeSubtitle)
    }

    public func clearMixingTray() {
        engineBridge.clearMixingTray()
        markDocumentDirty()
        refreshMixingTrayImage()
        showToast(message: "Bandeja cerámica limpia", detail: nil)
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
                : String(format: "Muestreo físico seco (ΔE %.1f)", result.perceptualDelta))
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
    }

    public func setSupportWarmth(_ warmth: Float) {
        let clamped = min(max(warmth, 0.0), 1.0)
        supportWarmth = clamped
        engineBridge.setSupport(kind: supportKind, warmth: clamped)
        markDocumentDirty()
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

    public func wetEntireSupport(amount: Float = 0.65) {
        engineBridge.wetEntireSupport(amount: amount)
        markDocumentDirty()
        refreshLayersFromEngine()
    }

    public func dryInstantly() {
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

    public func resetCamera() {
        var next = camera
        next.reset()
        updateCamera(next)
    }

    public func toggleFlipX() {
        var next = camera
        next.flipX.toggle()
        updateCamera(next)
    }

    public func toggleFocusMode() {
        withAnimation(.easeInOut(duration: 0.2)) {
            isFocusMode.toggle()
            if isFocusMode {
                isPaletteOpen = false
                radialMenu.isOpen = false
            }
        }
    }

    public func togglePalette() {
        withAnimation(.snappy(duration: 0.20)) {
            isPaletteOpen.toggle()
            if isPaletteOpen {
                isFocusMode = false
                refreshMixingTrayImage()
            }
        }
    }

    public func handleCanvasTouchDown() {
        if radialMenu.isOpen {
            radialMenu.isOpen = false
        }
        if isPaletteOpen && !isPalettePinned {
            withAnimation(.easeOut(duration: 0.16)) {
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

    // MARK: - Document Lifecycle (.avpp) & Image Export

    private func setCanvasPresetSilently(_ preset: CanvasPresetChoice) {
        suppressCanvasPresetSideEffects = true
        canvasPreset = preset
        suppressCanvasPresetSideEffects = false
    }

    private func syncDocumentStateAfterLoad() {
        let t = engineBridge.pollTelemetry()
        telemetry = t
        if let matched = CanvasPresetChoice.matchingDimensions(width: t.canvasWidth, height: t.canvasHeight) {
            setCanvasPresetSilently(matched)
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
        onBrushVisualChanged?()
    }

    public func createNewDocument(preset: CanvasPresetChoice, support: SupportKindChoice, warmth: Float) {
        engineBridge.newDocument(preset: preset, support: support, warmth: warmth)
        setCanvasPresetSilently(preset)
        supportKind = support
        supportWarmth = warmth
        currentDocumentURL = nil
        hasUnsavedChanges = false
        autosaveManager.clearRecovery()
        isRecoveryBannerVisible = false
        recoveryTimestamp = nil
        resetCamera()
        refreshLayersFromEngine()
        refreshMixingTrayImage()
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
            isRecoveryBannerVisible = false
            recoveryTimestamp = nil
            recentDocumentURLs = recentDocumentsStore.record(standardized)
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
            syncDocumentStateAfterLoad()
            hasUnsavedChanges = false
            isRecoveryBannerVisible = false
            recoveryTimestamp = nil
            recentDocumentURLs = recentDocumentsStore.record(standardized)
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
        let layerMetaChanged = snapshot.layerCount != telemetry.layerCount
            || snapshot.activeLayerIndex != telemetry.activeLayerIndex
            || snapshot.wetStatus != telemetry.wetStatus
        if snapshot != telemetry {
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
        engineBridge.setStabilization(stabilization)
        engineBridge.setPressureSpline(pressureSpline)
        engineBridge.setGravity(x: gravityX, y: gravityY)
        engineBridge.setDryingPaused(dryingPaused)
        engineBridge.setDryingSpeed(dryingSpeed)
        engineBridge.setRenderMode(moistureMap: renderMoistureMap)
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
        withAnimation(.easeOut(duration: 0.16)) {
            toast = next
        }
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                if self?.toast?.id == next.id {
                    self?.toast = nil
                }
            }
        }
    }
}
