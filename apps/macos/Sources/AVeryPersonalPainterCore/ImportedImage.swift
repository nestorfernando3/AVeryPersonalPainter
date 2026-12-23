import CoreGraphics
import Foundation
import ImageIO

/// Decoded picture ready for `engine_import_image_layer`: Display P3, 8 bits, straight alpha.
public struct ImportedImage: Sendable {
    public enum Source: Sendable {
        case file(URL)
        case data(Data)
    }

    public let width: Int
    public let height: Int
    public let rgba: Data

    /// Decode with the orientation applied, at most `maxSide` pixels a side.
    public static func decode(_ source: Source, maxSide: Int) -> ImportedImage? {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        let imageSource: CGImageSource? = switch source {
        case .file(let url): CGImageSourceCreateWithURL(url as CFURL, options)
        case .data(let data): CGImageSourceCreateWithData(data as CFData, options)
        }
        let thumbnail = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxSide,
        ] as [CFString: Any] as CFDictionary
        guard let imageSource,
              let image = CGImageSourceCreateThumbnailAtIndex(imageSource, 0, thumbnail),
              let space = CGColorSpace(name: CGColorSpace.displayP3) else { return nil }
        let (width, height) = (image.width, image.height)
        var pixels = Data(count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width * 4, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            // The engine takes straight alpha.
            let bytes = raw.bindMemory(to: UInt8.self)
            for pixel in stride(from: 0, to: bytes.count, by: 4) {
                let alpha = Int(bytes[pixel + 3])
                guard alpha > 0, alpha < 255 else { continue }
                for channel in pixel..<pixel + 3 {
                    bytes[channel] = UInt8(min((Int(bytes[channel]) * 255 + alpha / 2) / alpha, 255))
                }
            }
            return true
        }
        return drawn ? ImportedImage(width: width, height: height, rgba: pixels) : nil
    }

    /// Where the engine lays the image: centred and scaled to fit the sheet.
    public func placement(in canvas: CGSize) -> CGRect {
        let scale = min(canvas.width / CGFloat(width), canvas.height / CGFloat(height))
        let size = CGSize(width: CGFloat(width) * scale, height: CGFloat(height) * scale)
        return CGRect(
            x: ((canvas.width - size.width) / 2).rounded(),
            y: ((canvas.height - size.height) / 2).rounded(),
            width: size.width,
            height: size.height
        )
    }
}
