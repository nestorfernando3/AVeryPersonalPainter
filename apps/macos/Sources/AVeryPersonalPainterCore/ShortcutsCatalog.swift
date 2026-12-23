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
        case .brushesAndStroke: StudioL10n.string("PINCELES Y TRAZO")
        case .paletteAndPhysics: StudioL10n.string("PALETA, AGUA Y FÍSICA")
        case .navigationAndCanvas: StudioL10n.string("NAVEGACIÓN Y LIENZO")
        case .layersAndFile: StudioL10n.string("CAPAS Y ARCHIVO")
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
    case printArtwork
    case importImage
    case selectRegion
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

    public static var all: [StudioShortcutEntry] {
        [
            // MARK: Brushes & Stroke
            StudioShortcutEntry(
                id: .toggleBrushGallery,
                category: .brushesAndStroke,
                displayKeys: "B",
                menuTitle: StudioL10n.string("Galería de útiles (B)"),
                guideLabel: StudioL10n.string("Abrir o cerrar la Galería de 20 útiles"),
                canvasBinding: .singleCharacter("b")
            ),
            StudioShortcutEntry(
                id: .selectFavoriteTools,
                category: .brushesAndStroke,
                displayKeys: "1 – 6",
                menuTitle: StudioL10n.string("Útiles favoritos (1–6)"),
                guideLabel: StudioL10n.string("Cambiar entre los 6 útiles favoritos"),
                canvasBinding: .favoriteDigitRange
            ),
            StudioShortcutEntry(
                id: .decreaseBrushSize,
                category: .brushesAndStroke,
                displayKeys: "[",
                menuTitle: StudioL10n.string("Reducir tamaño ([)"),
                guideLabel: StudioL10n.string("Reducir tamaño del útil"),
                canvasBinding: .singleCharacter("[")
            ),
            StudioShortcutEntry(
                id: .increaseBrushSize,
                category: .brushesAndStroke,
                displayKeys: "]",
                menuTitle: StudioL10n.string("Aumentar tamaño (])"),
                guideLabel: StudioL10n.string("Aumentar tamaño del útil"),
                canvasBinding: .singleCharacter("]")
            ),
            StudioShortcutEntry(
                id: .liveBrushSizeAndWater,
                category: .brushesAndStroke,
                displayKeys: StudioL10n.string("⌥ + Arrastrar"),
                menuTitle: StudioL10n.string("Tamaño y agua en vivo"),
                guideLabel: StudioL10n.string("Ajustar tamaño y agua / humedad en vivo")
            ),
            StudioShortcutEntry(
                id: .radialMenu,
                category: .brushesAndStroke,
                displayKeys: StudioL10n.string("Clic derecho"),
                menuTitle: StudioL10n.string("Menú radial"),
                guideLabel: StudioL10n.string("Menú radial brújula de cristal")
            ),
            StudioShortcutEntry(
                id: .pencilDoubleTap,
                category: .brushesAndStroke,
                displayKeys: StudioL10n.string("Doble toque Pencil"),
                menuTitle: StudioL10n.string("Alternar Pincel de Agua"),
                guideLabel: StudioL10n.string("Alternar entre útil activo y Pincel de Agua")
            ),
            StudioShortcutEntry(
                id: .dismissOverlay,
                category: .brushesAndStroke,
                displayKeys: "Esc",
                menuTitle: StudioL10n.string("Cerrar panel flotante (Esc)"),
                guideLabel: StudioL10n.string("Cerrar menú radial, dinámica del útil, galería o paleta"),
                canvasBinding: .escape
            ),

            // MARK: Palette, Water & Physics
            StudioShortcutEntry(
                id: .togglePalette,
                category: .paletteAndPhysics,
                displayKeys: "P",
                menuTitle: StudioL10n.string("Paleta (P)"),
                guideLabel: StudioL10n.string("Desplegar o plegar la paleta"),
                canvasBinding: .singleCharacter("p")
            ),
            StudioShortcutEntry(
                id: .rinseBrush,
                category: .paletteAndPhysics,
                displayKeys: "W",
                menuTitle: StudioL10n.string("Vaso de agua · Enjuagar útil (W)"),
                guideLabel: StudioL10n.string("Vaso de agua · enjuagar el útil (carga 0 %)"),
                canvasBinding: .singleCharacter("w")
            ),
            StudioShortcutEntry(
                id: .dryInstantly,
                category: .paletteAndPhysics,
                displayKeys: "D  /  ⌘D",
                menuTitle: StudioL10n.string("Secar capa al instante"),
                guideLabel: StudioL10n.string("Secar capa al instante (o ⌥+clic en Vaso)"),
                menuBinding: MenuKeyBinding(key: "d", modifiers: [.command]),
                canvasBinding: .singleCharacter("d")
            ),
            StudioShortcutEntry(
                id: .sampleCanvasPhysical,
                category: .paletteAndPhysics,
                displayKeys: "I  /  ⌥⌘I",
                menuTitle: StudioL10n.string("Muestreo físico del lienzo"),
                guideLabel: StudioL10n.string("Muestrear receta física del soporte"),
                menuBinding: MenuKeyBinding(key: "i", modifiers: [.command, .option]),
                canvasBinding: .singleCharacter("i")
            ),
            StudioShortcutEntry(
                id: .depositPigmentToTray,
                category: .paletteAndPhysics,
                displayKeys: StudioL10n.string("Arrastrar pastilla"),
                menuTitle: StudioL10n.string("Depositar pigmento"),
                guideLabel: StudioL10n.string("Depositar pigmento en la mesa de porcelana")
            ),
            StudioShortcutEntry(
                id: .sampleTrayWithoutDisturbing,
                category: .paletteAndPhysics,
                displayKeys: StudioL10n.string("⌥ + Clic / Clic der."),
                menuTitle: StudioL10n.string("Muestrear porcelana"),
                guideLabel: StudioL10n.string("Muestrear porcelana sin alterar charcos")
            ),
            StudioShortcutEntry(
                id: .gravitySpiritLevel,
                category: .paletteAndPhysics,
                displayKeys: StudioL10n.string("Clic en Inclinación"),
                menuTitle: StudioL10n.string("Nivel de gravedad 360°"),
                guideLabel: StudioL10n.string("Abrir nivel de inclinación / gravedad 360°")
            ),

            // MARK: Navigation & Canvas
            StudioShortcutEntry(
                id: .panCanvas,
                category: .navigationAndCanvas,
                displayKeys: StudioL10n.string("Espacio + Arrastrar"),
                menuTitle: StudioL10n.string("Desplazar el soporte"),
                guideLabel: StudioL10n.string("Desplazar el soporte (con el lienzo enfocado)"),
                canvasBinding: .spaceHold
            ),
            StudioShortcutEntry(
                id: .rotateCanvasDrag,
                category: .navigationAndCanvas,
                displayKeys: StudioL10n.string("R + Arrastrar"),
                menuTitle: StudioL10n.string("Rotar pliego"),
                guideLabel: StudioL10n.string("Rotar pliego con imán a 0°"),
                canvasBinding: .singleCharacter("r")
            ),
            StudioShortcutEntry(
                id: .rotateLeft15,
                category: .navigationAndCanvas,
                displayKeys: "⌥⌘[",
                menuTitle: StudioL10n.string("Rotar −15°"),
                guideLabel: StudioL10n.string("Rotar pliego −15°"),
                menuBinding: MenuKeyBinding(key: "[", modifiers: [.command, .option])
            ),
            StudioShortcutEntry(
                id: .rotateRight15,
                category: .navigationAndCanvas,
                displayKeys: "⌥⌘]",
                menuTitle: StudioL10n.string("Rotar +15°"),
                guideLabel: StudioL10n.string("Rotar pliego +15°"),
                menuBinding: MenuKeyBinding(key: "]", modifiers: [.command, .option])
            ),
            StudioShortcutEntry(
                id: .resetRotation,
                category: .navigationAndCanvas,
                displayKeys: "⌥⌘0",
                menuTitle: StudioL10n.string("Restablecer rotación 0°"),
                guideLabel: StudioL10n.string("Restablecer rotación del pliego a 0°"),
                menuBinding: MenuKeyBinding(key: "0", modifiers: [.command, .option])
            ),
            StudioShortcutEntry(
                id: .zoomIn,
                category: .navigationAndCanvas,
                displayKeys: "⌘=",
                menuTitle: StudioL10n.string("Acercar"),
                guideLabel: StudioL10n.string("Acercar el pliego"),
                menuBinding: MenuKeyBinding(key: "=", modifiers: [.command])
            ),
            StudioShortcutEntry(
                id: .zoomOut,
                category: .navigationAndCanvas,
                displayKeys: "⌘−",
                menuTitle: StudioL10n.string("Alejar"),
                guideLabel: StudioL10n.string("Alejar el pliego"),
                menuBinding: MenuKeyBinding(key: "-", modifiers: [.command])
            ),
            StudioShortcutEntry(
                id: .fitToWindow,
                category: .navigationAndCanvas,
                displayKeys: "0  /  ⌘0",
                menuTitle: StudioL10n.string("Ajustar a ventana"),
                guideLabel: StudioL10n.string("Ajustar pliego a la ventana"),
                menuBinding: MenuKeyBinding(key: "0", modifiers: [.command]),
                canvasBinding: .singleCharacter("0")
            ),
            StudioShortcutEntry(
                id: .actualSize,
                category: .navigationAndCanvas,
                displayKeys: "⌘1",
                menuTitle: StudioL10n.string("Tamaño real 100 %"),
                guideLabel: StudioL10n.string("Ver pliego al 100 % real"),
                menuBinding: MenuKeyBinding(key: "1", modifiers: [.command])
            ),
            StudioShortcutEntry(
                id: .toggleFlipX,
                category: .navigationAndCanvas,
                displayKeys: "F  /  ⇧⌘F",
                menuTitle: StudioL10n.string("Volteo espejo horizontal"),
                guideLabel: StudioL10n.string("Volteo espejo horizontal del lienzo"),
                menuBinding: MenuKeyBinding(key: "f", modifiers: [.command, .shift]),
                canvasBinding: .singleCharacter("f")
            ),
            StudioShortcutEntry(
                id: .referenceImagePanel,
                category: .navigationAndCanvas,
                displayKeys: "⇧⌘R",
                menuTitle: StudioL10n.string("Imagen de referencia…"),
                guideLabel: StudioL10n.string("Mostrar u ocultar imagen de referencia"),
                menuBinding: MenuKeyBinding(key: "r", modifiers: [.command, .shift])
            ),
            StudioShortcutEntry(
                id: .toggleFocusMode,
                category: .navigationAndCanvas,
                displayKeys: "⌃⌘F",
                menuTitle: StudioL10n.string("Modo enfoque"),
                guideLabel: StudioL10n.string("Alternar modo enfoque (ocultar paneles)"),
                menuBinding: MenuKeyBinding(key: "f", modifiers: [.control, .command])
            ),

            // MARK: Layers & File
            StudioShortcutEntry(
                id: .undo,
                category: .layersAndFile,
                displayKeys: "⌘Z",
                menuTitle: StudioL10n.string("Deshacer"),
                guideLabel: StudioL10n.string("Deshacer última acción"),
                menuBinding: MenuKeyBinding(key: "z", modifiers: [.command])
            ),
            StudioShortcutEntry(
                id: .redo,
                category: .layersAndFile,
                displayKeys: "⇧⌘Z",
                menuTitle: StudioL10n.string("Rehacer"),
                guideLabel: StudioL10n.string("Rehacer acción"),
                menuBinding: MenuKeyBinding(key: "z", modifiers: [.command, .shift])
            ),
            StudioShortcutEntry(
                id: .newLayer,
                category: .layersAndFile,
                displayKeys: "⇧⌘N",
                menuTitle: StudioL10n.string("Nueva capa"),
                guideLabel: StudioL10n.string("Nueva capa sobre el soporte compartido"),
                menuBinding: MenuKeyBinding(key: "n", modifiers: [.command, .shift])
            ),
            StudioShortcutEntry(
                id: .duplicateLayer,
                category: .layersAndFile,
                displayKeys: "⌘J",
                menuTitle: StudioL10n.string("Duplicar capa activa"),
                guideLabel: StudioL10n.string("Duplicar capa activa"),
                menuBinding: MenuKeyBinding(key: "j", modifiers: [.command])
            ),
            StudioShortcutEntry(
                id: .mergeLayerDown,
                category: .layersAndFile,
                displayKeys: "⌘E",
                menuTitle: StudioL10n.string("Fusionar hacia abajo"),
                guideLabel: StudioL10n.string("Fusionar capa activa hacia abajo"),
                menuBinding: MenuKeyBinding(key: "e", modifiers: [.command])
            ),
            StudioShortcutEntry(
                id: .newDocument,
                category: .layersAndFile,
                displayKeys: "⌘N",
                menuTitle: StudioL10n.string("Nuevo pliego…"),
                guideLabel: StudioL10n.string("Crear nuevo pliego…"),
                menuBinding: MenuKeyBinding(key: "n", modifiers: [.command])
            ),
            StudioShortcutEntry(
                id: .openDocument,
                category: .layersAndFile,
                displayKeys: "⌘O",
                menuTitle: StudioL10n.string("Abrir .avpp…"),
                guideLabel: StudioL10n.string("Abrir obra .avpp…"),
                menuBinding: MenuKeyBinding(key: "o", modifiers: [.command])
            ),
            StudioShortcutEntry(
                id: .saveDocument,
                category: .layersAndFile,
                displayKeys: "⌘S",
                menuTitle: StudioL10n.string("Guardar .avpp"),
                guideLabel: StudioL10n.string("Guardar obra .avpp"),
                menuBinding: MenuKeyBinding(key: "s", modifiers: [.command])
            ),
            StudioShortcutEntry(
                id: .saveDocumentAs,
                category: .layersAndFile,
                displayKeys: "⇧⌘S",
                menuTitle: StudioL10n.string("Guardar como…"),
                guideLabel: StudioL10n.string("Guardar obra como…"),
                menuBinding: MenuKeyBinding(key: "s", modifiers: [.command, .shift])
            ),
            StudioShortcutEntry(
                id: .exportImage,
                category: .layersAndFile,
                displayKeys: "⇧⌘E",
                menuTitle: StudioL10n.string("Exportar imagen…"),
                guideLabel: StudioL10n.string("Exportar imagen PNG/JPEG Display P3…"),
                menuBinding: MenuKeyBinding(key: "e", modifiers: [.command, .shift])
            ),
            StudioShortcutEntry(
                id: .printArtwork,
                category: .layersAndFile,
                displayKeys: "⌘P",
                menuTitle: StudioL10n.string("Imprimir…"),
                guideLabel: StudioL10n.string("Imprimir a tamaño real"),
                menuBinding: MenuKeyBinding(key: "p", modifiers: [.command])
            ),
            StudioShortcutEntry(
                id: .importImage,
                category: .layersAndFile,
                displayKeys: "⇧⌘I",
                menuTitle: StudioL10n.string("Importar imagen…"),
                guideLabel: StudioL10n.string("Importar imagen a una capa nueva"),
                menuBinding: MenuKeyBinding(key: "i", modifiers: [.command, .shift])
            ),
            StudioShortcutEntry(
                id: .selectRegion,
                category: .layersAndFile,
                displayKeys: "⇧⌘M",
                menuTitle: StudioL10n.string("Selección rectangular"),
                guideLabel: StudioL10n.string("Seleccionar y transformar pintura"),
                menuBinding: MenuKeyBinding(key: "m", modifiers: [.command, .shift])
            ),
            StudioShortcutEntry(
                id: .closeWindow,
                category: .layersAndFile,
                displayKeys: "⌘W",
                menuTitle: StudioL10n.string("Cerrar ventana"),
                guideLabel: StudioL10n.string("Cerrar ventana activa"),
                menuBinding: MenuKeyBinding(key: "w", modifiers: [.command])
            ),
            StudioShortcutEntry(
                id: .preferences,
                category: .layersAndFile,
                displayKeys: "⌘,",
                menuTitle: StudioL10n.string("Preferencias del estudio…"),
                guideLabel: StudioL10n.string("Abrir preferencias del estudio"),
                menuBinding: MenuKeyBinding(key: ",", modifiers: [.command])
            ),
            StudioShortcutEntry(
                id: .shortcutsGuide,
                category: .layersAndFile,
                displayKeys: "⌘/",
                menuTitle: StudioL10n.string("Guía del estudio y atajos…"),
                guideLabel: StudioL10n.string("Mostrar esta guía de atajos"),
                menuBinding: MenuKeyBinding(key: "/", modifiers: [.command])
            ),
        ]
    }

    public static func entry(for id: StudioShortcutID) -> StudioShortcutEntry {
        guard let resolved = all.first(where: { $0.id == id }) else {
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
