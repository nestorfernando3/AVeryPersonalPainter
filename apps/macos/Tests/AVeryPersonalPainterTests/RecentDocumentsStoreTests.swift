import Foundation
import Testing
@testable import AVeryPersonalPainterCore

@Suite("RecentDocumentsStore Persistence & Ordering")
struct RecentDocumentsStoreTests {
    private func makeIsolatedDefaults() -> (UserDefaults, String) {
        let suiteName = "org.averypersonalpainter.tests.recents.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        return (defaults, suiteName)
    }

    @Test("Deduplication promotes existing URL to front and caps at 8 most recent entries")
    func deduplicationCapAndOrdering() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = RecentDocumentsStore(
            defaults: defaults,
            storageKey: "test.recents",
            requireExistingFiles: false
        )

        // Record 12 distinct .avpp URLs
        let urls = (1...12).map { URL(fileURLWithPath: "/tmp/avpp-study/obra-\($0).avpp") }
        for url in urls {
            store.record(url)
        }

        let afterCap = store.recentURLs()
        #expect(afterCap.count == RecentDocumentsStore.maxCount)
        // Newest-first: obra-12 down to obra-5
        #expect(afterCap.map(\.lastPathComponent) == [
            "obra-12.avpp", "obra-11.avpp", "obra-10.avpp", "obra-9.avpp",
            "obra-8.avpp", "obra-7.avpp", "obra-6.avpp", "obra-5.avpp",
        ])

        // Re-opening obra-7 via a non-standardized equivalent path moves it to index 0 without duplication
        let nonStandardized = URL(fileURLWithPath: "/tmp/avpp-study/nested/../obra-7.avpp")
        store.record(nonStandardized)

        let afterPromote = store.recentURLs()
        #expect(afterPromote.count == 8)
        #expect(afterPromote.first?.lastPathComponent == "obra-7.avpp")
        #expect(afterPromote.filter { $0.lastPathComponent == "obra-7.avpp" }.count == 1)
        #expect(afterPromote[1].lastPathComponent == "obra-12.avpp")

        // Non-.avpp URLs are ignored
        store.record(URL(fileURLWithPath: "/tmp/avpp-study/notes.png"))
        #expect(store.recentURLs().count == 8)
        #expect(store.recentURLs().first?.lastPathComponent == "obra-7.avpp")
    }

    @Test("UserDefaults persistence round-trip preserves exact order across store instances")
    func userDefaultsRoundTrip() {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let key = "test.roundtrip.recents"
        let writer = RecentDocumentsStore(
            defaults: defaults,
            storageKey: key,
            requireExistingFiles: false
        )

        let a = URL(fileURLWithPath: "/tmp/studies/boceto-a.avpp")
        let b = URL(fileURLWithPath: "/tmp/studies/paisaje-b.avpp")
        let c = URL(fileURLWithPath: "/tmp/studies/veladura-c.avpp")

        writer.record(a)
        writer.record(b)
        writer.record(c)
        writer.record(a) // Promote a to front

        let reader = RecentDocumentsStore(
            defaults: defaults,
            storageKey: key,
            requireExistingFiles: false
        )
        let loaded = reader.recentURLs()
        #expect(loaded == [a.standardizedFileURL, c.standardizedFileURL, b.standardizedFileURL])

        reader.clear()
        #expect(writer.recentURLs().isEmpty)
    }

    @Test("Existence filtering prunes deleted files while keeping existing .avpp documents")
    func existenceFilteringPrunesDeletedFiles() throws {
        let (defaults, suiteName) = makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("avpp-recents-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let keepURL = tempDir.appendingPathComponent("keep.avpp")
        let vanishURL = tempDir.appendingPathComponent("vanish.avpp")
        try Data("avpp".utf8).write(to: keepURL)
        try Data("avpp".utf8).write(to: vanishURL)

        let store = RecentDocumentsStore(
            defaults: defaults,
            storageKey: "test.existence",
            requireExistingFiles: true
        )
        store.record(keepURL)
        store.record(vanishURL)
        #expect(store.recentURLs().count == 2)

        // Delete vanishURL on disk
        try FileManager.default.removeItem(at: vanishURL)
        let remaining = store.recentURLs()
        #expect(remaining == [keepURL.standardizedFileURL])
    }
}
