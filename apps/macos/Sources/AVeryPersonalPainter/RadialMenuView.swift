import AVeryPersonalPainterCore
import AppKit
import SwiftUI

// MARK: - Radial Menu Model & Geometry Shapes

struct RadialMenuItem: Identifiable {
    let id: Int
    let title: String
    let hintBadge: String
    let iconKind: IconKind
    let isHighlighted: Bool
    let isDisabled: Bool
    let action: @MainActor () -> Void

    enum IconKind {
        case toolGlyph(ToolChoice)
        case aquaDock(AquaDockIconKind)
        case sfSymbol(String, activeSymbol: String? = nil)
        case dryWind(WetStatus)
    }
}

/// Precision 45° annular pie wedge centered on sector `sectorIndex` (`0 = N/-90°` clockwise in 45° steps).
/// Supports crisp angular separation and softly rounded liquid-crystal corners.
private struct RadialSectorWedgeShape: InsettableShape {
    let sectorIndex: Int
    let innerRadius: CGFloat
    let outerRadius: CGFloat
    var angularGapRadians: Double = 0.022
    var cornerRadius: CGFloat = 7.0
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> Self {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    func path(in rect: CGRect) -> Path {
        let rO = outerRadius - insetAmount
        let rI = innerRadius + insetAmount
        guard rO > rI + 2 else { return Path() }

        let center = CGPoint(x: rect.midX, y: rect.midY)
        let midAngle = RadialMenuState.angleRadians(forSector: sectorIndex)
        let halfSpan = (Double.pi / Double(RadialMenuState.sectorCount)) - angularGapRadians
        guard halfSpan > 0.02 else { return Path() }

        let a0 = midAngle - halfSpan
        let a1 = midAngle + halfSpan

        func point(radius: CGFloat, angle: Double) -> CGPoint {
            CGPoint(
                x: center.x + radius * CGFloat(cos(angle)),
                y: center.y + radius * CGFloat(sin(angle))
            )
        }

        let cr = min(max(cornerRadius - insetAmount * 0.5, 0), (rO - rI) * 0.35)
        let dAO = min(Double(cr / max(rO, 1)), halfSpan * 0.42)
        let dAI = min(Double(cr / max(rI, 1)), halfSpan * 0.42)

        var path = Path()
        if cr < 0.5 {
            path.move(to: point(radius: rI, angle: a0))
            path.addLine(to: point(radius: rO, angle: a0))
            path.addArc(
                center: center,
                radius: rO,
                startAngle: .radians(a0),
                endAngle: .radians(a1),
                clockwise: false
            )
            path.addLine(to: point(radius: rI, angle: a1))
            path.addArc(
                center: center,
                radius: rI,
                startAngle: .radians(a1),
                endAngle: .radians(a0),
                clockwise: true
            )
            path.closeSubpath()
            return path
        }

        // Start along start radial edge just below outer corner
        path.move(to: point(radius: rO - cr, angle: a0))
        // Outer-start rounded corner
        path.addQuadCurve(
            to: point(radius: rO, angle: a0 + dAO),
            control: point(radius: rO, angle: a0)
        )
        // Outer arc
        path.addArc(
            center: center,
            radius: rO,
            startAngle: .radians(a0 + dAO),
            endAngle: .radians(a1 - dAO),
            clockwise: false
        )
        // Outer-end rounded corner
        path.addQuadCurve(
            to: point(radius: rO - cr, angle: a1),
            control: point(radius: rO, angle: a1)
        )
        // End radial edge inward
        path.addLine(to: point(radius: rI + cr, angle: a1))
        // Inner-end rounded corner
        path.addQuadCurve(
            to: point(radius: rI, angle: a1 - dAI),
            control: point(radius: rI, angle: a1)
        )
        // Inner arc returning to start
        path.addArc(
            center: center,
            radius: rI,
            startAngle: .radians(a1 - dAI),
            endAngle: .radians(a0 + dAI),
            clockwise: true
        )
        // Inner-start rounded corner
        path.addQuadCurve(
            to: point(radius: rI + cr, angle: a0),
            control: point(radius: rI, angle: a0)
        )
        path.closeSubpath()
        return path
    }
}

/// Delicate 42° directional compass arc gliding around the center pigment well toward the hovered sector.
private struct RadialCompassArcShape: Shape {
    var centerAngleRadians: Double
    let arcHalfSpanRadians: Double = 0.36

    var animatableData: Double {
        get { centerAngleRadians }
        set { centerAngleRadians = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let radius = min(rect.width, rect.height) * 0.5
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        path.addArc(
            center: center,
            radius: radius,
            startAngle: .radians(centerAngleRadians - arcHalfSpanRadians),
            endAngle: .radians(centerAngleRadians + arcHalfSpanRadians),
            clockwise: false
        )
        return path
    }
}

/// Immediate-press AppKit backdrop that dismisses on ANY left-click, drag start, right-click, or
/// stylus barrel press outside the crystal wheel — eliminating SwiftUI `.onTapGesture` drift/swallow bugs.
private struct RadialDismissBackdropView: NSViewRepresentable {
    let onDismiss: @MainActor () -> Void

    final class BackdropNSView: NSView {
        var onDismiss: (@MainActor () -> Void)?

        override var acceptsFirstResponder: Bool { false }

        override func mouseDown(with event: NSEvent) {
            onDismiss?()
        }

        override func rightMouseDown(with event: NSEvent) {
            onDismiss?()
        }

        override func otherMouseDown(with event: NSEvent) {
            onDismiss?()
        }
    }

    func makeNSView(context: Context) -> BackdropNSView {
        let view = BackdropNSView(frame: .zero)
        view.onDismiss = onDismiss
        return view
    }

    func updateNSView(_ nsView: BackdropNSView, context: Context) {
        nsView.onDismiss = onDismiss
    }
}

// MARK: - AQUA • Atelier Crystal Compass Radial Quick Menu

/// Unified sculpted Liquid Glass 8-sector (45°) muscle-memory compass wheel triggered by stylus
/// barrel / secondary click:
/// 0 (N, -90°): Deshacer · 1 (NE, -45°): Útil reciente 1 · 2 (E, 0°): Vaso / Agua limpia ·
/// 3 (SE, +45°): Útil reciente 2 · 4 (S, +90°): Secar · 5 (SW, +135°): Útil reciente 3 ·
/// 6 (W, 180°): Paleta física · 7 (NW, -135°): Dinámica del útil.
struct RadialMenuView: View {
    let model: StudioModel
    let center: CGPoint
    let containerSize: CGSize

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    private var _isCenterHubHovered = SwiftUI.State<Bool>(initialValue: false)
    private var _compassAngleRadians = SwiftUI.State<Double>(initialValue: -Double.pi * 0.5)
    private var _hasActiveCompassAngle = SwiftUI.State<Bool>(initialValue: false)

    private var isCenterHubHovered: Bool {
        get { _isCenterHubHovered.wrappedValue }
        nonmutating set { _isCenterHubHovered.wrappedValue = newValue }
    }

    private var compassAngleRadians: Double {
        get { _compassAngleRadians.wrappedValue }
        nonmutating set { _compassAngleRadians.wrappedValue = newValue }
    }

    private var hasActiveCompassAngle: Bool {
        get { _hasActiveCompassAngle.wrappedValue }
        nonmutating set { _hasActiveCompassAngle.wrappedValue = newValue }
    }

    init(model: StudioModel, center: CGPoint, containerSize: CGSize) {
        self.model = model
        self.center = center
        self.containerSize = containerSize
    }

    private static let wheelDiameter: CGFloat = 276
    private static let wheelRadius: CGFloat = wheelDiameter * 0.5 // 138 pt (< 142 pt edge pad)
    private static let hubDiameter: CGFloat = 74
    private static let hubRadius: CGFloat = hubDiameter * 0.5     // 37 pt
    private static let sectorInnerRadius: CGFloat = 41
    private static let sectorOuterRadius: CGFloat = 134
    private static let itemOrbitRadius: CGFloat = 89

    private var increaseContrast: Bool {
        colorSchemeContrast == .increased
    }

    /// Uses the single clamped origin stored by `model.openRadialMenu(at:in:)` (idempotent guard).
    private var resolvedOrigin: CGPoint {
        RadialMenuState.clampedCenter(
            for: center,
            in: containerSize,
            outerRadius: RadialMenuState.defaultRingRadius,
            margin: RadialMenuState.defaultEdgeMargin
        )
    }

    private var items: [RadialMenuItem] {
        let recents = model.radialRecentTools
        let tool1 = recents[0]
        let tool2 = recents[1]
        let tool3 = recents[2]

        return [
            // 0 (N, -90°): Deshacer
            RadialMenuItem(
                id: 0,
                title: StudioL10n.string("Deshacer"),
                hintBadge: "⌘Z",
                iconKind: .sfSymbol("arrow.uturn.backward"),
                isHighlighted: false,
                isDisabled: !model.canUndo,
                action: { model.undo() }
            ),
            // 1 (NE, -45°): Recent tool #1 (strictly distinct from active tool)
            RadialMenuItem(
                id: 1,
                title: tool1.compactChipLabel,
                hintBadge: tool1.category.shortLabel,
                iconKind: .toolGlyph(tool1),
                isHighlighted: false,
                isDisabled: false,
                action: { model.selectTool(tool1) }
            ),
            // 2 (E, 0°): Vaso / Agua limpia
            RadialMenuItem(
                id: 2,
                title: StudioL10n.string("Vaso"),
                hintBadge: "W",
                iconKind: .aquaDock(.waterTumbler),
                isHighlighted: false,
                isDisabled: false,
                action: { model.rinseBrush() }
            ),
            // 3 (SE, +45°): Recent tool #2 (strictly distinct from active tool)
            RadialMenuItem(
                id: 3,
                title: tool2.compactChipLabel,
                hintBadge: tool2.category.shortLabel,
                iconKind: .toolGlyph(tool2),
                isHighlighted: false,
                isDisabled: false,
                action: { model.selectTool(tool2) }
            ),
            // 4 (S, +90°): Secar al instante
            RadialMenuItem(
                id: 4,
                title: StudioL10n.string("Secar"),
                hintBadge: "D",
                iconKind: .dryWind(model.wetStatus),
                isHighlighted: model.wetStatus != .dry,
                isDisabled: false,
                action: { model.dryInstantly() }
            ),
            // 5 (SW, +135°): Recent tool #3 (strictly distinct from active tool)
            RadialMenuItem(
                id: 5,
                title: tool3.compactChipLabel,
                hintBadge: tool3.category.shortLabel,
                iconKind: .toolGlyph(tool3),
                isHighlighted: false,
                isDisabled: false,
                action: { model.selectTool(tool3) }
            ),
            // 6 (W, 180°): Paleta física
            RadialMenuItem(
                id: 6,
                title: StudioL10n.string("Paleta"),
                hintBadge: "P",
                iconKind: .sfSymbol("paintpalette", activeSymbol: "paintpalette.fill"),
                isHighlighted: model.isPaletteOpen,
                isDisabled: false,
                action: { model.togglePalette() }
            ),
            // 7 (NW, -135°): Dinámica del útil
            RadialMenuItem(
                id: 7,
                title: StudioL10n.string("Dinámica"),
                hintBadge: StudioL10n.string("Útil"),
                iconKind: .aquaDock(.dynamicsSliders),
                isHighlighted: model.isBrushDynamicsPopoverOpen,
                isDisabled: false,
                action: {
                    Self.toggleBrushDynamics(model: model)
                }
            ),
        ]
    }

    var body: some View {
        let origin = resolvedOrigin
        let menuItems = items
        let hoveredItem = model.radialMenu.hoveredIndex.flatMap { idx in
            menuItems.indices.contains(idx) && !menuItems[idx].isDisabled ? menuItems[idx] : nil
        }

        ZStack {
            // Immediate-press outside dismiss backdrop (left click, drag start, right click)
            RadialDismissBackdropView {
                dismiss()
            }
            .ignoresSafeArea()

            // Unified Sculpted AQUA • Atelier Crystal Compass Wheel (single Liquid Glass surface)
            crystalCompassWheel(menuItems: menuItems, hoveredItem: hoveredItem)
                .frame(width: Self.wheelDiameter, height: Self.wheelDiameter)
                .contentShape(Circle())
                .onContinuousHover(coordinateSpace: .local) { phase in
                    handleWheelHover(phase, menuItems: menuItems)
                }
                .position(origin)
        }
        .onChange(of: hoveredItem?.id) { _, nextSector in
            guard let nextSector else {
                hasActiveCompassAngle = false
                return
            }
            let target = RadialMenuState.angleRadians(forSector: nextSector)
            if !hasActiveCompassAngle || reduceMotion {
                compassAngleRadians = target
                hasActiveCompassAngle = true
            } else {
                let delta = atan2(sin(target - compassAngleRadians), cos(target - compassAngleRadians))
                withAnimation(.easeOut(duration: 0.11)) {
                    compassAngleRadians += delta
                }
            }
        }
        .transition(reduceMotion ? .opacity : .scale(scale: 0.92).combined(with: .opacity))
    }

    // MARK: - Unified Crystal Compass Wheel

    private func crystalCompassWheel(
        menuItems: [RadialMenuItem],
        hoveredItem: RadialMenuItem?
    ) -> some View {
        ZStack {
            // 1. Calibrated translucent studio frost veil so busy watercolor washes stay readable
            wheelFrostVeil
                .allowsHitTesting(false)

            // 2. Whisper-thin 8-sector radial crystal hairline spokes
            radialHairlineSpokes
                .allowsHitTesting(false)

            // 3. Interactive 45° annular sector wedges (pixel-exact hover & click geometry)
            ForEach(menuItems) { item in
                sectorButton(for: item)
            }

            // 4. Upper curved skylight specular glaze across the crystal wheel
            wheelSkylightSheen
                .allowsHitTesting(false)

            // 5. Recessed center Display P3 active-pigment medallion & rotating compass arc
            centerPigmentMedallion(hoveredItem: hoveredItem)
        }
        .frame(width: Self.wheelDiameter, height: Self.wheelDiameter)
        .liquidGlassCircle(tone: .regular, interactive: false, shadowRadius: 24, shadowY: 10)
        .shadow(
            color: LiquidGlassTokens.shadowColor(for: colorScheme, strength: 0.95),
            radius: 24,
            y: 10
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.22 : 0.06),
            radius: 5,
            y: 2
        )
    }

    private var wheelFrostVeil: some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: reduceTransparency
                        ? [
                            LiquidGlassTokens.fallbackSurfaceWash(for: colorScheme, reduceTransparency: true),
                            LiquidGlassTokens.fallbackSurfaceWash(for: colorScheme, reduceTransparency: true),
                        ]
                        : (colorScheme == .dark
                            ? [
                                Color(.displayP3, red: 0.115, green: 0.122, blue: 0.136, opacity: 0.56),
                                Color(.displayP3, red: 0.085, green: 0.090, blue: 0.102, opacity: 0.46),
                            ]
                            : [
                                Color(.displayP3, red: 0.990, green: 0.992, blue: 0.996, opacity: 0.62),
                                Color(.displayP3, red: 0.958, green: 0.964, blue: 0.972, opacity: 0.46),
                            ]),
                    center: .center,
                    startRadius: Self.hubRadius,
                    endRadius: Self.wheelRadius
                )
            )
    }

    private var wheelSkylightSheen: some View {
        Circle()
            .inset(by: 1.5)
            .fill(
                LinearGradient(
                    colors: colorScheme == .dark
                        ? [
                            Color.white.opacity(0.14),
                            Color.white.opacity(0.03),
                            Color.clear,
                        ]
                        : [
                            Color.white.opacity(0.62),
                            Color.white.opacity(0.14),
                            Color.clear,
                        ],
                    startPoint: .top,
                    endPoint: UnitPoint(x: 0.5, y: 0.40)
                )
            )
    }

    private var radialHairlineSpokes: some View {
        let spokeColor = colorScheme == .dark
            ? Color.white.opacity(increaseContrast ? 0.22 : 0.12)
            : Color(.displayP3, red: 0.22, green: 0.34, blue: 0.46, opacity: increaseContrast ? 0.20 : 0.10)

        return Canvas { ctx, size in
            let c = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
            let rStart = Self.sectorInnerRadius + 2
            let rEnd = Self.sectorOuterRadius - 3
            let halfStep = Double.pi / Double(RadialMenuState.sectorCount)

            for i in 0..<RadialMenuState.sectorCount {
                let angle = RadialMenuState.angleRadians(forSector: i) + halfStep
                let cosA = CGFloat(cos(angle))
                let sinA = CGFloat(sin(angle))
                let p0 = CGPoint(x: c.x + cosA * rStart, y: c.y + sinA * rStart)
                let p1 = CGPoint(x: c.x + cosA * rEnd, y: c.y + sinA * rEnd)

                var spoke = Path()
                spoke.move(to: p0)
                spoke.addLine(to: p1)
                ctx.stroke(
                    spoke,
                    with: .linearGradient(
                        Gradient(colors: [
                            spokeColor.opacity(0.0),
                            spokeColor,
                            spokeColor,
                            spokeColor.opacity(0.0),
                        ]),
                        startPoint: p0,
                        endPoint: p1
                    ),
                    lineWidth: 0.75
                )
            }
        }
    }

    // MARK: - Sector Wedge Button

    private func sectorButton(for item: RadialMenuItem) -> some View {
        let isHovered = !item.isDisabled && model.radialMenu.hoveredIndex == item.id
        let isEmphasized = isHovered || item.isHighlighted
        let angle = RadialMenuState.angleRadians(forSector: item.id)
        let dx = CGFloat(cos(angle)) * Self.itemOrbitRadius
        let dy = CGFloat(sin(angle)) * Self.itemOrbitRadius
        let hitShape = RadialSectorWedgeShape(
            sectorIndex: item.id,
            innerRadius: Self.hubRadius - 1,
            outerRadius: Self.wheelRadius,
            angularGapRadians: 0,
            cornerRadius: 0
        )
        let visualWedge = RadialSectorWedgeShape(
            sectorIndex: item.id,
            innerRadius: Self.sectorInnerRadius,
            outerRadius: Self.sectorOuterRadius,
            angularGapRadians: 0.022,
            cornerRadius: 7.5
        )
        let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme)

        return Button {
            guard !item.isDisabled else { return }
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .default)
            item.action()
            dismiss()
        } label: {
            ZStack {
                // Luminous AQUA cerulean refractive wedge glow on hover or active toggle
                if isHovered {
                    visualWedge
                        .fill(
                            RadialGradient(
                                colors: colorScheme == .dark
                                    ? [
                                        LiquidGlassTokens.aquaCeruleanLight.opacity(0.36),
                                        LiquidGlassTokens.aquaCeruleanDeep.opacity(0.24),
                                    ]
                                    : [
                                        LiquidGlassTokens.aquaCeruleanLight.opacity(0.42),
                                        LiquidGlassTokens.aquaCeruleanDeep.opacity(0.18),
                                    ],
                                center: .center,
                                startRadius: Self.sectorInnerRadius,
                                endRadius: Self.sectorOuterRadius
                            )
                        )
                        .overlay(
                            visualWedge
                                .strokeBorder(
                                    LinearGradient(
                                        colors: colorScheme == .dark
                                            ? [
                                                Color.white.opacity(0.46),
                                                LiquidGlassTokens.aquaCeruleanLight.opacity(0.55),
                                            ]
                                            : [
                                                Color.white.opacity(0.92),
                                                LiquidGlassTokens.aquaCeruleanDeep.opacity(0.42),
                                            ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 0.95
                                )
                        )
                } else if item.isHighlighted && !item.isDisabled {
                    visualWedge
                        .fill(
                            LiquidGlassTokens.aquaCeruleanDeep.opacity(colorScheme == .dark ? 0.16 : 0.095)
                        )
                        .overlay(
                            visualWedge
                                .strokeBorder(
                                    accentFg.opacity(colorScheme == .dark ? 0.34 : 0.24),
                                    lineWidth: 0.75
                                )
                        )
                }

                // Active-state outer indicator dot (for toggled panels like Paleta / Dinámica / wet Secar)
                if item.isHighlighted && !item.isDisabled {
                    let dotR = Self.sectorOuterRadius - 8.5
                    Circle()
                        .fill(accentFg)
                        .frame(width: 4.5, height: 4.5)
                        .shadow(color: accentFg.opacity(0.55), radius: 2.5)
                        .offset(
                            x: CGFloat(cos(angle)) * dotR,
                            y: CGFloat(sin(angle)) * dotR
                        )
                }

                // Airy 2-element Icon + Label anchored cleanly at the sector optical center
                VStack(spacing: 3.5) {
                    sectorIcon(for: item, isEmphasized: isEmphasized)
                        .frame(width: 22, height: 22)

                    Text(item.title)
                        .font(isEmphasized ? LiquidGlassTokens.Typography.captionSemibold : LiquidGlassTokens.Typography.captionMedium)
                        .tracking(-0.1)
                        .foregroundStyle(labelColor(isDisabled: item.isDisabled, isEmphasized: isEmphasized))
                        .lineLimit(1)
                        .minimumScaleFactor(0.86)
                }
                .frame(width: 66)
                .scaleEffect(isHovered && !reduceMotion ? 1.06 : 1.0)
                .offset(x: dx, y: dy)
            }
            .frame(width: Self.wheelDiameter, height: Self.wheelDiameter)
            .contentShape(hitShape)
            .animation(
                reduceMotion ? nil : .easeOut(duration: 0.09),
                value: isHovered
            )
        }
        .buttonStyle(.plain)
        .contentShape(hitShape)
        .disabled(item.isDisabled)
        .accessibilityLabel(item.title)
        .accessibilityHint(item.hintBadge)
        .accessibilityAddTraits(item.isHighlighted ? .isSelected : [])
    }

    @ViewBuilder
    private func sectorIcon(for item: RadialMenuItem, isEmphasized: Bool) -> some View {
        let tint = iconColor(isDisabled: item.isDisabled, isEmphasized: isEmphasized)

        switch item.iconKind {
        case .toolGlyph(let tool):
            ToolGlyph(tool: tool, size: 19, tint: tint)

        case .aquaDock(let dockIcon):
            AquaDockIcon(dockIcon, size: 20, isActive: isEmphasized)

        case .sfSymbol(let baseName, let activeName):
            Image(systemName: isEmphasized ? (activeName ?? baseName) : baseName)
                .font(.system(size: 14.5, weight: isEmphasized ? .semibold : .medium))
                .foregroundStyle(tint)

        case .dryWind(let wetStatus):
            let isWetActive = wetStatus == .wetActive
            let isWetPaused = wetStatus == .wetPaused
            let windTint: Color = if isEmphasized {
                tint
            } else if isWetActive {
                LiquidGlassTokens.Palette.wetActive(for: colorScheme)
            } else if isWetPaused {
                LiquidGlassTokens.Palette.warningAmber(for: colorScheme)
            } else {
                tint
            }

            Image(systemName: "wind")
                .font(LiquidGlassTokens.Typography.iconLarge)
                .foregroundStyle(windTint)
        }
    }

    // MARK: - Recessed Center Display P3 Pigment Medallion & Compass Arc

    private func centerPigmentMedallion(hoveredItem: RadialMenuItem?) -> some View {
        let pigmentColor = model.activeDisplayRecipeColor
        let accentFg = LiquidGlassTokens.accentForeground(for: colorScheme)
        let showingBadge = hoveredItem != nil

        return ZStack {
            // Carved recessed circular glass basin
            Circle()
                .fill(
                    LiquidGlassTokens.recessedTrough(
                        for: colorScheme,
                        reduceTransparency: reduceTransparency
                    )
                )
                .frame(width: Self.hubDiameter, height: Self.hubDiameter)
                .overlay(
                    Circle()
                        .strokeBorder(
                            LiquidGlassTokens.recessedStroke(for: colorScheme),
                            lineWidth: 0.85
                        )
                )
                .allowsHitTesting(false)

            // Rotating cerulean directional compass indicator arc pointing at hovered sector
            if hoveredItem != nil {
                RadialCompassArcShape(
                    centerAngleRadians: compassAngleRadians
                )
                .stroke(
                    accentFg,
                    style: StrokeStyle(lineWidth: 2.3, lineCap: .round)
                )
                .frame(width: Self.hubDiameter + 1, height: Self.hubDiameter + 1)
                .shadow(color: accentFg.opacity(0.55), radius: 4)
                .allowsHitTesting(false)
            }

            // Center dismiss button + pure Display P3 pigment jewel + hovered micro-badge
            Button {
                dismiss()
            } label: {
                VStack(spacing: 3) {
                    // Pure untouched Display P3 pigment orb (100% color-faithful — never darkened or tinted)
                    Circle()
                        .fill(pigmentColor)
                        .frame(
                            width: showingBadge ? 22 : (isCenterHubHovered ? 24 : 30),
                            height: showingBadge ? 22 : (isCenterHubHovered ? 24 : 30)
                        )
                        .overlay(
                            Circle()
                                .fill(
                                    RadialGradient(
                                        colors: [Color.white.opacity(0.36), Color.clear],
                                        center: UnitPoint(x: 0.30, y: 0.25),
                                        startRadius: 1,
                                        endRadius: showingBadge ? 10 : 14
                                    )
                                )
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    Color.white.opacity(colorScheme == .dark ? 0.58 : 0.86),
                                    lineWidth: 1.0
                                )
                        )
                        .shadow(
                            color: pigmentColor.opacity(colorScheme == .dark ? 0.45 : 0.28),
                            radius: 5,
                            y: 1.5
                        )

                    if let hoveredItem {
                        Text(hoveredItem.hintBadge)
                            .font(LiquidGlassTokens.Typography.monoMicro)
                            .foregroundStyle(accentFg)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(maxWidth: Self.hubDiameter - 14)
                            .transition(.opacity)
                    } else if isCenterHubHovered {
                        Text(StudioL10n.string("Cerrar"))
                            .font(LiquidGlassTokens.Typography.nano)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .transition(.opacity)
                    }
                }
                .frame(width: Self.hubDiameter, height: Self.hubDiameter)
                .contentShape(Circle())
            }
            .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.92))
            .help(StudioL10n.string("Cerrar menú rápido (Esc)"))
            .accessibilityLabel(StudioL10n.string("Cerrar menú rápido"))
        }
        .animation(
            reduceMotion ? nil : .easeOut(duration: 0.11),
            value: hoveredItem?.id
        )
        .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: isCenterHubHovered)
    }

    // MARK: - Single Unified Continuous Hover Resolver

    private func handleWheelHover(_ phase: HoverPhase, menuItems: [RadialMenuItem]) {
        // Never fight active right-click/barrel drag tracking driven by `CanvasNSView`.
        guard !model.radialMenu.isDragActive else { return }

        switch phase {
        case .active(let location):
            let localCenter = CGPoint(x: Self.wheelRadius, y: Self.wheelRadius)
            let dist = hypot(location.x - localCenter.x, location.y - localCenter.y)

            if dist < Self.hubRadius {
                if !isCenterHubHovered { isCenterHubHovered = true }
                if model.radialMenu.hoveredIndex != nil {
                    model.radialMenu.hoveredIndex = nil
                }
            } else if dist <= Self.wheelRadius {
                if isCenterHubHovered { isCenterHubHovered = false }
                var resolved = RadialMenuState.resolveSectorIndex(
                    from: localCenter,
                    pointer: location,
                    minRadius: Self.hubRadius - 1,
                    maxRadius: Self.wheelRadius
                )
                if let idx = resolved, menuItems.indices.contains(idx), menuItems[idx].isDisabled {
                    resolved = nil
                }
                if model.radialMenu.hoveredIndex != resolved {
                    model.radialMenu.hoveredIndex = resolved
                }
            } else {
                if isCenterHubHovered { isCenterHubHovered = false }
                if model.radialMenu.hoveredIndex != nil {
                    model.radialMenu.hoveredIndex = nil
                }
            }

        case .ended:
            if isCenterHubHovered { isCenterHubHovered = false }
            if model.radialMenu.hoveredIndex != nil {
                model.radialMenu.hoveredIndex = nil
            }
        }
    }

    // MARK: - Optical Palette Helpers (Cohesive with AQUA • Atelier Tool Dock & Ribbon)

    private func iconColor(isDisabled: Bool, isEmphasized: Bool) -> Color {
        if isDisabled {
            return colorScheme == .dark
                ? Color.white.opacity(0.32)
                : Color(.displayP3, red: 0.22, green: 0.32, blue: 0.42, opacity: 0.34)
        }
        if isEmphasized {
            return colorScheme == .dark
                ? Color(.displayP3, red: 0.50, green: 0.84, blue: 1.0, opacity: 1.0)
                : AtelierPalette.ceruleanWet
        }
        return colorScheme == .dark
            ? Color(.displayP3, red: 0.82, green: 0.89, blue: 0.96, opacity: 0.92)
            : Color(.displayP3, red: 0.22, green: 0.35, blue: 0.48, opacity: 0.92)
    }

    private func labelColor(isDisabled: Bool, isEmphasized: Bool) -> Color {
        if isDisabled {
            return colorScheme == .dark
                ? Color.white.opacity(0.34)
                : Color(.displayP3, red: 0.14, green: 0.20, blue: 0.28, opacity: 0.36)
        }
        if isEmphasized {
            return LiquidGlassTokens.accentForeground(for: colorScheme)
        }
        return colorScheme == .dark
            ? Color.white.opacity(0.92)
            : Color(.displayP3, red: 0.11, green: 0.17, blue: 0.24, opacity: 0.92)
    }

    // MARK: - Actions & Dismiss

    private func dismiss() {
        if reduceMotion {
            model.closeRadialMenu()
        } else {
            withAnimation(.easeOut(duration: 0.11)) {
                model.closeRadialMenu()
            }
        }
    }

    @MainActor
    private static func toggleBrushDynamics(model: StudioModel) {
        if model.isFocusMode {
            model.isFocusMode = false
            // Defer one runloop tick when exiting Focus Mode so AquaToolDockView mounts its popover anchor first.
            DispatchQueue.main.async {
                model.isBrushDynamicsPopoverOpen = true
            }
        } else {
            model.isBrushDynamicsPopoverOpen.toggle()
        }
    }

    /// Resolves which of the 8 fixed sectors a drag-release point landed on relative to the clamped center.
    static func resolvePetalIndex(
        from origin: CGPoint,
        pointer: CGPoint
    ) -> Int? {
        RadialMenuState.resolveSectorIndex(from: origin, pointer: pointer)
    }

    @MainActor
    static func executeItem(at index: Int, model: StudioModel) {
        let recents = model.radialRecentTools
        switch index {
        case 0:
            if model.canUndo {
                model.undo()
            }
        case 1:
            if recents.indices.contains(0) {
                model.selectTool(recents[0])
            }
        case 2:
            model.rinseBrush()
        case 3:
            if recents.indices.contains(1) {
                model.selectTool(recents[1])
            }
        case 4:
            model.dryInstantly()
        case 5:
            if recents.indices.contains(2) {
                model.selectTool(recents[2])
            }
        case 6:
            model.togglePalette()
        case 7:
            toggleBrushDynamics(model: model)
        default:
            break
        }
    }
}
