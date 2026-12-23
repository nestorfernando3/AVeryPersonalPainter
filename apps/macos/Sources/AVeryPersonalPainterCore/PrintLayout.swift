import CoreGraphics

/// Places the artwork on a printed page at its physical size, reduced only when it does not fit.
public enum PrintLayout {
    static let pointsPerMillimetre = 72.0 / 25.4

    /// Real-world size of the sheet in points, matching `CanvasSizePreset::px_per_mm` in the engine.
    public static func naturalSize(preset: CanvasPresetChoice, pixels: CGSize) -> CGSize {
        let longEdge = Double(max(pixels.width, pixels.height))
        guard longEdge > 0 else { return .zero }
        let longEdgeMillimetres: Double = switch preset {
        case .a4Portrait, .a4Landscape, .a4Portrait300, .a4Landscape300: 297
        case .preset2K, .preset4K, .ratio3x2: 260
        case .custom: longEdge / (longEdge <= 3072 ? 12 : 16)
        }
        let scale = longEdgeMillimetres * pointsPerMillimetre / longEdge
        return CGSize(width: pixels.width * scale, height: pixels.height * scale)
    }

    /// Centred rectangle inside the printable area.
    public static func artworkRect(natural: CGSize, printable: CGSize) -> CGRect {
        guard natural.width > 0, natural.height > 0, printable.width > 0, printable.height > 0 else {
            return .zero
        }
        let fit = min(1, printable.width / natural.width, printable.height / natural.height)
        let size = CGSize(width: natural.width * fit, height: natural.height * fit)
        return CGRect(
            x: (printable.width - size.width) / 2,
            y: (printable.height - size.height) / 2,
            width: size.width,
            height: size.height
        )
    }
}
