import Foundation
import SwiftUI

/// Logical grouping for the Studio Shortcuts Guide (`⌘/`) and documentation table.
public enum StudioShortcutCategory: String, CaseIterable, Identifiable, Sendable {
    case brushesAndStroke
    case paletteAndPhysics
    case navigationAndCanvas
    case layersAndFile

    public var id: String { rawValue }

    public var sectionTitle: String {
        switch self {
        case .brushesAndStroke: "PINCELES Y TRAZO"
        case .paletteAndPhysics: "PALETA, AGUA Y FÍSICA"
        case .navigationAndCanvas: "NAVEGACIÓN Y LIENZO"
        case .layersAndFile: "CAPAS Y ARCHIVO"
        }
    }

    public var symbolName: String {
        switch self {
        case .brushesAndStroke: "paintbrush.fill"
        case .paletteAndPhysics: "paintpalette.fill"
        case .navigationAndCanvas: "hand.draw.fill"
        case .layersAndFile: "square.3.layers.3d"
        }
    }
}

/// Stable identifier for every keyboard shortcut and studio gesture across menus, guide, and canvas.
public enum StudioShortcutID: String, CaseIterable, Hashable, Sendable {
    // Brushes & Stroke
    case toggleBrushGallery
    case selectFavoriteTools
    case decreaseBrushSize
    case increaseBrushSize
    case liveBrushSizeAndWater
    case radialMenu
    case pencilDoubleTap
    case dismissOverlay

    // Palette, Water & Physics
    case togglePalette
    case rinseBrush
    case dryInstantly
    case sampleCanvasPhysical
    case depositPigmentToTray
    case sampleTrayWithoutDisturbing
    case gravitySpiritLevel

    // Navigation & Canvas
    case panCanvas
    case rotateCanvasDrag
    case rotateLeft15
    case rotateRight15
    case resetRotation
    case zoomIn
    case zoomOut
    case fitToWindow
    case actualSize
    case toggleFlipX
    case referenceImagePanel
    case toggleFocusMode

    // Layers & File
    case undo
    case redo
    case newLayer
    case duplicateLayer
    case mergeLayerDown
    case newDocument
    case openDocument
    case saveDocument
    case saveDocumentAs
    case exportImage
    case closeWindow
    case preferences
    case shortcutsGuide
}

/// Sendable, hashable modifier mask that maps cleanly onto SwiftUI `EventModifiers`.
public struct ShortcutModifierMask: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let command = ShortcutModifierMask(rawValue: 1 << 0)
    public static let shift = ShortcutModifierMask(rawValue: 1 << 1)
    public static let option = ShortcutModifierMask(rawValue: 1 << 2)
    public static let control = ShortcutModifierMask(rawValue: 1 << 3)

    public var swiftUIModifiers: EventModifiers {
        var result: EventModifiers = []
        if contains(.command) { result.insert(.command) }
        if contains(.shift) { result.insert(.shift) }
        if contains(.option) { result.insert(.option) }
        if contains(.control) { result.insert(.control) }
        return result
    }
}

/// Command-modified menu shortcut binding used by macOS menu items (`AVeryPersonalPainterApp`).
public struct MenuKeyBinding: Equatable, Hashable, Sendable {
    public let key: String
    public let modifiers: ShortcutModifierMask

    public init(key: String, modifiers: ShortcutModifierMask) {
        self.key = key
        self.modifiers = modifiers
    }

    public var keyEquivalent: KeyEquivalent {
        KeyEquivalent(key.first ?? " ")
    }

    public var swiftUIModifiers: EventModifiers {
        modifiers.swiftUIModifiers
    }
}

/// Canvas-local key binding evaluated strictly when `CanvasNSView` is first responder
/// (never intercepted globally so `Tab` focus movement and `Space` button activation work natively).
public enum CanvasKeyBinding: Equatable, Hashable, Sendable {
    case escape
    case spaceHold
    case singleCharacter(String)
    case favoriteDigitRange
}

/// Concrete canvas keyboard action returned by `ShortcutsCatalog.canvasDispatch(...)`.
public enum CanvasShortcutDispatch: Equatable, Sendable {
    case dismissOverlay
    case panCanvasHold
    case rotateCanvasHold
    case sampleCanvasPhysical
    case toggleBrushGallery
    case togglePalette
    case selectFavoriteTool(Int)
    case dryInstantly
    case rinseBrush
    case toggleFlipX
    case fitToWindow
    case decreaseBrushSize
    case increaseBrushSize
}

/// Single authoritative definition of a shortcut or studio gesture.
public struct StudioShortcutEntry: Identifiable, Equatable, Sendable {
    public let id: StudioShortcutID
    public let category: StudioShortcutCategory
    public let displayKeys: String
    public let menuTitle: String
    public let guideLabel: String
    public let menuBinding: MenuKeyBinding?
    public let canvasBinding: CanvasKeyBinding?

    public init(
        id: StudioShortcutID,
        category: StudioShortcutCategory,
        displayKeys: String,
        menuTitle: String,
        guideLabel: String,
        menuBinding: MenuKeyBinding? = nil,
        canvasBinding: CanvasKeyBinding? = nil
    ) {
        self.id = id
        self.category = category
        self.displayKeys = displayKeys
        self.menuTitle = menuTitle
        self.guideLabel = guideLabel
        self.menuBinding = menuBinding
        self.canvasBinding = canvasBinding
    }
}

/// Single source of truth driving macOS menu shortcuts (`AVeryPersonalPainterApp`),
/// the Shortcuts Guide sheet (`ShortcutsGuideView`), canvas keyboard dispatch (`CanvasNSView`),
/// and inline shortcut hints across the studio UI.
public enum ShortcutsCatalog {
    public static let escapeKeyCode: UInt16 = 53
    public static let spaceKeyCode: UInt16 = 49
    public static let tabKeyCode: UInt16 = 48

    public static let all: [StudioShortcutEntry] = [
        // MARK: Brushes & Stroke
        StudioShortcutEntry(
            id: .toggleBrushGallery,
            category: .brushesAndStroke,
            displayKeys: "B",
            menuTitle: "Galería de útiles (B)",
            guideLabel: "Abrir o cerrar la Galería de 18 útiles",
            canvasBinding: .singleCharacter("b")
        ),
        StudioShortcutEntry(
            id: .selectFavoriteTools,
            category: .brushesAndStroke,
            displayKeys: "1 – 6",
            menuTitle: "Útiles favoritos (1–6)",
            guideLabel: "Cambiar entre los 6 útiles favoritos",
            canvasBinding: .favoriteDigitRange
        ),
        StudioShortcutEntry(
            id: .decreaseBrushSize,
            category: .brushesAndStroke,
            displayKeys: "[",
            menuTitle: "Reducir tamaño ([)",
            guideLabel: "Reducir tamaño del útil",
            canvasBinding: .singleCharacter("[")
        ),
        StudioShortcutEntry(
            id: .increaseBrushSize,
            category: .brushesAndStroke,
            displayKeys: "]",
            menuTitle: "Aumentar tamaño (])",
            guideLabel: "Aumentar tamaño del útil",
            canvasBinding: .singleCharacter("]")
        ),
        StudioShortcutEntry(
            id: .liveBrushSizeAndWater,
            category: .brushesAndStroke,
            displayKeys: "⌥ + Arrastrar",
            menuTitle: "Tamaño y agua en vivo",
            guideLabel: "Ajustar tamaño y agua / humedad en vivo"
        ),
        StudioShortcutEntry(
            id: .radialMenu,
            category: .brushesAndStroke,
            displayKeys: "Clic derecho",
            menuTitle: "Menú radial",
            guideLabel: "Menú radial brújula de cristal"
        ),
        StudioShortcutEntry(
            id: .pencilDoubleTap,
            category: .brushesAndStroke,
            displayKeys: "Doble toque Pencil",
            menuTitle: "Alternar Pincel de Agua",
            guideLabel: "Alternar entre útil activo y Pincel de Agua"
        ),
        StudioShortcutEntry(
            id: .dismissOverlay,
            category: .brushesAndStroke,
            displayKeys: "Esc",
            menuTitle: "Cerrar panel flotante (Esc)",
            guideLabel: "Cerrar menú radial, dinámica del útil, galería o paleta",
            canvasBinding: .escape
        ),

        // MARK: Palette, Water & Physics
        StudioShortcutEntry(
            id: .togglePalette,
            category: .paletteAndPhysics,
            displayKeys: "P",
            menuTitle: "Paleta física (P)",
            guideLabel: "Mostrar u ocultar la Paleta física y porcelana",
            canvasBinding: .singleCharacter("p")
        ),
        StudioShortcutEntry(
            id: .rinseBrush,
            category: .paletteAndPhysics,
            displayKeys: "W",
            menuTitle: "Vaso de agua · Enjuagar útil (W)",
            guideLabel: "Vaso de agua · enjuagar el útil (carga 0 %)",
            canvasBinding: .singleCharacter("w")
        ),
        StudioShortcutEntry(
            id: .dryInstantly,
            category: .paletteAndPhysics,
            displayKeys: "D  /  ⌘D",
            menuTitle: "Secar capa al instante",
            guideLabel: "Secar capa al instante (o ⌥+clic en Vaso)",
            menuBinding: MenuKeyBinding(key: "d", modifiers: [.command]),
            canvasBinding: .singleCharacter("d")
        ),
        StudioShortcutEntry(
            id: .sampleCanvasPhysical,
            category: .paletteAndPhysics,
            displayKeys: "I  /  ⌥⌘I",
            menuTitle: "Muestreo físico del lienzo",
            guideLabel: "Muestrear receta física del soporte",
            menuBinding: MenuKeyBinding(key: "i", modifiers: [.command, .option]),
            canvasBinding: .singleCharacter("i")
        ),
        StudioShortcutEntry(
            id: .depositPigmentToTray,
            category: .paletteAndPhysics,
            displayKeys: "Arrastrar pastilla",
            menuTitle: "Depositar pigmento",
            guideLabel: "Depositar pigmento en la mesa de porcelana"
        ),
        StudioShortcutEntry(
            id: .sampleTrayWithoutDisturbing,
            category: .paletteAndPhysics,
            displayKeys: "⌥ + Clic / Clic der.",
            menuTitle: "Muestrear porcelana",
            guideLabel: "Muestrear porcelana sin alterar charcos"
        ),
        StudioShortcutEntry(
            id: .gravitySpiritLevel,
            category: .paletteAndPhysics,
            displayKeys: "Clic en Inclinación",
            menuTitle: "Nivel de gravedad 360°",
            guideLabel: "Abrir nivel de inclinación / gravedad 360°"
        ),

        // MARK: Navigation & Canvas
        StudioShortcutEntry(
            id: .panCanvas,
            category: .navigationAndCanvas,
            displayKeys: "Espacio + Arrastrar",
            menuTitle: "Desplazar el soporte",
            guideLabel: "Desplazar el soporte (con el lienzo enfocado)",
            canvasBinding: .spaceHold
        ),
        StudioShortcutEntry(
            id: .rotateCanvasDrag,
            category: .navigationAndCanvas,
            displayKeys: "R + Arrastrar",
            menuTitle: "Rotar pliego",
            guideLabel: "Rotar pliego con imán a 0°",
            canvasBinding: .singleCharacter("r")
        ),
        StudioShortcutEntry(
            id: .rotateLeft15,
            category: .navigationAndCanvas,
            displayKeys: "⌥⌘[",
            menuTitle: "Rotar −15°",
            guideLabel: "Rotar pliego −15°",
            menuBinding: MenuKeyBinding(key: "[", modifiers: [.command, .option])
        ),
        StudioShortcutEntry(
            id: .rotateRight15,
            category: .navigationAndCanvas,
            displayKeys: "⌥⌘]",
            menuTitle: "Rotar +15°",
            guideLabel: "Rotar pliego +15°",
            menuBinding: MenuKeyBinding(key: "]", modifiers: [.command, .option])
        ),
        StudioShortcutEntry(
            id: .resetRotation,
            category: .navigationAndCanvas,
            displayKeys: "⌥⌘0",
            menuTitle: "Restablecer rotación 0°",
            guideLabel: "Restablecer rotación del pliego a 0°",
            menuBinding: MenuKeyBinding(key: "0", modifiers: [.command, .option])
        ),
        StudioShortcutEntry(
            id: .zoomIn,
            category: .navigationAndCanvas,
            displayKeys: "⌘=",
            menuTitle: "Acercar",
            guideLabel: "Acercar el pliego",
            menuBinding: MenuKeyBinding(key: "=", modifiers: [.command])
        ),
        StudioShortcutEntry(
            id: .zoomOut,
            category: .navigationAndCanvas,
            displayKeys: "⌘−",
            menuTitle: "Alejar",
            guideLabel: "Alejar el pliego",
            menuBinding: MenuKeyBinding(key: "-", modifiers: [.command])
        ),
        StudioShortcutEntry(
            id: .fitToWindow,
            category: .navigationAndCanvas,
            displayKeys: "0  /  ⌘0",
            menuTitle: "Ajustar a ventana",
            guideLabel: "Ajustar pliego a la ventana",
            menuBinding: MenuKeyBinding(key: "0", modifiers: [.command]),
            canvasBinding: .singleCharacter("0")
        ),
        StudioShortcutEntry(
            id: .actualSize,
            category: .navigationAndCanvas,
            displayKeys: "⌘1",
            menuTitle: "Tamaño real 100 %",
            guideLabel: "Ver pliego al 100 % real",
            menuBinding: MenuKeyBinding(key: "1", modifiers: [.command])
        ),
        StudioShortcutEntry(
            id: .toggleFlipX,
            category: .navigationAndCanvas,
            displayKeys: "F  /  ⇧⌘F",
            menuTitle: "Volteo espejo horizontal",
            guideLabel: "Volteo espejo horizontal del lienzo",
            menuBinding: MenuKeyBinding(key: "f", modifiers: [.command, .shift]),
            canvasBinding: .singleCharacter("f")
        ),
        StudioShortcutEntry(
            id: .referenceImagePanel,
            category: .navigationAndCanvas,
            displayKeys: "⇧⌘R",
            menuTitle: "Imagen de referencia…",
            guideLabel: "Mostrar u ocultar imagen de referencia",
            menuBinding: MenuKeyBinding(key: "r", modifiers: [.command, .shift])
        ),
        StudioShortcutEntry(
            id: .toggleFocusMode,
            category: .navigationAndCanvas,
            displayKeys: "⌃⌘F",
            menuTitle: "Modo enfoque",
            guideLabel: "Alternar modo enfoque (ocultar paneles)",
            menuBinding: MenuKeyBinding(key: "f", modifiers: [.control, .command])
        ),

        // MARK: Layers & File
        StudioShortcutEntry(
            id: .undo,
            category: .layersAndFile,
            displayKeys: "⌘Z",
            menuTitle: "Deshacer",
            guideLabel: "Deshacer última acción",
            menuBinding: MenuKeyBinding(key: "z", modifiers: [.command])
        ),
        StudioShortcutEntry(
            id: .redo,
            category: .layersAndFile,
            displayKeys: "⇧⌘Z",
            menuTitle: "Rehacer",
            guideLabel: "Rehacer acción",
            menuBinding: MenuKeyBinding(key: "z", modifiers: [.command, .shift])
        ),
        StudioShortcutEntry(
            id: .newLayer,
            category: .layersAndFile,
            displayKeys: "⇧⌘N",
            menuTitle: "Nueva capa",
            guideLabel: "Nueva capa sobre el soporte compartido",
            menuBinding: MenuKeyBinding(key: "n", modifiers: [.command, .shift])
        ),
        StudioShortcutEntry(
            id: .duplicateLayer,
            category: .layersAndFile,
            displayKeys: "⌘J",
            menuTitle: "Duplicar capa activa",
            guideLabel: "Duplicar capa activa",
            menuBinding: MenuKeyBinding(key: "j", modifiers: [.command])
        ),
        StudioShortcutEntry(
            id: .mergeLayerDown,
            category: .layersAndFile,
            displayKeys: "⌘E",
            menuTitle: "Fusionar hacia abajo",
            guideLabel: "Fusionar capa activa hacia abajo",
            menuBinding: MenuKeyBinding(key: "e", modifiers: [.command])
        ),
        StudioShortcutEntry(
            id: .newDocument,
            category: .layersAndFile,
            displayKeys: "⌘N",
            menuTitle: "Nuevo pliego…",
            guideLabel: "Crear nuevo pliego…",
            menuBinding: MenuKeyBinding(key: "n", modifiers: [.command])
        ),
        StudioShortcutEntry(
            id: .openDocument,
            category: .layersAndFile,
            displayKeys: "⌘O",
            menuTitle: "Abrir .avpp…",
            guideLabel: "Abrir obra .avpp…",
            menuBinding: MenuKeyBinding(key: "o", modifiers: [.command])
        ),
        StudioShortcutEntry(
            id: .saveDocument,
            category: .layersAndFile,
            displayKeys: "⌘S",
            menuTitle: "Guardar .avpp",
            guideLabel: "Guardar obra .avpp",
            menuBinding: MenuKeyBinding(key: "s", modifiers: [.command])
        ),
        StudioShortcutEntry(
            id: .saveDocumentAs,
            category: .layersAndFile,
            displayKeys: "⇧⌘S",
            menuTitle: "Guardar como…",
            guideLabel: "Guardar obra como…",
            menuBinding: MenuKeyBinding(key: "s", modifiers: [.command, .shift])
        ),
        StudioShortcutEntry(
            id: .exportImage,
            category: .layersAndFile,
            displayKeys: "⇧⌘E",
            menuTitle: "Exportar imagen…",
            guideLabel: "Exportar imagen PNG/JPEG Display P3…",
            menuBinding: MenuKeyBinding(key: "e", modifiers: [.command, .shift])
        ),
        StudioShortcutEntry(
            id: .closeWindow,
            category: .layersAndFile,
            displayKeys: "⌘W",
            menuTitle: "Cerrar ventana",
            guideLabel: "Cerrar ventana activa",
            menuBinding: MenuKeyBinding(key: "w", modifiers: [.command])
        ),
        StudioShortcutEntry(
            id: .preferences,
            category: .layersAndFile,
            displayKeys: "⌘,",
            menuTitle: "Preferencias del estudio…",
            guideLabel: "Abrir preferencias del estudio",
            menuBinding: MenuKeyBinding(key: ",", modifiers: [.command])
        ),
        StudioShortcutEntry(
            id: .shortcutsGuide,
            category: .layersAndFile,
            displayKeys: "⌘/",
            menuTitle: "Guía del estudio y atajos…",
            guideLabel: "Mostrar esta guía de atajos",
            menuBinding: MenuKeyBinding(key: "/", modifiers: [.command])
        ),
    ]

    private static let entriesByID: [StudioShortcutID: StudioShortcutEntry] = Dictionary(
        uniqueKeysWithValues: all.map { ($0.id, $0) }
    )

    public static func entry(for id: StudioShortcutID) -> StudioShortcutEntry {
        guard let resolved = entriesByID[id] else {
            preconditionFailure("Missing ShortcutsCatalog entry for \(id.rawValue)")
        }
        return resolved
    }

    public static func entries(in category: StudioShortcutCategory) -> [StudioShortcutEntry] {
        all.filter { $0.category == category }
    }

    /// Resolves a canvas-focused `keyDown` event into a `CanvasShortcutDispatch`.
    /// Deliberately never consumes `Tab` (`keyCode == 48`) so system Full Keyboard Access focus navigation works cleanly.
    public static func canvasDispatch(
        forKeyCode keyCode: UInt16,
        charactersIgnoringModifiers: String?,
        hasModifierKeys: Bool
    ) -> CanvasShortcutDispatch? {
        guard !hasModifierKeys else { return nil }
        if keyCode == tabKeyCode {
            return nil
        }
        if keyCode == escapeKeyCode {
            return .dismissOverlay
        }
        if keyCode == spaceKeyCode {
            return .panCanvasHold
        }

        guard let lowered = charactersIgnoringModifiers?.lowercased(), lowered.count == 1 else {
            return nil
        }

        if let digit = Int(lowered), (1...6).contains(digit) {
            return .selectFavoriteTool(digit)
        }

        for entry in all {
            guard case .singleCharacter(let key) = entry.canvasBinding, key == lowered else {
                continue
            }
            switch entry.id {
            case .rotateCanvasDrag: return .rotateCanvasHold
            case .sampleCanvasPhysical: return .sampleCanvasPhysical
            case .toggleBrushGallery: return .toggleBrushGallery
            case .togglePalette: return .togglePalette
            case .dryInstantly: return .dryInstantly
            case .rinseBrush: return .rinseBrush
            case .toggleFlipX: return .toggleFlipX
            case .fitToWindow: return .fitToWindow
            case .decreaseBrushSize: return .decreaseBrushSize
            case .increaseBrushSize: return .increaseBrushSize
            default: return nil
            }
        }
        return nil
    }

    /// Resolves a canvas-focused `keyUp` event for spring-loaded hold actions (`Space`, `R`, `I`).
    public static func canvasReleaseDispatch(
        forKeyCode keyCode: UInt16,
        charactersIgnoringModifiers: String?
    ) -> CanvasShortcutDispatch? {
        if keyCode == spaceKeyCode {
            return .panCanvasHold
        }
        guard let lowered = charactersIgnoringModifiers?.lowercased(), lowered.count == 1 else {
            return nil
        }
        if lowered == "r" {
            return .rotateCanvasHold
        }
        if lowered == "i" {
            return .sampleCanvasPhysical
        }
        return nil
    }
}

public extension View {
    /// Applies the command-modified keyboard shortcut defined in `ShortcutsCatalog` for `id`.
    @ViewBuilder
    func studioKeyboardShortcut(_ id: StudioShortcutID) -> some View {
        if let binding = ShortcutsCatalog.entry(for: id).menuBinding {
            self.keyboardShortcut(binding.keyEquivalent, modifiers: binding.swiftUIModifiers)
        } else {
            self
        }
    }
}
