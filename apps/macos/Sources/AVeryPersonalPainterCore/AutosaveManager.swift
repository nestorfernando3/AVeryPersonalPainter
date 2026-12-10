import Foundation
import os

private let autosaveLogger = Logger(
    subsystem: "org.averypersonalpainter.AVeryPersonalPainter",
    category: "AutosaveManager"
)

/// Manages crash-safe atomic periodic autosave at:
/// `~/Library/Application Support/AVeryPersonalPainter/Autosave/recovery.avpp`.
public final class AutosaveManager {
    public static let recoveryFilename: String = "recovery.avpp"
    public static let tempRecoveryFilename: String = "recovery.avpp.tmp"

    public let recoveryDirectory: URL
    public var recoveryFileURL: URL {
        recoveryDirectory.appendingPathComponent(Self.recoveryFilename, isDirectory: false)
    }

    private var tempRecoveryFileURL: URL {
        recoveryDirectory.appendingPathComponent(Self.tempRecoveryFilename, isDirectory: false)
    }

    public init(recoveryDirectory: URL? = nil) {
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
    }

    /// Returns `true` when a non-empty crash-recovery `.avpp` snapshot is present on disk.
    public var hasRecoverySnapshot: Bool {
        let path = recoveryFileURL.path
        guard FileManager.default.fileExists(atPath: path),
              let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? NSNumber else {
            return false
        }
        return size.int64Value > 0
    }

    /// Modification timestamp of the existing crash-recovery snapshot, if any.
    public var recoveryTimestamp: Date? {
        guard hasRecoverySnapshot,
              let attrs = try? FileManager.default.attributesOfItem(atPath: recoveryFileURL.path) else {
            return nil
        }
        return attrs[.modificationDate] as? Date
    }

    /// Atomically writes a crash-recovery `.avpp` snapshot using the provided writer closure
    /// (typically `{ path in engineBridge.saveAvpp(path: path) }`).
    @discardableResult
    public func writeRecoveryAtomically(using writer: (String) -> Bool) -> Bool {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: recoveryDirectory, withIntermediateDirectories: true)
        } catch {
            autosaveLogger.error("Failed to create autosave directory: \(error.localizedDescription, privacy: .public)")
            return false
        }

        let tempURL = tempRecoveryFileURL
        try? fm.removeItem(at: tempURL)

        let wrote = writer(tempURL.path)
        guard wrote, fm.fileExists(atPath: tempURL.path) else {
            try? fm.removeItem(at: tempURL)
            autosaveLogger.error("Autosave writer failed for \(tempURL.path, privacy: .public)")
            return false
        }

        do {
            if fm.fileExists(atPath: recoveryFileURL.path) {
                _ = try fm.replaceItemAt(recoveryFileURL, withItemAt: tempURL)
            } else {
                try fm.moveItem(at: tempURL, to: recoveryFileURL)
            }
            autosaveLogger.debug("Crash-safe autosave updated at \(self.recoveryFileURL.path, privacy: .public)")
            return true
        } catch {
            try? fm.removeItem(at: tempURL)
            autosaveLogger.error("Failed to atomically promote autosave file: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Removes any existing crash-recovery snapshot (and stale temporary file) cleanly.
    public func clearRecovery() {
        let fm = FileManager.default
        if fm.fileExists(atPath: recoveryFileURL.path) {
            try? fm.removeItem(at: recoveryFileURL)
        }
        if fm.fileExists(atPath: tempRecoveryFileURL.path) {
            try? fm.removeItem(at: tempRecoveryFileURL)
        }
    }
}
