import AVeryPersonalPainterCore
import SwiftUI

/// Selection outline, handles and actions drawn over the sheet while a selection tool is active.
struct SelectionOverlay: View {
    private enum DragAction {
        case draw
        case move(CGSize)
    }

    let model: StudioModel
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
                ZStack(alignment: .top) {
                    Color.clear
                        .contentShape(Rectangle())
                        .gesture(sheetDrag(viewSize: proxy.size))
                        .accessibilityLabel(StudioL10n.string("Área de selección"))
                    outline(viewSize: proxy.size)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    if selection.hasOutline {
                        handles(viewSize: proxy.size)
                    }
                    actions
                        .padding(.top, 84)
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
        let knob = CGPoint(
            x: top.x + (top.x - center.x) / reach * 30,
            y: top.y + (top.y - center.y) / reach * 30
        )
        return ZStack {
            Path { path in
                path.move(to: top)
                path.addLine(to: knob)
            }
            .stroke(Color.accentColor, lineWidth: 1)
            .allowsHitTesting(false)
            ForEach(corners.indices, id: \.self) { index in
                handle(RoundedRectangle(cornerRadius: 2), at: corners[index]) { start, value in
                    let from = distance(value.startLocation, center)
                    guard from > 1 else { return }
                    let range = SelectionTransform.scaleRange
                    let scale = start.scale * distance(value.location, center) / from
                    selection.transform.scale = min(max(scale, range.lowerBound), range.upperBound)
                }
                .accessibilityLabel(StudioL10n.string("Escalar la selección"))
            }
            handle(Circle(), at: knob) { start, value in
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
        at point: CGPoint,
        change: @escaping (SelectionTransform, DragGesture.Value) -> Void
    ) -> some View {
        shape
            .fill(.background)
            .overlay(shape.strokeBorder(Color.accentColor, lineWidth: 2))
            .frame(width: 13, height: 13)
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
        HStack(spacing: 8) {
            Picker(StudioL10n.string("Forma de la selección"), selection: Binding(
                get: { selection.shape ?? .rectangle },
                set: { model.beginSelection($0) }
            )) {
                ForEach(SelectionShape.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()

            Group {
                Button(StudioL10n.string("Duplicar")) { Task { await model.duplicateSelection() } }
                Button(StudioL10n.string("Voltear")) { Task { await model.flipSelection() } }
                Button(StudioL10n.string("Borrar")) { Task { await model.eraseSelection() } }
                    .keyboardShortcut(.delete, modifiers: [])
                Button(StudioL10n.string("Recortar el pliego…")) {
                    StudioFilePanels.cropSheetToSelection(model: model)
                }
            }
            .disabled(!selection.hasOutline || selection.isApplying)

            Button(StudioL10n.string("Listo")) { model.endSelection() }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.cancelAction)
        }
        .padding(8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .fixedSize()
    }
}
