import AppKit
import QuickLookThumbnailing

/// Quick Look Thumbnail extension for `.avpp`: draws the `preview.png` every document already
/// embeds (ADR-0006), so Finder, Spotlight and the Open panel show the painting instead of a
/// generic icon. Built and signed by `scripts/package-macos.sh` (SwiftPM cannot build `.appex`).
final class ThumbnailProvider: QLThumbnailProvider {
    override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, Error?) -> Void
    ) {
        let image: CGImage
        do {
            image = try AvppPreviewReader.previewImage(at: request.fileURL)
        } catch {
            handler(nil, error)
            return
        }
        let size = AvppPreviewReader.fittedSize(
            for: CGSize(width: image.width, height: image.height),
            in: request.maximumSize
        )
        let reply = QLThumbnailReply(contextSize: size, currentContextDrawing: { () -> Bool in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(origin: .zero, size: size))
            return true
        })
        handler(reply, nil)
    }
}
