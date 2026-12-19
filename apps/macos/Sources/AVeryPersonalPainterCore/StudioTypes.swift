import AppKit
import CAvppEngine
import CoreGraphics
import Foundation
import SwiftUI

/// Safely decodes a fixed-size null-terminated UTF-8 byte tuple imported from C.
public func decodeCUTF8<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { raw in
        let bytes = raw.prefix { $0 != 0 }
        return String(decoding: bytes, as: UTF8.self)
    }
}

// MARK: - Mixing Tray, Saved Mixtures & Pigments

public enum MixingTrayModeChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case mixBrush = 0
    case waterDropper = 1
    case cleanWipe = 2
    case sampleOnly = 3

    public var id: UInt32 { rawValue }

    public var label: String {
        switch self {
        case .mixBrush: StudioL10n.string("Mezclar")
        case .waterDropper: StudioL10n.string("Agua")
        case .cleanWipe: StudioL10n.string("Esponja")
        case .sampleOnly: StudioL10n.string("Muestrear")
        }
    }

    public var menuLabel: String {
        switch self {
        case .mixBrush: StudioL10n.string("Mezclar con pincel")
        case .waterDropper: StudioL10n.string("Gota de agua")
        case .cleanWipe: StudioL10n.string("Esponja limpiadora")
        case .sampleOnly: StudioL10n.string("Muestrear receta")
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
            StudioL10n.string("Arrastra para mezclar sobre la porcelana · clic derecho o ⌥+clic para muestrear")
        case .waterDropper:
            StudioL10n.string("Toca o arrastra para soltar agua limpia y diluir los lavados en la porcelana")
        case .cleanWipe:
            StudioL10n.string("Arrastra para limpiar una zona concreta hasta recuperar la porcelana blanca")
        case .sampleOnly:
            StudioL10n.string("Haz clic sobre cualquier charco para cargar la receta sin alterar la mezcla")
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

public enum PigmentSetChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case classic14 = 0
    case limitedTriad = 1
    case earthBotanical = 2

    public var id: UInt32 { rawValue }

    public var label: String {
        switch self {
        case .classic14: StudioL10n.string("Clásico (14)")
        case .limitedTriad: StudioL10n.string("Paisaje")
        case .earthBotanical: StudioL10n.string("Botánico")
        }
    }

    public var shortLabel: String {
        switch self {
        case .classic14: StudioL10n.string("Clásico")
        case .limitedTriad: StudioL10n.string("Paisaje")
        case .earthBotanical: StudioL10n.string("Botánico")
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
        case .transparent: StudioL10n.string("Transparente")
        case .semiOpaque: StudioL10n.string("Semiopaco")
        case .opaque: StudioL10n.string("Cubriente")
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
                return id == 14 ? StudioL10n.string("Mío 1") : StudioL10n.string("Mío 2")
            }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return id == 14 ? StudioL10n.string("Mío 1") : StudioL10n.string("Mío 2")
            }
            if trimmed.count <= 10 {
                return trimmed
            }
            return String(trimmed.prefix(9)) + "…"
        }
        switch id {
        case 0: return StudioL10n.string("Ultramar")
        case 1: return StudioL10n.string("Amarillo I.")
        case 2: return StudioL10n.string("Sombra T.")
        case 3: return StudioL10n.string("Limón")
        case 4: return StudioL10n.string("Ocre")
        case 5: return StudioL10n.string("Pirrol")
        case 6: return StudioL10n.string("Alizarina")
        case 7: return StudioL10n.string("Cobalto")
        case 8: return StudioL10n.string("Ftalo")
        case 9: return StudioL10n.string("Viridian")
        case 10: return StudioL10n.string("Siena T.")
        case 11: return StudioL10n.string("Gris Payne")
        case 12: return StudioL10n.string("Violeta")
        case 13: return StudioL10n.string("Titanio")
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
            parts.append(StudioL10n.string("Granulación"))
        }
        if isHighStaining {
            parts.append(StudioL10n.string("Tinción alta"))
        } else if staining < 0.35 {
            parts.append(StudioL10n.string("Levantamiento fácil"))
        }
        if transparency >= 0.72 {
            parts.append(StudioL10n.string("Transparente"))
        } else if transparency >= 0.38 {
            parts.append(StudioL10n.string("Semiopaco"))
        } else {
            parts.append(StudioL10n.string("Cubriente"))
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

// MARK: - Supports, Moisture Status, Layers, Viewport & Telemetry

public enum SupportKindChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case coldPress = 0
    case rough = 1
    case hotPress = 2
    case warmCream = 3

    public var id: UInt32 { rawValue }

    public var label: String {
        switch self {
        case .coldPress: StudioL10n.string("Grano Fino")
        case .rough: StudioL10n.string("Grano Grueso")
        case .hotPress: StudioL10n.string("Satinado")
        case .warmCream: StudioL10n.string("Crema Cálido")
        }
    }

    public var shortLabel: String {
        switch self {
        case .coldPress: StudioL10n.string("Fino")
        case .rough: StudioL10n.string("Grueso")
        case .hotPress: StudioL10n.string("Satinado")
        case .warmCream: StudioL10n.string("Crema")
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
        case .coldPress: StudioL10n.string("Grano equilibrado · algodón versátil")
        case .rough: StudioL10n.string("Valles profundos · granulación marcada")
        case .hotPress: StudioL10n.string("Grano fino satinado · veladuras limpias")
        case .warmCream: StudioL10n.string("Algodón marfil cálido de archivo")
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
        case .dry: StudioL10n.string("Seco")
        case .wetActive: StudioL10n.string("Húmedo")
        case .wetPaused: StudioL10n.string("Húmedo (pausa)")
        }
    }

    public var layerBadgeLabel: String {
        switch self {
        case .dry: StudioL10n.string("Seca")
        case .wetActive: StudioL10n.string("Húmeda activa")
        case .wetPaused: StudioL10n.string("Húmeda en pausa")
        }
    }
}

public enum LayerBlendModeChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case normal = 0
    case multiplyGlaze = 1
    case screenLight = 2

    public var id: UInt32 { rawValue }

    public var label: String {
        switch self {
        case .normal: StudioL10n.string("Normal")
        case .multiplyGlaze: StudioL10n.string("Multiplicar · Veladura")
        case .screenLight: StudioL10n.string("Pantalla · Luz")
        }
    }

    public var shortLabel: String {
        switch self {
        case .normal: StudioL10n.string("Normal")
        case .multiplyGlaze: StudioL10n.string("Veladura")
        case .screenLight: StudioL10n.string("Luz")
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
    public var hasMask: Bool

    public init(
        index: Int,
        id: UInt64,
        name: String,
        visible: Bool = true,
        opacity: Float = 1.0,
        locked: Bool = false,
        blendMode: LayerBlendModeChoice = .normal,
        wetStatus: WetStatus = .dry,
        hasGraphite: Bool = false,
        hasPaint: Bool = false,
        hasMask: Bool = false
    ) {
        self.index = index
        self.id = id
        self.name = name
        self.visible = visible
        self.opacity = opacity.isFinite ? min(max(opacity, 0.0), 1.0) : 1.0
        self.locked = locked
        self.blendMode = blendMode
        self.wetStatus = wetStatus
        self.hasGraphite = hasGraphite
        self.hasPaint = hasPaint
        self.hasMask = hasMask
    }

    public init?(index: Int, cValue: AvppLayerInfoC) {
        guard cValue.valid else { return nil }
        self.index = index
        self.id = cValue.id
        let decoded = decodeCUTF8(cValue.name)
        self.name = decoded.isEmpty ? StudioL10n.string("Capa \(index + 1)") : decoded
        self.visible = cValue.visible
        self.opacity = cValue.opacity.isFinite ? min(max(cValue.opacity, 0.0), 1.0) : 1.0
        self.locked = cValue.locked
        self.blendMode = LayerBlendModeChoice(rawEngineValue: cValue.blend_mode)
        self.wetStatus = WetStatus(rawEngineValue: cValue.wet_state)
        self.hasGraphite = cValue.has_graphite
        self.hasPaint = cValue.has_paint
        self.hasMask = cValue.has_mask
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
