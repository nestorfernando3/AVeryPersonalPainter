import CryptoKit
import Darwin
import Foundation
import os

private let autosaveLogger = Logger(
    subsystem: "org.averypersonalpainter.AVeryPersonalPainter",
    category: "AutosaveManager"
)

/// Manages crash-safe atomic periodic autosave snapshots keyed per document/session at:
/// `~/Library/Application Support/AVeryPersonalPainter/Autosave/recovery-<documentKey>.avpp`,
/// while maintaining backward detection of legacy single-file `recovery.avpp`.
public final class AutosaveManager {
    public static let recoveryFilename: String = "recovery.avpp"
    public static let tempRecoveryFilename: String = "recovery.avpp.tmp"
    public static let perDocumentPrefix: String = "recovery-"
    public static let recoveryExtension: String = ".avpp"

    public let recoveryDirectory: URL
    public private(set) var documentKey: String

    /// Per-document/session crash-recovery snapshot path.
    public var recoveryFileURL: URL {
        recoveryFileURL(forKey: documentKey)
    }

    /// Legacy single global recovery path from older builds, kept for backward detection.
    public var legacyRecoveryFileURL: URL {
        recoveryDirectory.appendingPathComponent(Self.recoveryFilename, isDirectory: false)
    }

    public var tempRecoveryFileURL: URL {
        recoveryDirectory.appendingPathComponent(
            "\(Self.perDocumentPrefix)\(documentKey)\(Self.recoveryExtension).tmp",
            isDirectory: false
        )
    }

    public init(recoveryDirectory: URL? = nil, documentKey: String? = nil) {
        if let customDir = recoveryDirectory {
            self.recoveryDirectory = customDir
        } else {
            let appSupport = FileManager.default
                .urls(for: .applicationSupportDirectory, in: .userDomainMask)
                .first ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support", isDirectory: true)
            self.recoveryDirectory = appSupport
                .appendingPathComponent("AVeryPersonalPainter", isDirectory: true)
                .appendingPathComponent("Autosave", isDirectory: true)
        }
        if let documentKey {
            self.documentKey = Self.sanitizedDocumentKey(documentKey)
        } else {
            self.documentKey = Self.makeSessionDocumentKey()
        }
    }

    /// Generates a unique per-session key for unsaved/untitled documents.
    public static func makeSessionDocumentKey() -> String {
        "session-\(UUID().uuidString.lowercased())"
    }

    /// Derives a deterministic, filename-safe key for a saved `.avpp` URL, or a fresh session key if `nil`.
    public static func documentKey(for documentURL: URL?) -> String {
        guard let url = documentURL else {
            return makeSessionDocumentKey()
        }
        let path = url.standardizedFileURL.path
        let digest = SHA256.hash(data: Data(path.utf8))
        let hex = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return "doc-\(hex)"
    }

    public static func sanitizedDocumentKey(_ raw: String) -> String {
        let allowed = raw.unicodeScalars.filter { scalar in
            CharacterSet.alphanumerics.contains(scalar) || scalar == "-" || scalar == "_"
        }
        let cleaned = String(String.UnicodeScalarView(allowed))
        return cleaned.isEmpty ? makeSessionDocumentKey() : cleaned
    }

    public func recoveryFileURL(forKey key: String) -> URL {
        let safeKey = Self.sanitizedDocumentKey(key)
        return recoveryDirectory.appendingPathComponent(
            "\(Self.perDocumentPrefix)\(safeKey)\(Self.recoveryExtension)",
            isDirectory: false
        )
    }

    /// Re-keys autosave storage for a newly opened, saved, or created document.
    public func bindToDocument(url: URL?) {
        documentKey = Self.documentKey(for: url)
    }

    /// Explicitly assigns a sanitized document/session key.
    public func setDocumentKey(_ key: String) {
        documentKey = Self.sanitizedDocumentKey(key)
    }

    /// Returns all non-empty recoverable `.avpp` snapshots (both per-document `recovery-*.avpp`
    /// and legacy `recovery.avpp`), sorted most-recently-modified first.
    public func allRecoverableSnapshotURLs() -> [URL] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: recoveryDirectory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var candidates: [(url: URL, modified: Date)] = []
        for url in entries {
            let name = url.lastPathComponent
            let isLegacy = name == Self.recoveryFilename
            let isPerDocument = name.hasPrefix(Self.perDocumentPrefix)
                && name.hasSuffix(Self.recoveryExtension)
                && name.count > (Self.perDocumentPrefix.count + Self.recoveryExtension.count)
            guard isLegacy || isPerDocument else { continue }

            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize,
                  size > 0 else {
                continue
            }
            candidates.append((url: url, modified: values.contentModificationDate ?? .distantPast))
        }

        candidates.sort { lhs, rhs in
            if lhs.modified != rhs.modified {
                return lhs.modified > rhs.modified
            }
            return lhs.url.lastPathComponent < rhs.url.lastPathComponent
        }
        return candidates.map(\.url)
    }

    /// Most recent recoverable snapshot URL on disk (per-document or legacy `recovery.avpp`), if any.
    public var activeRecoverySnapshotURL: URL? {
        allRecoverableSnapshotURLs().first
    }

    /// Returns `true` when any non-empty crash-recovery `.avpp` snapshot (per-document or legacy) exists.
    public var hasRecoverySnapshot: Bool {
        activeRecoverySnapshotURL != nil
    }

    /// Returns `true` when the active document/session itself has a non-empty recovery snapshot on disk.
    public var hasCurrentDocumentRecoverySnapshot: Bool {
        isNonEmptyFile(at: recoveryFileURL)
    }

    /// Modification timestamp of the newest existing crash-recovery snapshot, if any.
    public var recoveryTimestamp: Date? {
        guard let url = activeRecoverySnapshotURL else { return nil }
        return recoveryTimestamp(for: url)
    }

    public func recoveryTimestamp(for url: URL) -> Date? {
        guard isNonEmptyFile(at: url),
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return nil
        }
        return attrs[.modificationDate] as? Date
    }

    /// Atomically writes a crash-recovery `.avpp` snapshot for the active document/session using
    /// the provided writer closure (typically `{ path in engineBridge.saveAvpp(path: path) }`),
    /// then `fsync`s the parent autosave directory so the rename is durable across power loss.
    @discardableResult
    public func writeRecoveryAtomically(using writer: (String) -> Bool) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: recoveryDirectory, withIntermediateDirectories: true)
        } catch {
            autosaveLogger.error("Failed to create autosave directory: \(error.localizedDescription, privacy: .public)")
            return false
        }

        let targetURL = recoveryFileURL
        let tempURL = tempRecoveryFileURL
        try? fm.removeItem(at: tempURL)

        let wrote = writer(tempURL.path)
        guard wrote, fm.fileExists(atPath: tempURL.path) else {
            try? fm.removeItem(at: tempURL)
            autosaveLogger.error("Autosave writer failed for \(tempURL.path, privacy: .public)")
            return false
        }

        do {
            if fm.fileExists(atPath: targetURL.path) {
                _ = try fm.replaceItemAt(targetURL, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: targetURL)
            }
            Self.syncDirectory(recoveryDirectory)
            autosaveLogger.debug("Crash-safe autosave updated at \(targetURL.path, privacy: .public)")
            return true
        } catch {
            try? fm.removeItem(at: tempURL)
            autosaveLogger.error("Failed to atomically promote autosave file: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Removes the crash-recovery snapshot (and stale temporary file) for the current document/session
    /// without disturbing snapshots belonging to other documents.
    public func clearRecovery() {
        clearSnapshot(at: recoveryFileURL)
        removeIfExists(tempRecoveryFileURL)
    }

    /// Removes a specific recovery snapshot (and its sibling `.tmp` file if present).
    public func clearSnapshot(at url: URL) {
        Self.removeSnapshotFiles(at: [url], inside: recoveryDirectory)
    }

    /// Offloads deletion of recovery snapshots and sibling `.tmp` files off the caller's actor
    /// using only `Sendable` `URL` values so `AutosaveManager` never crosses actor domains.
    public nonisolated static func clearSnapshotsOffMain(_ urls: [URL], inside directory: URL) async {
        removeSnapshotFiles(at: urls, inside: directory)
    }

    /// Offloads directory scan for the newest recoverable snapshot + timestamp off the caller's actor.
    public nonisolated static func activeRecoverySnapshotInfoOffMain(
        in directory: URL
    ) async -> (url: URL, timestamp: Date?)? {
        await findNewestSnapshotInfoAsync(in: directory)
    }

    /// Removes a legacy single-file `recovery.avpp` (and `recovery.avpp.tmp`) if present.
    public func clearLegacyRecovery() {
        removeIfExists(legacyRecoveryFileURL)
        removeIfExists(recoveryDirectory.appendingPathComponent(Self.tempRecoveryFilename, isDirectory: false))
    }

    private nonisolated static func removeSnapshotFiles(at urls: [URL], inside directory: URL) {
        let standardizedDir = directory.standardizedFileURL.path
        let fm = FileManager.default
        for url in urls {
            let standardizedTarget = url.standardizedFileURL
            guard standardizedTarget.deletingLastPathComponent().path == standardizedDir else {
                continue
            }
            if fm.fileExists(atPath: standardizedTarget.path) {
                try? fm.removeItem(at: standardizedTarget)
            }
            let siblingTemp = standardizedTarget.appendingPathExtension("tmp")
            if fm.fileExists(atPath: siblingTemp.path) {
                try? fm.removeItem(at: siblingTemp)
            }
        }
    }

    private nonisolated static func findNewestSnapshotInfoAsync(
        in directory: URL
    ) async -> (url: URL, timestamp: Date?)? {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        var newest: (url: URL, modified: Date)?
        for url in entries {
            let name = url.lastPathComponent
            let isLegacy = name == Self.recoveryFilename
            let isPerDocument = name.hasPrefix(Self.perDocumentPrefix)
                && name.hasSuffix(Self.recoveryExtension)
                && name.count > (Self.perDocumentPrefix.count + Self.recoveryExtension.count)
            guard isLegacy || isPerDocument else { continue }

            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize,
                  size > 0 else {
                continue
            }
            let modified = values.contentModificationDate ?? .distantPast
            if let current = newest {
                if modified > current.modified || (modified == current.modified && name < current.url.lastPathComponent) {
                    newest = (url: url, modified: modified)
                }
            } else {
                newest = (url: url, modified: modified)
            }
        }
        guard let newest else { return nil }
        return (newest.url, newest.modified == .distantPast ? nil : newest.modified)
    }

    private func isNonEmptyFile(at url: URL) -> Bool {
        let path = url.path
        guard FileManager.default.fileExists(atPath: path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? NSNumber else {
            return false
        }
        return size.int64Value > 0
    }

    private func removeIfExists(_ url: URL) {
        let fm = FileManager.default
        if fm.fileExists(atPath: url.path) {
            try? fm.removeItem(at: url)
        }
    }

    private static func syncDirectory(_ directoryURL: URL) {
        let fd = open(directoryURL.path, O_RDONLY)
        guard fd >= 0 else { return }
        defer { close(fd) }
        _ = fsync(fd)
    }
}
