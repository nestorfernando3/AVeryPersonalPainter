import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation
import ImageIO

/// Encodes the chronological PNG frames written by `engine_export_timelapse_frames`
/// (`frame_00000.png` … `frame_{n-1}.png`, sRGB) into an H.264 QuickTime movie with AVFoundation.
///
/// Runs synchronously on the caller's thread (the background `EngineFileIOActor`); nothing here
/// touches the engine or the open document.
public enum TimelapseMovieWriter {
    public struct Options: Sendable, Equatable {
        /// Playback rate of the history steps.
        public var framesPerSecond: Int32
        /// How long the finished painting stays on screen at the end.
        public var holdFinalFrameSeconds: Double

        public init(framesPerSecond: Int32 = 8, holdFinalFrameSeconds: Double = 2.0) {
            self.framesPerSecond = max(1, framesPerSecond)
            self.holdFinalFrameSeconds = max(0, holdFinalFrameSeconds)
        }
    }

    public enum WriterError: Error, LocalizedError, Equatable {
        case noFrames
        case unreadableFrame(String)
        case writerFailed(String)

        public var errorDescription: String? {
            switch self {
            case .noFrames:
                StudioL10n.string("El historial no tiene pasos para el time-lapse.")
            case .unreadableFrame(let name):
                StudioL10n.string("No se pudo leer el fotograma \(name).")
            case .writerFailed(let detail):
                StudioL10n.string("AVFoundation no pudo escribir el vídeo: \(detail)")
            }
        }
    }

    /// Chronological frame file name, matching the engine's `timelapse_frame_name`.
    public static func frameName(_ index: Int) -> String {
        String(format: "frame_%05d.png", index)
    }

    public static func encode(
        frameDirectory: URL,
        frameCount: Int,
        width: Int,
        height: Int,
        to movieURL: URL,
        options: Options = Options()
    ) throws {
        guard frameCount > 0, width > 0, height > 0 else { throw WriterError.noFrames }
        try? FileManager.default.removeItem(at: movieURL)

        let writer: AVAssetWriter
        do {
            writer = try AVAssetWriter(outputURL: movieURL, fileType: .mov)
        } catch {
            throw WriterError.writerFailed(error.localizedDescription)
        }
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
        ]
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferCGImageCompatibilityKey as String: true,
                kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
            ]
        )
        guard writer.canAdd(input) else { throw WriterError.writerFailed("cannot add video input") }
        writer.add(input)
        guard writer.startWriting() else {
            throw WriterError.writerFailed(writer.error?.localizedDescription ?? "startWriting")
        }
        writer.startSession(atSourceTime: .zero)

        let fps = options.framesPerSecond
        var lastBuffer: CVPixelBuffer?
        for index in 0..<frameCount {
            let url = frameDirectory.appendingPathComponent(frameName(index))
            let buffer = try pixelBuffer(for: url, adaptor: adaptor, width: width, height: height)
            try append(buffer, at: CMTime(value: CMTimeValue(index), timescale: fps), input: input, adaptor: adaptor, writer: writer)
            lastBuffer = buffer
        }
        // Hold the finished painting: one extra sample at the end of the hold interval.
        let holdFrames = Int64((options.holdFinalFrameSeconds * Double(fps)).rounded())
        if holdFrames > 0, let lastBuffer {
            try append(
                lastBuffer,
                at: CMTime(value: CMTimeValue(Int64(frameCount - 1) + holdFrames), timescale: fps),
                input: input,
                adaptor: adaptor,
                writer: writer
            )
        }

        input.markAsFinished()
        let endFrames = Int64(frameCount) + max(holdFrames, 0)
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(endFrames), timescale: fps))
        let done = DispatchSemaphore(value: 0)
        writer.finishWriting { done.signal() }
        done.wait()
        guard writer.status == .completed else {
            throw WriterError.writerFailed(writer.error?.localizedDescription ?? "status \(writer.status.rawValue)")
        }
    }

    private static func append(
        _ buffer: CVPixelBuffer,
        at time: CMTime,
        input: AVAssetWriterInput,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        writer: AVAssetWriter
    ) throws {
        while !input.isReadyForMoreMediaData {
            if writer.status == .failed {
                throw WriterError.writerFailed(writer.error?.localizedDescription ?? "failed")
            }
            Thread.sleep(forTimeInterval: 0.002)
        }
        guard adaptor.append(buffer, withPresentationTime: time) else {
            throw WriterError.writerFailed(writer.error?.localizedDescription ?? "append failed")
        }
    }

    private static func pixelBuffer(
        for url: URL,
        adaptor: AVAssetWriterInputPixelBufferAdaptor,
        width: Int,
        height: Int
    ) throws -> CVPixelBuffer {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else {
            throw WriterError.unreadableFrame(url.lastPathComponent)
        }
        var maybeBuffer: CVPixelBuffer?
        if let pool = adaptor.pixelBufferPool {
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &maybeBuffer)
        }
        if maybeBuffer == nil {
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &maybeBuffer)
        }
        guard let buffer = maybeBuffer else { throw WriterError.writerFailed("pixel buffer allocation") }
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)

        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer),
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else {
            throw WriterError.writerFailed("bitmap context")
        }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return buffer
    }
}
