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

    /// Returns stored recent `.avpp` URLs ordered most-recent first (capped at `maxCount`)
    /// without touching the filesystem (`fileExists`), suitable for non-blocking startup hydration.
    public func storedRecentURLs() -> [URL] {
        let stored = defaults.stringArray(forKey: storageKey) ?? []
        return Array(Self.deduplicatedAvppURLs(from: stored).prefix(Self.maxCount))
    }

    /// Returns stored recent `.avpp` URLs ordered most-recent first (capped at `maxCount`).
    /// When `requireExistingFiles` is `true`, paths that no longer exist on disk are pruned.
    public func recentURLs() -> [URL] {
        let stored = defaults.stringArray(forKey: storageKey) ?? []
        let candidates = Self.deduplicatedAvppURLs(from: stored)
        var normalizedPaths: [String] = []
        var urls: [URL] = []

        for url in candidates {
            let path = url.path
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

    /// Snapshot of deduplicated candidate paths ready for off-actor `FileManager.fileExists`
    /// filtering without sending `RecentDocumentsStore` across actor domains.
    public struct RefreshPlan: Sendable {
        public let storedRaw: [String]
        public let candidatePaths: [String]
        public let requireExistingFiles: Bool
    }

    /// Prepares a `Sendable` refresh plan synchronously on the caller's actor.
    public func makeRefreshPlan() -> RefreshPlan {
        let stored = defaults.stringArray(forKey: storageKey) ?? []
        let candidates = Self.deduplicatedAvppURLs(from: stored).map(\.path)
        return RefreshPlan(
            storedRaw: stored,
            candidatePaths: candidates,
            requireExistingFiles: requireExistingFiles
        )
    }

    /// Prepares a `Sendable` plan that promotes `url` to the front of recents.
    public func makeRecordPlan(for url: URL) -> RefreshPlan {
        let standardized = url.standardizedFileURL
        guard standardized.isFileURL,
              standardized.pathExtension.lowercased() == "avpp" else {
            return makeRefreshPlan()
        }
        let targetPath = standardized.path
        let stored = defaults.stringArray(forKey: storageKey) ?? []
        var paths = stored
            .map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            .filter { $0 != targetPath && !$0.isEmpty }
        paths.insert(targetPath, at: 0)
        let candidates = Self.deduplicatedAvppURLs(from: paths).map(\.path)
        return RefreshPlan(
            storedRaw: stored,
            candidatePaths: candidates,
            requireExistingFiles: requireExistingFiles
        )
    }

    /// Prepares a `Sendable` plan that removes `url` from recents.
    public func makeRemovePlan(for url: URL) -> RefreshPlan {
        let targetPath = url.standardizedFileURL.path
        let stored = defaults.stringArray(forKey: storageKey) ?? []
        let remaining = stored
            .map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            .filter { $0 != targetPath }
        let candidates = Self.deduplicatedAvppURLs(from: remaining).map(\.path)
        return RefreshPlan(
            storedRaw: stored,
            candidatePaths: candidates,
            requireExistingFiles: requireExistingFiles
        )
    }

    /// Persists filtered paths back to `UserDefaults` on the caller's actor and returns the URLs.
    @discardableResult
    public func commitFilteredPaths(_ keptPaths: [String], comparingAgainst storedRaw: [String]) -> [URL] {
        if keptPaths != storedRaw {
            defaults.set(keptPaths, forKey: storageKey)
        }
        return keptPaths.map { URL(fileURLWithPath: $0) }
    }

    /// Runs filesystem existence pruning off the caller's actor on a pure `Sendable` plan.
    public nonisolated static func executeRefreshPlanOffMain(_ plan: RefreshPlan) async -> [String] {
        if plan.requireExistingFiles {
            return await filterExistingPathsOffMain(plan.candidatePaths, maxCount: Self.maxCount)
        }
        return Array(plan.candidatePaths.prefix(Self.maxCount))
    }

    /// Inserts or promotes `url` to the top of the recents list and persists it (single existence pass).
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
        var urls: [URL] = []
        for path in paths {
            guard seen.insert(path).inserted else { continue }
            let candidate = URL(fileURLWithPath: path)
            guard candidate.pathExtension.lowercased() == "avpp" else { continue }
            if requireExistingFiles && !FileManager.default.fileExists(atPath: path) {
                continue
            }
            deduped.append(path)
            urls.append(candidate)
            if deduped.count >= Self.maxCount {
                break
            }
        }

        defaults.set(deduped, forKey: storageKey)
        return urls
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

    private static func deduplicatedAvppURLs(from rawPaths: [String]) -> [URL] {
        var seen = Set<String>()
        var urls: [URL] = []
        for rawPath in rawPaths {
            let url = URL(fileURLWithPath: rawPath).standardizedFileURL
            let path = url.path
            guard !path.isEmpty,
                  url.pathExtension.lowercased() == "avpp",
                  seen.insert(path).inserted else {
                continue
            }
            urls.append(url)
        }
        return urls
    }

    private nonisolated static func filterExistingPathsOffMain(
        _ paths: [String],
        maxCount: Int
    ) async -> [String] {
        var kept: [String] = []
        kept.reserveCapacity(min(paths.count, maxCount))
        let fm = FileManager.default
        for path in paths {
            if fm.fileExists(atPath: path) {
                kept.append(path)
                if kept.count >= maxCount {
                    break
                }
            }
        }
        return kept
    }
}
