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
        let tailLength = min(fileSize, 22 + 65_535)
        try handle.seek(toOffset: fileSize - tailLength)
        let tail = try handle.read(upToCount: Int(tailLength)) ?? Data()
        guard let eocd = lastIndex(of: [0x50, 0x4B, 0x05, 0x06], in: tail), eocd + 22 <= tail.count else {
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
            guard cursor + 46 + nameLength <= cd.count else { throw ReadError.truncated }
            let name = String(decoding: cd[cd.startIndex + cursor + 46 ..< cd.startIndex + cursor + 46 + nameLength], as: UTF8.self)
            cursor += 46 + nameLength + extraLength + commentLength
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

    /// Decoded preview image (keeps its embedded Display P3 profile).
    public static func previewImage(at url: URL) throws -> CGImage {
        let data = try previewPNGData(at: url)
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw ReadError.undecodableImage
        }
        return image
    }

    /// Largest size with the image's aspect ratio that fits in `maximum` (never upscales past it).
    public static func fittedSize(for image: CGSize, in maximum: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0, maximum.width > 0, maximum.height > 0 else {
            return maximum
        }
        let scale = min(maximum.width / image.width, maximum.height / image.height)
        return CGSize(width: (image.width * scale).rounded(), height: (image.height * scale).rounded())
    }

    private static func le16(_ d: Data, _ i: Int) -> UInt16 {
        let b = d.startIndex + i
        return UInt16(d[b]) | (UInt16(d[b + 1]) << 8)
    }

    private static func le32(_ d: Data, _ i: Int) -> UInt32 {
        let b = d.startIndex + i
        return UInt32(d[b]) | (UInt32(d[b + 1]) << 8) | (UInt32(d[b + 2]) << 16) | (UInt32(d[b + 3]) << 24)
    }

    private static func lastIndex(of signature: [UInt8], in data: Data) -> Int? {
        guard data.count >= signature.count else { return nil }
        var i = data.count - signature.count
        while i >= 0 {
            let b = data.startIndex + i
            if data[b] == signature[0], data[b + 1] == signature[1], data[b + 2] == signature[2], data[b + 3] == signature[3] {
                return i
            }
            i -= 1
        }
        return nil
    }
}
