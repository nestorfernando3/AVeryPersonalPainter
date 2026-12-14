import CoreGraphics
import Foundation
import ImageIO

/// Reads the `preview.png` an `.avpp` document stores (ZIP, entries `STORE`d) without decoding the
/// rest of the archive. Shared verbatim by the app and the Quick Look Thumbnail extension
/// (`apps/macos/Extensions/AvppThumbnail`), which `scripts/package-macos.sh` compiles from this
/// same file; it must therefore depend only on Foundation, CoreGraphics and ImageIO.
public enum AvppPreviewReader {
    public enum ReadError: Error, Equatable {
        case notAZipArchive
        case previewMissing
        case unsupportedCompression(UInt16)
        case truncated
        case undecodableImage
    }

    /// Entry name of the embedded preview (ADR-0006).
    public static let previewEntryName = "preview.png"
    /// Upper bound for the central directory scan and the preview payload (defensive limits for an
    /// out-of-process thumbnailer reading untrusted files).
    static let maxCentralDirectoryBytes = 16 * 1024 * 1024
    static let maxPreviewBytes = 32 * 1024 * 1024

    /// Raw PNG bytes of `preview.png`.
    public static func previewPNGData(at url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()

        // End of central directory record: last 22 bytes + up to 64 KiB of comment.
        // Scan backwards for an EOCD whose declared comment length matches EOF so a fake
        // `PK\x05\x06` signature embedded inside a ZIP comment cannot shadow the real record.
        let tailLength = min(fileSize, 22 + 65_535)
        try handle.seek(toOffset: fileSize - tailLength)
        let tail = try handle.read(upToCount: Int(tailLength)) ?? Data()
        guard let eocd = locateEOCD(in: tail) else {
            throw ReadError.notAZipArchive
        }
        let entryCount = Int(le16(tail, eocd + 10))
        let cdSize = Int(le32(tail, eocd + 12))
        let cdOffset = UInt64(le32(tail, eocd + 16))
        guard cdSize <= maxCentralDirectoryBytes, cdOffset + UInt64(cdSize) <= fileSize else {
            throw ReadError.truncated
        }
        try handle.seek(toOffset: cdOffset)
        let cd = try handle.read(upToCount: cdSize) ?? Data()
        guard cd.count == cdSize else { throw ReadError.truncated }

        var cursor = 0
        for _ in 0..<entryCount {
            guard cursor + 46 <= cd.count, le32(cd, cursor) == 0x0201_4B50 else { throw ReadError.truncated }
            let method = le16(cd, cursor + 10)
            let compressedSize = Int(le32(cd, cursor + 20))
            let nameLength = Int(le16(cd, cursor + 28))
            let extraLength = Int(le16(cd, cursor + 30))
            let commentLength = Int(le16(cd, cursor + 32))
            let localOffset = UInt64(le32(cd, cursor + 42))
            let entryEnd = cursor + 46 + nameLength + extraLength + commentLength
            guard entryEnd <= cd.count else { throw ReadError.truncated }
            let name = String(decoding: cd[cd.startIndex + cursor + 46 ..< cd.startIndex + cursor + 46 + nameLength], as: UTF8.self)
            cursor = entryEnd
            guard name == previewEntryName else { continue }

            guard method == 0 else { throw ReadError.unsupportedCompression(method) }
            guard compressedSize <= maxPreviewBytes, localOffset + 30 <= fileSize else { throw ReadError.truncated }
            try handle.seek(toOffset: localOffset)
            let local = try handle.read(upToCount: 30) ?? Data()
            guard local.count == 30, le32(local, 0) == 0x0403_4B50 else { throw ReadError.truncated }
            let dataOffset = localOffset + 30 + UInt64(le16(local, 26)) + UInt64(le16(local, 28))
            guard dataOffset + UInt64(compressedSize) <= fileSize else { throw ReadError.truncated }
            try handle.seek(toOffset: dataOffset)
            let png = try handle.read(upToCount: compressedSize) ?? Data()
            guard png.count == compressedSize else { throw ReadError.truncated }
            return png
        }
        throw ReadError.previewMissing
    }

    /// Decoded preview image (keeps its embedded Display P3 profile) without ImageIO cache retention.
    public static func previewImage(at url: URL) throws -> CGImage {
        let data = try previewPNGData(at: url)
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        let imageOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary),
              let image = CGImageSourceCreateImageAtIndex(source, 0, imageOptions as CFDictionary)
        else {
            throw ReadError.undecodableImage
        }
        return image
    }

    /// Decodes `preview.png` directly downscaled to fit within `maxPixelSize × maxPixelSize`
    /// (preserving aspect ratio, never upscaling, and avoiding ImageIO decoded-buffer caching),
    /// keeping Quick Look `.appex` memory usage bounded even for large embedded previews.
    public static func thumbnailImage(at url: URL, maxPixelSize: Int) throws -> CGImage {
        let data = try previewPNGData(at: url)
        let clampedMaxPixel = max(1, maxPixelSize)
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            throw ReadError.undecodableImage
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: clampedMaxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        if let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) {
            return thumb
        }
        let fallbackOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false,
            kCGImageSourceShouldCacheImmediately: false,
        ]
        guard let image = CGImageSourceCreateImageAtIndex(source, 0, fallbackOptions as CFDictionary) else {
            throw ReadError.undecodableImage
        }
        return image
    }

    /// Largest size with the image's aspect ratio that fits in `maximum` without upscaling past
    /// the image's native dimensions, clamping extreme aspect ratios to at least 1×1 px.
    public static func fittedSize(for image: CGSize, in maximum: CGSize) -> CGSize {
        guard image.width.isFinite, image.height.isFinite,
              maximum.width.isFinite, maximum.height.isFinite,
              image.width > 0, image.height > 0,
              maximum.width > 0, maximum.height > 0 else {
            return maximum
        }
        let scale = min(1.0, min(maximum.width / image.width, maximum.height / image.height))
        let maxW = max(1.0, maximum.width.rounded(.down))
        let maxH = max(1.0, maximum.height.rounded(.down))
        let width = min(maxW, max(1.0, (image.width * scale).rounded()))
        let height = min(maxH, max(1.0, (image.height * scale).rounded()))
        return CGSize(width: width, height: height)
    }

    private static func locateEOCD(in tail: Data) -> Int? {
        guard tail.count >= 22 else { return nil }
        var i = tail.count - 22
        while i >= 0 {
            let b = tail.startIndex + i
            if tail[b] == 0x50, tail[b + 1] == 0x4B, tail[b + 2] == 0x05, tail[b + 3] == 0x06 {
                let commentLength = Int(le16(tail, i + 20))
                if i + 22 + commentLength == tail.count {
                    return i
                }
            }
            i -= 1
        }
        return nil
    }

    private static func le16(_ d: Data, _ i: Int) -> UInt16 {
        let b = d.startIndex + i
        return UInt16(d[b]) | (UInt16(d[b + 1]) << 8)
    }

    private static func le32(_ d: Data, _ i: Int) -> UInt32 {
        let b = d.startIndex + i
        return UInt32(d[b]) | (UInt32(d[b + 1]) << 8) | (UInt32(d[b + 2]) << 16) | (UInt32(d[b + 3]) << 24)
    }
}
