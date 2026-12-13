import Foundation

/// Persists up to 8 unique recently opened or saved `.avpp` document URLs in `UserDefaults`,
/// ordered most-recently-used first.
public final class RecentDocumentsStore {
    public static let maxCount: Int = 8
    public static let defaultStorageKey: String = "avpp.recentDocumentPaths"

    private let defaults: UserDefaults
    private let storageKey: String
    private let requireExistingFiles: Bool

    public init(
        defaults: UserDefaults = .standard,
        storageKey: String = RecentDocumentsStore.defaultStorageKey,
        requireExistingFiles: Bool = true
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        self.requireExistingFiles = requireExistingFiles
    }

    /// Returns stored recent `.avpp` URLs ordered most-recent first (capped at `maxCount`).
    /// When `requireExistingFiles` is `true`, paths that no longer exist on disk are pruned.
    public func recentURLs() -> [URL] {
        let stored = defaults.stringArray(forKey: storageKey) ?? []
        var seen = Set<String>()
        var normalizedPaths: [String] = []
        var urls: [URL] = []

        for rawPath in stored {
            let url = URL(fileURLWithPath: rawPath).standardizedFileURL
            let path = url.path
            guard !path.isEmpty,
                  url.pathExtension.lowercased() == "avpp",
                  seen.insert(path).inserted else {
                continue
            }
            if requireExistingFiles && !FileManager.default.fileExists(atPath: path) {
                continue
            }
            normalizedPaths.append(path)
            urls.append(url)
            if urls.count >= Self.maxCount {
                break
            }
        }

        if normalizedPaths != stored {
            defaults.set(normalizedPaths, forKey: storageKey)
        }
        return urls
    }

    /// Inserts or promotes `url` to the top of the recents list and persists it.
    @discardableResult
    public func record(_ url: URL) -> [URL] {
        let standardized = url.standardizedFileURL
        guard standardized.isFileURL,
              standardized.pathExtension.lowercased() == "avpp" else {
            return recentURLs()
        }

        let targetPath = standardized.path
        var paths = (defaults.stringArray(forKey: storageKey) ?? [])
            .map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            .filter { $0 != targetPath && !$0.isEmpty }

        paths.insert(targetPath, at: 0)

        var seen = Set<String>()
        var deduped: [String] = []
        for path in paths {
            guard seen.insert(path).inserted else { continue }
            let candidate = URL(fileURLWithPath: path)
            guard candidate.pathExtension.lowercased() == "avpp" else { continue }
            if requireExistingFiles && path != targetPath && !FileManager.default.fileExists(atPath: path) {
                continue
            }
            deduped.append(path)
            if deduped.count >= Self.maxCount {
                break
            }
        }

        defaults.set(deduped, forKey: storageKey)
        return recentURLs()
    }

    /// Removes a specific URL from the recents list (e.g. if it failed to load or vanished).
    @discardableResult
    public func remove(_ url: URL) -> [URL] {
        let targetPath = url.standardizedFileURL.path
        let remaining = (defaults.stringArray(forKey: storageKey) ?? [])
            .map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            .filter { $0 != targetPath }
        defaults.set(remaining, forKey: storageKey)
        return recentURLs()
    }

    /// Clears all stored recent documents.
    public func clear() {
        defaults.removeObject(forKey: storageKey)
    }
}
