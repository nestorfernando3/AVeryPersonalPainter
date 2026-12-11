import CoreGraphics
import Foundation
import Testing
@testable import AVeryPersonalPainterCore

/// The Quick Look Thumbnail extension compiles `AvppPreviewReader.swift` verbatim, so its
/// behaviour on malformed input is covered here without a GPU.
@Suite("AvppPreviewReader (Quick Look thumbnail source)")
struct AvppPreviewReaderTests {
    private func temporaryFile(_ bytes: [UInt8]) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("avpp-preview-reader-\(UUID().uuidString).avpp")
        try Data(bytes).write(to: url)
        return url
    }

    /// Minimal STORE zip with one entry.
    private func storedZip(name: String, payload: [UInt8], method: UInt16 = 0) -> [UInt8] {
        func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8(v >> 8)] }
        func le32(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * $0)) & 0xFF) } }
        let nameBytes = Array(name.utf8)
        var local: [UInt8] = le32(0x0403_4B50) + le16(20) + le16(0) + le16(method) + le16(0) + le16(0)
        local += le32(0) + le32(UInt32(payload.count)) + le32(UInt32(payload.count))
        local += le16(UInt16(nameBytes.count)) + le16(0) + nameBytes + payload
        var central: [UInt8] = le32(0x0201_4B50) + le16(20) + le16(20) + le16(0) + le16(method)
        central += le16(0) + le16(0) + le32(0) + le32(UInt32(payload.count)) + le32(UInt32(payload.count))
        central += le16(UInt16(nameBytes.count)) + le16(0) + le16(0) + le16(0) + le16(0) + le32(0) + le32(0)
        central += nameBytes
        var eocd: [UInt8] = le32(0x0605_4B50) + le16(0) + le16(0) + le16(1) + le16(1)
        eocd += le32(UInt32(central.count)) + le32(UInt32(local.count)) + le16(0)
        return local + central + eocd
    }

    @Test("Non-zip, missing preview and compressed preview fail with typed errors")
    func malformedInputsFailCleanly() throws {
        let notZip = try temporaryFile(Array("hello, not a zip".utf8))
        defer { try? FileManager.default.removeItem(at: notZip) }
        #expect(throws: AvppPreviewReader.ReadError.notAZipArchive) {
            try AvppPreviewReader.previewPNGData(at: notZip)
        }

        let noPreview = try temporaryFile(storedZip(name: "manifest.json", payload: Array("{}".utf8)))
        defer { try? FileManager.default.removeItem(at: noPreview) }
        #expect(throws: AvppPreviewReader.ReadError.previewMissing) {
            try AvppPreviewReader.previewPNGData(at: noPreview)
        }

        let deflated = try temporaryFile(storedZip(name: "preview.png", payload: [1, 2, 3], method: 8))
        defer { try? FileManager.default.removeItem(at: deflated) }
        #expect(throws: AvppPreviewReader.ReadError.unsupportedCompression(8)) {
            try AvppPreviewReader.previewPNGData(at: deflated)
        }

        let garbage = try temporaryFile(storedZip(name: "preview.png", payload: [9, 9, 9]))
        defer { try? FileManager.default.removeItem(at: garbage) }
        #expect(try AvppPreviewReader.previewPNGData(at: garbage) == Data([9, 9, 9]))
        #expect(throws: AvppPreviewReader.ReadError.undecodableImage) {
            try AvppPreviewReader.previewImage(at: garbage)
        }
    }

    @Test("Thumbnail size keeps the sheet aspect ratio inside Quick Look's requested box")
    func fittedSizeKeepsAspect() {
        let fitted = AvppPreviewReader.fittedSize(
            for: CGSize(width: 512, height: 362),
            in: CGSize(width: 256, height: 256)
        )
        #expect(fitted == CGSize(width: 256, height: 181))
    }
}
