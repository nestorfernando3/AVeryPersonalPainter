import Foundation

/// A tool with the settings the painter saved under a name.
public struct CustomBrush: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var toolCode: UInt32
    public var settings: ToolMemory

    /// `nil` when the brush was saved by a version with tools this one does not know.
    public var tool: ToolChoice? { ToolChoice(rawValue: toolCode) }
}

extension BrushSettingsStore {
    public static let maxCustomBrushes = 60
    static let customBrushesDefaultsKey = "avpp.customBrushes"

    static func loadCustomBrushes(from defaults: UserDefaults) -> [CustomBrush] {
        guard let data = defaults.data(forKey: customBrushesDefaultsKey),
              let stored = try? JSONDecoder().decode([CustomBrush].self, from: data) else { return [] }
        return stored
    }

    /// Save the tool in hand with its size, water, load and dynamics. An existing name is replaced.
    @discardableResult
    public func saveCurrentBrush(named rawName: String) -> CustomBrush? {
        let name = String(rawName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(60))
        guard !name.isEmpty else { return nil }
        let existing = customBrushes.firstIndex { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
        guard existing != nil || customBrushes.count < Self.maxCustomBrushes else {
            onToast?(StudioL10n.string("Ya hay \(Self.maxCustomBrushes) pinceles guardados"), nil)
            return nil
        }
        let brush = CustomBrush(
            id: existing.map { customBrushes[$0].id } ?? UUID(),
            name: name,
            toolCode: selectedTool.rawValue,
            settings: ToolMemory(size: brushSize, water: brushWater, load: brushLoad, dynamics: brushDynamics)
        )
        if let existing {
            customBrushes[existing] = brush
        } else {
            customBrushes.append(brush)
        }
        onToast?(StudioL10n.string("Pincel guardado"), name)
        return brush
    }

    public func applyCustomBrush(_ brush: CustomBrush) {
        guard let tool = brush.tool else {
            onToast?(StudioL10n.string("Este pincel necesita una versión más reciente"), brush.name)
            return
        }
        selectTool(tool)
        brushSize = brush.settings.size
        brushWater = brush.settings.water
        brushLoad = brush.settings.load
        brushDynamics = brush.settings.dynamics
        onToast?(brush.name, tool.name)
    }

    public func deleteCustomBrush(id: UUID) {
        customBrushes.removeAll { $0.id == id }
    }
}
