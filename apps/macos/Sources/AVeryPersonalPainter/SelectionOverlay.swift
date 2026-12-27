import AVeryPersonalPainterCore
import AppKit
import SwiftUI

/// Selection outline, handles and actions drawn over the sheet while a selection tool is active.
struct SelectionOverlay: View {
    private enum DragAction {
        case draw
        case move(CGSize)
    }

    let model: StudioModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var _drag = SwiftUI.State<DragAction?>(initialValue: nil)
    private var drag: DragAction? {
        get { _drag.wrappedValue }
        nonmutating set { _drag.wrappedValue = newValue }
    }
    private var _handleStart = SwiftUI.State<SelectionTransform?>(initialValue: nil)
    private var handleStart: SelectionTransform? {
        get { _handleStart.wrappedValue }
        nonmutating set { _handleStart.wrappedValue = newValue }
    }

    init(model: StudioModel) { self.model = model }

    private var selection: RegionSelection { model.regionSelection }

    var body: some View {
        if selection.isActive {
            GeometryReader { proxy in
                ZStack(alignment: .bottom) {
                    Color.clear
                        .contentShape(Rectangle())
                        .forwardsCanvasGestures()
                        .gesture(sheetDrag(viewSize: proxy.size))
                        .accessibilityLabel(StudioL10n.string("Área de selección"))
                    outline(viewSize: proxy.size)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    if selection.hasOutline {
                        handles(viewSize: proxy.size)
                    }
                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        actions
                        Spacer(minLength: 0)
                    }
                    .padding(.leading, model.camera.safeInsets.left)
                    .padding(.trailing, model.camera.safeInsets.right)
                    .padding(.bottom, 14)
                }
                .coordinateSpace(.named("selection"))
            }
            .ignoresSafeArea()
        }
    }

    private func toScreen(_ point: CGPoint, _ viewSize: CGSize) -> CGPoint {
        model.camera.canvasToScreen(canvasPoint: point, viewSize: viewSize, canvasSize: model.activeCanvasSize)
    }

    private func toCanvas(_ point: CGPoint, _ viewSize: CGSize) -> CGPoint {
        model.camera.screenToCanvas(screenPointYDown: point, viewSize: viewSize, canvasSize: model.activeCanvasSize)
    }

    private func outline(viewSize: CGSize) -> some View {
        let points = (selection.isDrawing ? selection.outline : selection.transformedOutline)
            .map { toScreen($0, viewSize) }
        let path = Path { path in
            path.addLines(points)
            if !selection.isDrawing || selection.shape == .rectangle { path.closeSubpath() }
        }
        return ZStack {
            path.stroke(Color.black.opacity(0.7), lineWidth: 1.5)
            path.stroke(Color.white, style: StrokeStyle(lineWidth: 1.5, dash: [5, 5]))
        }
    }

    private func sheetDrag(viewSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("selection"))
            .onChanged { value in
                let start = toCanvas(value.startLocation, viewSize)
                let point = toCanvas(value.location, viewSize)
                if drag == nil {
                    if selection.contains(start) {
                        drag = .move(selection.transform.translation)
                    } else {
                        model.beginSelectionOutline(at: start)
                        drag = .draw
                    }
                }
                switch drag {
                case .draw:
                    model.extendSelectionOutline(to: point)
                case .move(let origin):
                    selection.transform.translation = CGSize(
                        width: origin.width + point.x - start.x,
                        height: origin.height + point.y - start.y
                    )
                case nil:
                    break
                }
            }
            .onEnded { _ in
                if case .move = drag {
                    apply()
                } else {
                    model.finishSelectionOutline()
                }
                drag = nil
            }
    }

    // MARK: Handles

    private func handles(viewSize: CGSize) -> some View {
        let corners = selection.transformedCorners.map { toScreen($0, viewSize) }
        let center = toScreen(selection.center.applying(selection.affine), viewSize)
        let top = CGPoint(x: (corners[0].x + corners[1].x) / 2, y: (corners[0].y + corners[1].y) / 2)
        let reach = max(hypot(top.x - center.x, top.y - center.y), 1)
        let direction = CGPoint(x: (top.x - center.x) / reach, y: (top.y - center.y) / reach)
        let outside = CGPoint(x: top.x + direction.x * 30, y: top.y + direction.y * 30)
        // Under the menu strip or past the window the handle moves inside the selection.
        let isReachable = CGRect(origin: .zero, size: viewSize)
            .inset(by: NSEdgeInsets(top: 76, left: 12, bottom: 12, right: 12))
            .contains(outside)
        let knob = isReachable
            ? outside
            : CGPoint(x: top.x - direction.x * 30, y: top.y - direction.y * 30)
        let accent = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
        return ZStack {
            Path { path in
                path.move(to: top)
                path.addLine(to: knob)
            }
            .stroke(accent, lineWidth: 1.25)
            .allowsHitTesting(false)
            ForEach(corners.indices, id: \.self) { index in
                handle(RoundedRectangle(cornerRadius: 3, style: .continuous), accent: accent, at: corners[index]) { start, value in
                    let from = distance(value.startLocation, center)
                    guard from > 1 else { return }
                    let range = SelectionTransform.scaleRange
                    let scale = start.scale * distance(value.location, center) / from
                    selection.transform.scale = min(max(scale, range.lowerBound), range.upperBound)
                }
                .accessibilityLabel(StudioL10n.string("Escalar la selección"))
            }
            handle(Circle(), accent: accent, at: knob) { start, value in
                let origin = selection.center.applying(selection.affine)
                let from = toCanvas(value.startLocation, viewSize)
                let to = toCanvas(value.location, viewSize)
                var turn = start.rotation + atan2(to.y - origin.y, to.x - origin.x)
                    - atan2(from.y - origin.y, from.x - origin.x)
                // Snap to right angles so straight edges stay straight.
                let quarter = (turn / (.pi / 2)).rounded() * (.pi / 2)
                if abs(turn - quarter) < 0.035 { turn = quarter }
                selection.transform.rotation = turn
            }
            .accessibilityLabel(StudioL10n.string("Girar la selección"))
        }
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

    private func handle(
        _ shape: some InsettableShape,
        accent: Color,
        at point: CGPoint,
        change: @escaping (SelectionTransform, DragGesture.Value) -> Void
    ) -> some View {
        let fillSurface = LiquidGlassTokens.color(.surfaceRaised, for: colorScheme, contrast: colorSchemeContrast)
        return shape
            .fill(fillSurface)
            .overlay(shape.strokeBorder(accent, lineWidth: 2))
            .frame(width: 13, height: 13)
            .shadow(color: LiquidGlassTokens.shadowColor(for: colorScheme, strength: 0.75), radius: 4, y: 1.5)
            .contentShape(Rectangle().inset(by: -8))
            .position(point)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .named("selection"))
                    .onChanged { value in
                        let start = handleStart ?? selection.transform
                        handleStart = start
                        change(start, value)
                    }
                    .onEnded { _ in
                        handleStart = nil
                        apply()
                    }
            )
    }

    private func apply() {
        Task { await model.applySelectionTransform() }
    }

    // MARK: Actions

    private var actions: some View {
        let accent = LiquidGlassTokens.accentForeground(for: colorScheme, contrast: colorSchemeContrast)
        let destructive = LiquidGlassTokens.Palette.destructive(for: colorScheme, contrast: colorSchemeContrast)
        let actionsDisabled = !selection.hasOutline || selection.isApplying

        return HStack(spacing: 6) {
            LiquidGlassSegmentedControl(
                options: Array(SelectionShape.allCases),
                selection: Binding(
                    get: { selection.shape ?? .rectangle },
                    set: { model.beginSelection($0) }
                ),
                cornerRadius: 8,
                padding: 2.5,
                spacing: 2,
                accentForOption: { _ in accent }
            ) { shape, isSelected in
                HStack(spacing: 3.5) {
                    Image(systemName: shape == .rectangle ? "rectangle.dashed" : "lasso")
                        .font(LiquidGlassTokens.Typography.iconSmall)
                    Text(shape.label)
                        .font(isSelected ? LiquidGlassTokens.Typography.labelSemibold : LiquidGlassTokens.Typography.labelMedium)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .foregroundStyle(isSelected ? accent : .primary)
                .padding(.horizontal, 7)
                .frame(minHeight: 24)
            }
            .fixedSize()
            .accessibilityLabel(StudioL10n.string("Forma de la selección"))

            LiquidGlassDivider(.vertical(height: 18))

            HStack(spacing: 4) {
                selectionCapsuleAction(
                    title: StudioL10n.string("Duplicar"),
                    systemImage: "plus.square.on.square",
                    disabled: actionsDisabled
                ) {
                    Task { await model.duplicateSelection() }
                }

                selectionCapsuleAction(
                    title: StudioL10n.string("Voltear"),
                    systemImage: "arrow.left.and.right.righttriangle.left.righttriangle.right",
                    disabled: actionsDisabled
                ) {
                    Task { await model.flipSelection() }
                }

                selectionCapsuleAction(
                    title: StudioL10n.string("Borrar"),
                    systemImage: "trash",
                    tint: destructive,
                    disabled: actionsDisabled
                ) {
                    Task { await model.eraseSelection() }
                }
                .keyboardShortcut(.delete, modifiers: [])

                selectionCapsuleAction(
                    title: StudioL10n.string("Recortar el pliego…"),
                    systemImage: "crop",
                    disabled: actionsDisabled
                ) {
                    StudioFilePanels.cropSheetToSelection(model: model)
                }
            }

            LiquidGlassDivider(.vertical(height: 18))

            Button(StudioL10n.string("Listo")) { model.endSelection() }
                .font(LiquidGlassTokens.Typography.labelSemibold)
                .liquidGlassNativeButton(prominent: true)
                .controlSize(.small)
                .keyboardShortcut(.cancelAction)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6.5)
        .liquidGlassCapsule(tone: .regular, interactive: false, shadowRadius: 18, shadowY: 6)
        .fixedSize(horizontal: false, vertical: true)
        .animation(reduceMotion ? nil : LiquidGlassMotion.hoverEase, value: actionsDisabled)
    }

    private func selectionCapsuleAction(
        title: String,
        systemImage: String,
        tint: Color? = nil,
        disabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 3.5) {
                Image(systemName: systemImage)
                    .font(LiquidGlassTokens.Typography.iconSmall)
                Text(title)
                    .font(LiquidGlassTokens.Typography.labelMedium)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .foregroundStyle(
                disabled
                    ? LiquidGlassTokens.color(.onSurfaceDisabled, for: colorScheme, contrast: colorSchemeContrast)
                    : (tint ?? LiquidGlassTokens.color(.onSurface, for: colorScheme, contrast: colorSchemeContrast))
            )
            .padding(.horizontal, 7)
            .frame(minHeight: 26)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        disabled
                            ? Color.clear
                            : (tint?.opacity(colorScheme == .dark ? 0.14 : 0.08)
                                ?? LiquidGlassTokens.Palette.neutralBadgeFill(for: colorScheme))
                    )
            )
            .atelierHitTarget()
        }
        .buttonStyle(LiquidGlassPressButtonStyle(pressedScale: 0.95))
        .disabled(disabled)
    }
}

private extension CGRect {
    func inset(by edges: NSEdgeInsets) -> CGRect {
        CGRect(
            x: minX + edges.left,
            y: minY + edges.top,
            width: max(width - edges.left - edges.right, 0),
            height: max(height - edges.top - edges.bottom, 0)
        )
    }
}

// MARK: - Canvas navigation under an overlay

/// Scroll, pinch and rotate over an overlay still move the sheet underneath.
private struct CanvasGestureForwarder: NSViewRepresentable {
    final class CatcherView: NSView {
        private weak var canvas: CanvasNSView?

        private func findCanvas() -> CanvasNSView? {
            if let canvas { return canvas }
            var pending = window?.contentView.map { [$0] } ?? []
            while let view = pending.popLast() {
                if let found = view as? CanvasNSView {
                    canvas = found
                    return found
                }
                pending.append(contentsOf: view.subviews)
            }
            return nil
        }

        /// Clicks belong to the SwiftUI gestures; only navigation events stop here.
        override func hitTest(_ point: NSPoint) -> NSView? {
            switch NSApp.currentEvent?.type {
            case .scrollWheel, .magnify, .rotate, .beginGesture, .endGesture, .gesture:
                super.hitTest(point)
            default:
                nil
            }
        }

        override func scrollWheel(with event: NSEvent) { findCanvas()?.scrollWheel(with: event) }
        override func magnify(with event: NSEvent) { findCanvas()?.magnify(with: event) }
        override func rotate(with event: NSEvent) { findCanvas()?.rotate(with: event) }
    }

    func makeNSView(context: Context) -> CatcherView { CatcherView() }
    func updateNSView(_ nsView: CatcherView, context: Context) {}
}

extension View {
    func forwardsCanvasGestures() -> some View { overlay(CanvasGestureForwarder()) }
}
