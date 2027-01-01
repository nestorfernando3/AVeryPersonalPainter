import AppKit
import CAvppEngine
import CoreGraphics
import Foundation
import Observation
import SwiftUI

// MARK: - Studio Appearance, Handedness, Cursor & Transient Overlay Types

public enum StudioThemeChoice: UInt32, CaseIterable, Identifiable, Sendable {
    case lightStone = 0
    case darkNeutral = 1

    public var id: UInt32 { rawValue }

    public var label: String {
        switch self {
        case .lightStone: StudioL10n.string("Claro piedra")
        case .darkNeutral: StudioL10n.string("Oscuro neutro")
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
        case .rightHanded: StudioL10n.string("Diestro")
        case .leftHanded: StudioL10n.string("Zurdo")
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
        case .brushContour: StudioL10n.string("Contorno del útil")
        case .fineDot: StudioL10n.string("Punto fino")
        }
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

// MARK: - ChromeState

/// Dedicated `@MainActor @Observable` store owning studio chrome state:
/// popovers, radial menu, focus mode, toasts, telemetry HUD, theme/handedness/cursor preferences,
/// and the prioritized `Esc` overlay dismissal stack.
@MainActor
@Observable
public final class ChromeState {
    @ObservationIgnored
    private let userDefaults: UserDefaults

    @ObservationIgnored
    private var toastTask: Task<Void, Never>?

    @ObservationIgnored
    private var chromeDimRestoreTask: Task<Void, Never>?

    /// Grace window after pen-up before restoring chrome opacity so rapid sketching
    /// (2–4 strokes/s) does not re-trigger 120 Hz Liquid Glass fade animations every stroke.
    @ObservationIgnored
    public var chromeDimRestoreDelay: Duration = .milliseconds(320)

    @ObservationIgnored
    public var onThemeChanged: ((StudioThemeChoice) -> Void)?

    @ObservationIgnored
    public var onCursorStyleChanged: (() -> Void)?

    @ObservationIgnored
    public var onShowTelemetryHUDEnabled: (() -> Void)?

    @ObservationIgnored
    public var onBrushDynamicsPopoverClosed: (() -> Void)?

    @ObservationIgnored
    public var onStrokeEnded: (() -> Void)?

    @ObservationIgnored
    public var onBrushGalleryClosed: (() -> Void)?

    public var studioTheme: StudioThemeChoice {
        didSet {
            userDefaults.set(Int(studioTheme.rawValue), forKey: "avpp.studioTheme")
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
            onCursorStyleChanged?()
        }
    }

    public var showTelemetryHUD: Bool {
        didSet {
            userDefaults.set(showTelemetryHUD, forKey: "avpp.showTelemetryHUD")
            if showTelemetryHUD {
                onShowTelemetryHUDEnabled?()
            }
        }
    }

    /// The bottom strip repeats settings that the side panel and shortcuts also reach.
    public var showBottomRibbon: Bool {
        didSet { userDefaults.set(showBottomRibbon, forKey: "avpp.showBottomRibbon") }
    }

    public var isFocusMode: Bool = false
    public var isActivelyPainting: Bool = false {
        didSet {
            guard oldValue != isActivelyPainting else { return }
            if isActivelyPainting {
                chromeDimRestoreTask?.cancel()
                chromeDimRestoreTask = nil
                if !isChromeDimmedForStroke {
                    isChromeDimmedForStroke = true
                }
            } else {
                onStrokeEnded?()
                scheduleChromeDimRestore()
            }
        }
    }

    /// Debounced chrome-dimming signal driven by `isActivelyPainting`. Enters immediately on
    /// pen-down and holds through `chromeDimRestoreDelay` after pen-up so rapid sketching keeps
    /// floating glass chrome steady instead of animating opacity every stroke.
    public private(set) var isChromeDimmedForStroke: Bool = false

    public var isPaletteOpen: Bool = false
    public var isPalettePinned: Bool = false
    public var isToolDrawerExpanded: Bool = false
    public var isBrushGalleryOpen: Bool = false {
        didSet {
            if oldValue && !isBrushGalleryOpen {
                onBrushGalleryClosed?()
            }
        }
    }
    public var isShortcutsGuideOpen: Bool = false
    public var selectedGalleryCategory: ToolCategoryChoice = .watercolor

    public var isLayersPopoverOpen: Bool = false
    public var isSupportPopoverOpen: Bool = false
    public var isPreferencesPopoverOpen: Bool = false
    public var isBrushDynamicsPopoverOpen: Bool = false {
        didSet {
            if !isBrushDynamicsPopoverOpen {
                onBrushDynamicsPopoverClosed?()
            }
        }
    }
    public var isNewDocumentSheetOpen: Bool = false
    public var isExportImageSheetOpen: Bool = false
    public var isCustomPigmentPopoverOpen: Bool = false
    public var isGravityExpanded: Bool = false
    public var aboutShowsLicense: Bool = false
    public var isEditingTextField: Bool = false

    /// First-launch welcome card with a few physical-studio tips (dismissed once, reopenable from Help).
    public var isWelcomeVisible: Bool = false

    public static let welcomeSeenDefaultsKey = "avpp.hasSeenWelcome"

    public func dismissWelcome() {
        isWelcomeVisible = false
        userDefaults.set(true, forKey: Self.welcomeSeenDefaultsKey)
    }

    public func showWelcome() {
        isWelcomeVisible = true
    }

    public var radialMenu: RadialMenuState = RadialMenuState()
    public var optionDragHUD: OptionDragHUDState?
    public var toast: StudioToast?

    public init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults

        let savedTheme = userDefaults.object(forKey: "avpp.studioTheme") as? Int
        self.studioTheme = savedTheme.flatMap { StudioThemeChoice(rawValue: UInt32($0)) } ?? .lightStone

        let savedHand = userDefaults.string(forKey: "avpp.handedness")
        self.handedness = savedHand.flatMap { HandednessChoice(rawValue: $0) } ?? .rightHanded

        let savedCursor = userDefaults.string(forKey: "avpp.cursorStyle")
        self.cursorStyle = savedCursor.flatMap { CursorStyleChoice(rawValue: $0) } ?? .brushContour

        self.isWelcomeVisible = !userDefaults.bool(forKey: Self.welcomeSeenDefaultsKey)

        self.showBottomRibbon = userDefaults.object(forKey: "avpp.showBottomRibbon") as? Bool ?? true
        if userDefaults.object(forKey: "avpp.showTelemetryHUD") != nil {
            self.showTelemetryHUD = userDefaults.bool(forKey: "avpp.showTelemetryHUD")
        } else {
            self.showTelemetryHUD = false
        }
    }

    /// True while any transient popover, floating parameter panel, or welcome overlay is open over the studio.
    public var hasOpenTransientPopover: Bool {
        isLayersPopoverOpen
            || isSupportPopoverOpen
            || isPreferencesPopoverOpen
            || isCustomPigmentPopoverOpen
            || isBrushDynamicsPopoverOpen
            || isWelcomeVisible
    }

    public func performStudioAnimation(_ animation: Animation?, _ body: () -> Void) {
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            body()
        } else {
            withAnimation(animation, body)
        }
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

    public func dismissTransientPopoversForStroke() {
        if isLayersPopoverOpen { isLayersPopoverOpen = false }
        if isSupportPopoverOpen { isSupportPopoverOpen = false }
        if isPreferencesPopoverOpen { isPreferencesPopoverOpen = false }
        if isBrushDynamicsPopoverOpen { isBrushDynamicsPopoverOpen = false }
        if isCustomPigmentPopoverOpen { isCustomPigmentPopoverOpen = false }
        if isGravityExpanded { isGravityExpanded = false }
    }

    public func closeBrushDynamicsPopover() {
        guard isBrushDynamicsPopoverOpen else { return }
        performStudioAnimation(.easeOut(duration: 0.14)) {
            isBrushDynamicsPopoverOpen = false
        }
    }

    public func openPreferences() {
        if isFocusMode {
            isFocusMode = false
        }
        isPreferencesPopoverOpen = true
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

    /// `true` while the single studio palette shows its unfolded state (pigment case + mixing table).
    /// A pinned palette sitting behind the brush gallery counts as folded, so its pigments stay reachable.
    public var isPaletteUnfolded: Bool {
        isPaletteOpen && !isBrushGalleryOpen
    }

    public func togglePalette(onOpened: (() -> Void)? = nil) {
        performStudioAnimation(.snappy(duration: 0.20)) {
            if isPaletteOpen && isBrushGalleryOpen {
                isBrushGalleryOpen = false
                onOpened?()
                return
            }
            isPaletteOpen.toggle()
            if isPaletteOpen {
                isFocusMode = false
                isBrushGalleryOpen = false
                onOpened?()
            }
        }
    }

    public func toggleBrushGallery(
        selectedToolCategory: ToolCategoryChoice,
        onOpened: ((ToolCategoryChoice) -> Void)? = nil
    ) {
        performStudioAnimation(.snappy(duration: 0.22)) {
            isBrushGalleryOpen.toggle()
            if isBrushGalleryOpen {
                isFocusMode = false
                if !isPalettePinned {
                    isPaletteOpen = false
                }
                selectedGalleryCategory = selectedToolCategory
                onOpened?(selectedGalleryCategory)
            }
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
            performStudioAnimation(.snappy(duration: 0.22)) {
                isBrushGalleryOpen = false
            }
            return true
        }
        if isPaletteOpen {
            performStudioAnimation(.snappy(duration: 0.20)) {
                isPaletteOpen = false
            }
            return true
        }
        if isWelcomeVisible {
            dismissWelcome()
            return true
        }
        return false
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

    private func scheduleChromeDimRestore() {
        chromeDimRestoreTask?.cancel()
        let delay = chromeDimRestoreDelay
        chromeDimRestoreTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, !self.isActivelyPainting else { return }
            if self.isChromeDimmedForStroke {
                self.isChromeDimmedForStroke = false
            }
        }
    }

    public func cancelPendingTasks() {
        toastTask?.cancel()
        toastTask = nil
        chromeDimRestoreTask?.cancel()
        chromeDimRestoreTask = nil
    }
}
