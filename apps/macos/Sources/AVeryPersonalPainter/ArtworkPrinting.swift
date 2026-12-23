import AVeryPersonalPainterCore
import AppKit

/// One-page view that follows the paper chosen in the print panel.
private final class ArtworkPrintView: NSView {
    private let image: NSImage
    private let naturalSize: CGSize

    init(image: NSImage, naturalSize: CGSize, printInfo: NSPrintInfo) {
        self.image = image
        self.naturalSize = naturalSize
        super.init(frame: CGRect(origin: .zero, size: printInfo.imageablePageBounds.size))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func knowsPageRange(_ range: NSRangePointer) -> Bool {
        range.pointee = NSRange(location: 1, length: 1)
        return true
    }

    override func rectForPage(_ page: Int) -> NSRect {
        if let info = NSPrintOperation.current?.printInfo {
            setFrameSize(info.imageablePageBounds.size)
        }
        return bounds
    }

    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.current?.imageInterpolation = .high
        image.draw(in: PrintLayout.artworkRect(natural: naturalSize, printable: bounds.size))
    }
}

@MainActor
enum ArtworkPrinting {
    /// Renders the finished sheet at full resolution and opens the system print panel.
    static func print(model: StudioModel) {
        Task { @MainActor in
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("avpp-print-\(UUID().uuidString).png")
            defer { try? FileManager.default.removeItem(at: url) }
            let result = await model.engineBridge.exportImageAsync(path: url.path, format: .png16DisplayP3)
            guard case .success = result,
                  let data = try? Data(contentsOf: url),
                  let image = NSImage(data: data) else {
                model.showToast(message: StudioL10n.string("No se pudo preparar la impresión"), detail: nil)
                return
            }
            let pixels = model.activeCanvasSize
            let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo.shared
            info.orientation = pixels.width > pixels.height ? .landscape : .portrait
            info.leftMargin = 0
            info.rightMargin = 0
            info.topMargin = 0
            info.bottomMargin = 0
            info.isHorizontallyCentered = true
            info.isVerticallyCentered = true
            let view = ArtworkPrintView(
                image: image,
                naturalSize: PrintLayout.naturalSize(preset: model.canvasPreset, pixels: pixels),
                printInfo: info
            )
            let operation = NSPrintOperation(view: view, printInfo: info)
            operation.jobTitle = model.documentDisplayTitle
            operation.printPanel.options.formUnion([.showsPaperSize, .showsOrientation, .showsPreview])
            if let window = StudioFilePanels.resolveMainHostWindow() {
                operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
            } else {
                operation.run()
            }
        }
    }
}
