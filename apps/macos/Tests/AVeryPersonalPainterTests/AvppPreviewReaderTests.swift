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

    /// Minimal STORE zip with one entry and optional ZIP comment.
    private func storedZip(
        name: String,
        payload: [UInt8],
        method: UInt16 = 0,
        comment: [UInt8] = []
    ) -> [UInt8] {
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
        eocd += le32(UInt32(central.count)) + le32(UInt32(local.count)) + le16(UInt16(comment.count)) + comment
        return local + central + eocd
    }

    private func writeLE32(_ value: UInt32, into bytes: inout [UInt8], at offset: Int) {
        for i in 0..<4 {
            bytes[offset + i] = UInt8((value >> (8 * i)) & 0xFF)
        }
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

    @Test("Adversarial ZIP structures (truncated EOCD/CD, out-of-bounds offsets, size caps, bad signatures, fake EOCD in comment)")
    func adversarialZipCorpusFailsCleanlyOrRecoversRealEOCD() throws {
        // 1. Empty file
        let empty = try temporaryFile([])
        defer { try? FileManager.default.removeItem(at: empty) }
        #expect(throws: AvppPreviewReader.ReadError.notAZipArchive) {
            try AvppPreviewReader.previewPNGData(at: empty)
        }

        // 2. Truncated EOCD (< 22 bytes)
        let truncatedEOCD = try temporaryFile([0x50, 0x4B, 0x05, 0x06, 0x00, 0x00, 0x00])
        defer { try? FileManager.default.removeItem(at: truncatedEOCD) }
        #expect(throws: AvppPreviewReader.ReadError.notAZipArchive) {
            try AvppPreviewReader.previewPNGData(at: truncatedEOCD)
        }

        let validBytes = storedZip(name: "preview.png", payload: [0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4])
        let eocdOffset = validBytes.count - 22

        // 3. cdOffset + cdSize > fileSize
        var badCDOffset = validBytes
        writeLE32(UInt32(validBytes.count + 1024), into: &badCDOffset, at: eocdOffset + 16)
        let badCDOffsetURL = try temporaryFile(badCDOffset)
        defer { try? FileManager.default.removeItem(at: badCDOffsetURL) }
        #expect(throws: AvppPreviewReader.ReadError.truncated) {
            try AvppPreviewReader.previewPNGData(at: badCDOffsetURL)
        }

        // 4. cdSize > maxCentralDirectoryBytes
        var oversizedCD = validBytes
        writeLE32(UInt32(AvppPreviewReader.maxCentralDirectoryBytes + 1), into: &oversizedCD, at: eocdOffset + 12)
        let oversizedCDURL = try temporaryFile(oversizedCD)
        defer { try? FileManager.default.removeItem(at: oversizedCDURL) }
        #expect(throws: AvppPreviewReader.ReadError.truncated) {
            try AvppPreviewReader.previewPNGData(at: oversizedCDURL)
        }

        // 5. Invalid central directory entry signature (corrupt PK\x01\x02)
        let localSize = 30 + "preview.png".utf8.count + 8
        var badCDSig = validBytes
        badCDSig[localSize] = 0xFF
        let badCDSigURL = try temporaryFile(badCDSig)
        defer { try? FileManager.default.removeItem(at: badCDSigURL) }
        #expect(throws: AvppPreviewReader.ReadError.truncated) {
            try AvppPreviewReader.previewPNGData(at: badCDSigURL)
        }

        // 6. Invalid local file header signature (corrupt PK\x03\x04)
        var badLocalSig = validBytes
        badLocalSig[0] = 0x00
        let badLocalSigURL = try temporaryFile(badLocalSig)
        defer { try? FileManager.default.removeItem(at: badLocalSigURL) }
        #expect(throws: AvppPreviewReader.ReadError.truncated) {
            try AvppPreviewReader.previewPNGData(at: badLocalSigURL)
        }

        // 7. compressedSize > maxPreviewBytes
        var oversizedPreview = validBytes
        writeLE32(UInt32(AvppPreviewReader.maxPreviewBytes + 1), into: &oversizedPreview, at: localSize + 20)
        let oversizedPreviewURL = try temporaryFile(oversizedPreview)
        defer { try? FileManager.default.removeItem(at: oversizedPreviewURL) }
        #expect(throws: AvppPreviewReader.ReadError.truncated) {
            try AvppPreviewReader.previewPNGData(at: oversizedPreviewURL)
        }

        // 8. ZIP comment containing a fake PK\x05\x06 signature + 22 bytes of noise must still locate the real EOCD
        let fakeSignatureComment: [UInt8] = [0x50, 0x4B, 0x05, 0x06] + Array(repeating: 0xAA, count: 24)
        let payload: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        let commentedZip = try temporaryFile(
            storedZip(name: "preview.png", payload: payload, comment: fakeSignatureComment)
        )
        defer { try? FileManager.default.removeItem(at: commentedZip) }
        #expect(try AvppPreviewReader.previewPNGData(at: commentedZip) == Data(payload))
    }

    @Test("Deterministic byte-mutation sweep over a valid ZIP never crashes and throws only typed ReadError")
    func deterministicMutationSweepNeverTraps() throws {
        let base = storedZip(name: "preview.png", payload: Array(repeating: 0x42, count: 32))
        var state: UInt64 = 0xA7DD_2026_0014_BEEF
        func nextUInt64() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        for iteration in 0..<64 {
            var mutated = base
            if iteration % 4 == 0 {
                let cut = Int(nextUInt64() % UInt64(max(mutated.count, 1)))
                mutated = Array(mutated.prefix(cut))
            } else {
                let flips = 1 + Int(nextUInt64() % 4)
                for _ in 0..<flips {
                    let idx = Int(nextUInt64() % UInt64(mutated.count))
                    mutated[idx] ^= UInt8(truncatingIfNeeded: nextUInt64() | 1)
                }
            }
            let url = try temporaryFile(mutated)
            defer { try? FileManager.default.removeItem(at: url) }
            do {
                _ = try AvppPreviewReader.previewPNGData(at: url)
            } catch is AvppPreviewReader.ReadError {
                // Expected typed rejection on malformed input.
            } catch {
                Issue.record("Unexpected non-ReadError on mutation \(iteration): \(error)")
            }
        }
    }

    @Test("Thumbnail size keeps aspect ratio, clamps extreme ratios to >= 1 px, and never upscales")
    func fittedSizeKeepsAspectClampsExtremesAndNeverUpscales() {
        let fitted = AvppPreviewReader.fittedSize(
            for: CGSize(width: 512, height: 362),
            in: CGSize(width: 256, height: 256)
        )
        #expect(fitted == CGSize(width: 256, height: 181))

        // Extreme aspect ratios must never round either axis down to 0 px.
        let ultraTall = AvppPreviewReader.fittedSize(
            for: CGSize(width: 1, height: 10_000),
            in: CGSize(width: 128, height: 128)
        )
        #expect(ultraTall.width >= 1 && ultraTall.height == 128)

        let ultraWide = AvppPreviewReader.fittedSize(
            for: CGSize(width: 10_000, height: 1),
            in: CGSize(width: 128, height: 128)
        )
        #expect(ultraWide.width == 128 && ultraWide.height >= 1)

        // Images smaller than the requested thumbnail box must never be upscaled.
        let small = AvppPreviewReader.fittedSize(
            for: CGSize(width: 64, height: 48),
            in: CGSize(width: 256, height: 256)
        )
        #expect(small == CGSize(width: 64, height: 48))
    }
}
