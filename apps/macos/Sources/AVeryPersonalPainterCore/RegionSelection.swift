import CoreGraphics
import Foundation
import Observation

public enum SelectionShape: String, CaseIterable, Identifiable, Sendable {
    case rectangle
    case lasso

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .rectangle: StudioL10n.string("Rectángulo")
        case .lasso: StudioL10n.string("Lazo")
        }
    }
}

/// How the engine treats the selected paint (`engine_edit_region`).
public enum RegionEditMode: UInt32, Sendable {
    case move = 0
    case copy = 1
    case erase = 2
}

public struct SelectionTransform: Equatable, Sendable {
    public static let scaleRange: ClosedRange<CGFloat> = 0.05...10

    public var translation: CGSize = .zero
    public var scale: CGFloat = 1
    public var rotation: CGFloat = 0
    public var isFlipped = false

    public init() {}

    /// Canvas transform around `center`. Plain moves and flips land on whole pixels, so they never
    /// blur the paint.
    public func affine(around center: CGPoint) -> CGAffineTransform {
        let cosine = cos(rotation) * scale
        let sine = sin(rotation) * scale
        let mirror: CGFloat = isFlipped ? -1 : 1
        var m = CGAffineTransform(a: cosine * mirror, b: sine * mirror, c: -sine, d: cosine, tx: 0, ty: 0)
        m.tx = center.x + translation.width - (m.a * center.x + m.c * center.y)
        m.ty = center.y + translation.height - (m.b * center.x + m.d * center.y)
        if scale == 1, rotation == 0 {
            m.tx.round()
            m.ty.round()
        }
        return m
    }

    /// Mirror what is on screen, whatever the current rotation.
    public mutating func flip() {
        isFlipped.toggle()
        rotation = -rotation
    }
}

/// Selection being drawn or adjusted over the sheet, in canvas pixels.
///
/// The engine always transforms the paint from where it was when the selection was drawn: adjusting
/// again first takes back the previous result, so repeated changes never add up blur.
@MainActor
@Observable
public final class RegionSelection {
    /// Engine state left by the last applied change, to recognise it before replacing it.
    struct AppliedEdit: Equatable {
        var undoSteps: UInt32
        var layerID: UInt64
    }

    public static let minimumSide: CGFloat = 4
    static let maximumPoints = 8_000

    /// `nil` while no selection tool is active.
    public internal(set) var shape: SelectionShape?
    public internal(set) var outline: [CGPoint] = []
    public internal(set) var isDrawing = false
    public internal(set) var isApplying = false
    public var transform = SelectionTransform()

    @ObservationIgnored var mode: RegionEditMode = .move
    @ObservationIgnored var applied: AppliedEdit?
    @ObservationIgnored private var anchor: CGPoint = .zero

    public init() {}

    public var isActive: Bool { shape != nil }
    public var hasOutline: Bool { !isDrawing && outline.count >= 3 }

    public var bounds: CGRect { Self.bounds(of: outline) }
    public var center: CGPoint { CGPoint(x: bounds.midX, y: bounds.midY) }
    public var affine: CGAffineTransform { transform.affine(around: center) }
    public var transformedOutline: [CGPoint] {
        let m = affine
        return outline.map { $0.applying(m) }
    }

    public var transformedBounds: CGRect { Self.bounds(of: transformedOutline) }

    /// Corners of the selection frame after the transform, clockwise from the top left.
    public var transformedCorners: [CGPoint] {
        let m = affine
        return Self.corners(of: bounds).map { $0.applying(m) }
    }

    static func corners(of rect: CGRect) -> [CGPoint] {
        [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
        ]
    }

    static func bounds(of points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        return points.dropFirst().reduce(CGRect(origin: first, size: .zero)) {
            $0.union(CGRect(origin: $1, size: .zero))
        }
    }

    public func contains(_ point: CGPoint) -> Bool {
        guard hasOutline else { return false }
        let path = CGMutablePath()
        path.addLines(between: transformedOutline)
        path.closeSubpath()
        return path.contains(point, using: .evenOdd)
    }

    // MARK: Drawing

    func beginOutline(at point: CGPoint) {
        clearOutline()
        anchor = point
        outline = [point]
        isDrawing = true
    }

    func extendOutline(to point: CGPoint) {
        guard isDrawing else { return }
        switch shape {
        case .rectangle:
            outline = Self.corners(of: Self.bounds(of: [anchor, point]))
        case .lasso:
            if let last = outline.last, hypot(point.x - last.x, point.y - last.y) >= 1.5,
               outline.count < Self.maximumPoints {
                outline.append(point)
            }
        case nil:
            break
        }
    }

    func finishOutline(canvas: CGSize) {
        isDrawing = false
        let sheet = CGRect(origin: .zero, size: canvas)
        if shape == .rectangle, !outline.isEmpty {
            let clipped = bounds.intersection(sheet)
            outline = clipped.isNull ? [] : Self.corners(of: clipped.integral)
        }
        let size = bounds.size
        if outline.count < 3 || min(size.width, size.height) < Self.minimumSide || !bounds.intersects(sheet) {
            clearOutline()
        }
    }

    func select(_ rect: CGRect) {
        clearOutline()
        outline = Self.corners(of: rect)
    }

    func clearOutline() {
        outline = []
        isDrawing = false
        transform = SelectionTransform()
        mode = .move
        applied = nil
    }

    /// Keep the result where it is and let the next change start from there.
    func settle() {
        let moved = transformedOutline
        clearOutline()
        outline = moved
    }

    /// Undo or redo replaced the engine state under the selection.
    func historyDidChange(isUndo: Bool) {
        guard applied != nil || !isUndo else { return }
        if isUndo {
            applied = nil
            mode = .move
            transform = SelectionTransform()
        } else {
            clearOutline()
        }
    }

    // MARK: Cropping

    /// Smallest sheet window in whole 64 px tiles, at least 512 px a side, that holds the selection.
    public nonisolated static func cropFrame(for rect: CGRect, canvas: CGSize) -> CGRect? {
        func span(_ low: CGFloat, _ high: CGFloat, _ limit: CGFloat) -> (CGFloat, CGFloat)? {
            let tile: CGFloat = 64
            let side: CGFloat = 512
            var start = max((low / tile).rounded(.down) * tile, 0)
            var end = min((high / tile).rounded(.up) * tile, limit)
            guard end > start, limit >= side else { return nil }
            if end - start < side {
                let grow = (((side - (end - start)) / 2) / tile).rounded(.down) * tile
                start = min(max(start - grow, 0), limit - side)
                end = start + side
            }
            return (start, end)
        }
        guard let x = span(rect.minX, rect.maxX, canvas.width),
              let y = span(rect.minY, rect.maxY, canvas.height) else { return nil }
        return CGRect(x: x.0, y: y.0, width: x.1 - x.0, height: y.1 - y.0)
    }
}

// MARK: - Studio coordination

extension StudioModel {
    public func beginSelection(_ shape: SelectionShape) {
        if drawingAids.isEditingPerspective { drawingAids.isEditingPerspective = false }
        if regionSelection.shape != shape { regionSelection.clearOutline() }
        regionSelection.shape = shape
    }

    public func selectWholeSheet() {
        beginSelection(.rectangle)
        regionSelection.select(CGRect(origin: .zero, size: activeCanvasSize))
    }

    public func endSelection() {
        regionSelection.clearOutline()
        regionSelection.shape = nil
    }

    public func beginSelectionOutline(at point: CGPoint) {
        guard !regionSelection.isApplying else { return }
        regionSelection.beginOutline(at: point)
    }

    public func extendSelectionOutline(to point: CGPoint) { regionSelection.extendOutline(to: point) }
    public func finishSelectionOutline() { regionSelection.finishOutline(canvas: activeCanvasSize) }

    /// Bring the paint to the selection's current transform.
    public func applySelectionTransform() async {
        let selection = regionSelection
        guard selection.hasOutline, !selection.isApplying else { return }
        // Follow the handles until the paint matches them, even if they moved meanwhile.
        var reached: SelectionTransform?
        while selection.hasOutline, reached != selection.transform {
            let target = selection.transform
            guard await editSelection(selection.mode, transform: selection.affine) else {
                selection.transform = SelectionTransform()
                return
            }
            reached = target
        }
    }

    public func flipSelection() async {
        guard regionSelection.hasOutline, !regionSelection.isApplying else { return }
        regionSelection.transform.flip()
        await applySelectionTransform()
    }

    public func duplicateSelection() async {
        guard regionSelection.hasOutline, !regionSelection.isApplying else { return }
        regionSelection.settle()
        regionSelection.mode = .copy
        let step = max(activeCanvasSize.width, activeCanvasSize.height) / 40
        regionSelection.transform.translation = CGSize(width: step.rounded(), height: step.rounded())
        await applySelectionTransform()
    }

    public func eraseSelection() async {
        guard regionSelection.hasOutline, !regionSelection.isApplying else { return }
        regionSelection.settle()
        if await editSelection(.erase, transform: .identity) {
            regionSelection.clearOutline()
        }
    }

    private func editSelection(_ mode: RegionEditMode, transform: CGAffineTransform) async -> Bool {
        let selection = regionSelection
        guard let layer = activeLayer else { return false }
        if layer.locked {
            showToast(
                message: StudioL10n.string("La capa está bloqueada"),
                detail: StudioL10n.string("Desbloquéala para cambiar su pintura.")
            )
            return false
        }
        let current = RegionSelection.AppliedEdit(
            undoSteps: engineBridge.pollTelemetry().undoSteps,
            layerID: layer.id
        )
        if let applied = selection.applied, applied != current {
            // Something else changed the artwork: the selection no longer describes it.
            selection.clearOutline()
            return false
        }
        selection.isApplying = true
        defer { selection.isApplying = false }
        let outline = selection.outline
        let replacesPrevious = selection.applied != nil
        var changed = false
        let result = await documentController.performExclusiveEngineOperation(kind: .editingSelection) {
            switch await engineBridge.editRegionAsync(
                outline: outline, transform: transform, mode: mode, replacingLastEdit: replacesPrevious
            ) {
            case .success(let didChange):
                changed = didChange
                return .success(())
            case .failure(let error):
                return .failure(error)
            }
        }
        refreshLayersFromEngine()
        if case .failure(let error) = result {
            selection.applied = nil
            showToast(
                message: StudioL10n.string("No se pudo cambiar la selección"),
                detail: error.userFacingDiagnosticDetail
            )
            return false
        }
        guard changed else {
            selection.applied = nil
            showToast(
                message: StudioL10n.string("No hay pintura en la selección"),
                detail: StudioL10n.string("La selección actúa solo sobre la capa activa.")
            )
            return false
        }
        markDocumentDirty()
        selection.applied = RegionSelection.AppliedEdit(
            undoSteps: engineBridge.pollTelemetry().undoSteps,
            layerID: layer.id
        )
        return true
    }

    // MARK: Sheet size

    /// Change the sheet to `frame` (canvas pixels, whole 64 px tiles; it may extend past the sheet).
    @discardableResult
    public func cropSheet(to frame: CGRect) async -> Bool {
        let result = await documentController.performExclusiveEngineOperation(kind: .croppingSheet) {
            await engineBridge.cropCanvasAsync(frame: frame)
        }
        switch result {
        case .success:
            endSelection()
            syncDocumentStateAfterLoad()
            markDocumentDirty()
            showToast(
                message: StudioL10n.string("Pliego de \(Int(frame.width)) × \(Int(frame.height)) px"),
                detail: nil
            )
            return true
        case .failure(let error):
            showToast(
                message: StudioL10n.string("No se pudo cambiar el tamaño del pliego"),
                detail: error.userFacingDiagnosticDetail
            )
            return false
        }
    }

    // MARK: Image import

    /// Place an image on a new layer, centred and fitted, with its frame selected for adjusting.
    @discardableResult
    public func importImage(from source: ImportedImage.Source, name: String) async -> Bool {
        let canvas = activeCanvasSize
        let limit = Int(max(canvas.width, canvas.height))
        let decoded = await Task.detached(priority: .userInitiated) {
            ImportedImage.decode(source, maxSide: limit)
        }.value
        guard let image = decoded else {
            showToast(message: StudioL10n.string("No se pudo leer la imagen"), detail: name)
            return false
        }
        let result = await documentController.performExclusiveEngineOperation(kind: .importingImage) {
            await engineBridge.importImageLayerAsync(image, name: name)
        }
        refreshLayersFromEngine()
        if case .failure(let error) = result {
            showToast(
                message: StudioL10n.string("No se pudo importar la imagen"),
                detail: error.userFacingDiagnosticDetail
            )
            return false
        }
        markDocumentDirty()
        beginSelection(.rectangle)
        regionSelection.select(image.placement(in: canvas))
        showToast(
            message: StudioL10n.string("Imagen en una capa nueva"),
            detail: StudioL10n.string("Arrástrala o usa los tiradores para colocarla.")
        )
        return true
    }
}
