import Foundation
import Testing
@testable import AVeryPersonalPainterCore

@Suite("Recovery Snapshot Integrity & Async Cold-Launch Opening (BL-009)")
@MainActor
struct RecoveryIntegrityTests {
    private func makeIsolatedEnvironment() -> (UserDefaults, String, URL, RecentDocumentsStore, AutosaveManager) {
        let suiteName = "org.averypersonalpainter.tests.recovery.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("avpp-recovery-integrity-\(UUID().uuidString)", isDirectory: true)
        let recents = RecentDocumentsStore(
            defaults: defaults,
            storageKey: "test.recovery.recents",
            requireExistingFiles: false
        )
        let autosave = AutosaveManager(recoveryDirectory: tempDir)
        return (defaults, suiteName, tempDir, recents, autosave)
    }

    private func writeSentinelRecoverySnapshot(
        using autosave: AutosaveManager,
        payload: Data = Data("avpp-unsaved-watercolor-recovery-sentinel".utf8)
    ) throws -> URL {
        let wrote = autosave.writeRecoveryAtomically { path in
            FileManager.default.createFile(atPath: path, contents: payload)
        }
        try #require(wrote)
        return try #require(autosave.activeRecoverySnapshotURL)
    }

    @Test("Transient async recovery failure preserves snapshot on disk, offers retry, succeeds on retry, and cleans up on save")
    func transientRecoveryFailurePreservesSnapshotAndAllowsRetry() async throws {
        let (defaults, suiteName, tempDir, recents, autosave) = makeIsolatedEnvironment()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let sentinelPayload = Data("avpp-precious-unsaved-artwork-v2".utf8)
        let recoveryURL = try writeSentinelRecoverySnapshot(using: autosave, payload: sentinelPayload)

        let transientError = EngineError(
            status: .ioError,
            diagnosticMessage: "Temporary file lock while reading autosave snapshot"
        )
        var loadAttempts: [URL] = []
        var loadedCallbacks = 0

        let handlers = DocumentFileIOHandlers(
            saveAsync: { _ in .success(()) },
            loadAsync: { url in
                loadAttempts.append(url)
                if loadAttempts.count == 1 {
                    return .failure(transientError)
                }
                return .success(())
            },
            exportAsync: { _, _ in .success(()) },
            autosaveAsync: { _ in .success(()) },
            saveSync: { _ in .success(()) },
            loadSync: { _ in .success(()) },
            exportSync: { _, _ in .success(()) },
            autosaveSync: { _ in true }
        )

        let controller = DocumentController(
            engineBridge: EngineBridge(),
            userDefaults: defaults,
            recentDocumentsStore: recents,
            autosaveManager: autosave,
            ioHandlers: handlers,
            systemRecentDocumentRecorder: { _ in }
        )
        defer { controller.stopAutosaveLoop() }
        controller.onDocumentLoaded = {
            loadedCallbacks += 1
        }

        controller.handleEngineAttached()
        #expect(controller.isRecoveryBannerVisible)
        #expect(controller.recoveryTimestamp != nil)

        // First attempt fails transiently: snapshot MUST remain intact on disk and banner MUST stay actionable.
        let firstAttempt = await controller.restoreAutosaveRecoveryAsync()
        if case .success = firstAttempt {
            Issue.record("Expected first recovery attempt to fail with transient I/O error")
        }

        #expect(FileManager.default.fileExists(atPath: recoveryURL.path))
        #expect((try? Data(contentsOf: recoveryURL)) == sentinelPayload)
        #expect(autosave.hasRecoverySnapshot)
        #expect(controller.isRecoveryBannerVisible)
        #expect(controller.recoveryTimestamp != nil)
        #expect(loadedCallbacks == 0)

        let alert = try #require(controller.pendingErrorAlert)
        #expect(alert.context == .recovery(url: recoveryURL))
        #expect(alert.actions == [.retry, .discardRecovery, .cancel])

        // Retry succeeds against the exact same preserved snapshot.
        let secondAttempt = await controller.restoreAutosaveRecoveryAsync()
        if case .failure(let error) = secondAttempt {
            Issue.record("Expected retry recovery attempt to succeed, got \(error)")
        }

        #expect(loadAttempts == [recoveryURL, recoveryURL])
        #expect(loadedCallbacks == 1)
        #expect(controller.hasUnsavedChanges)
        #expect(!controller.isRecoveryBannerVisible)
        #expect(controller.recoveryTimestamp == nil)
        #expect(controller.pendingErrorAlert == nil)

        // Saving the restored artwork cleanly removes the consumed recovery snapshot from disk.
        let finalSaveURL = tempDir.appendingPathComponent("obra-recuperada.avpp")
        let saveOutcome = await controller.saveDocumentAsync(to: finalSaveURL)
        if case .failure(let error) = saveOutcome {
            Issue.record("Expected save after recovery to succeed, got \(error)")
        }
        #expect(!FileManager.default.fileExists(atPath: recoveryURL.path))
        #expect(!autosave.hasRecoverySnapshot)
    }

    @Test("GPU device-lost recovery failure keeps snapshot intact until explicit user discard")
    func deviceLostRecoveryFailurePreservesSnapshotUntilExplicitDiscard() async throws {
        let (defaults, suiteName, tempDir, recents, autosave) = makeIsolatedEnvironment()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let sentinelPayload = Data("avpp-gpu-lost-recovery-payload".utf8)
        let recoveryURL = try writeSentinelRecoverySnapshot(using: autosave, payload: sentinelPayload)

        let deviceLostError = EngineError(
            status: .gpuError,
            diagnosticMessage: "Metal device lost during archive restore",
            gpuDiagnosticMessage: "MTLDeviceRemoved",
            isPoisoned: false,
            isDeviceLost: true
        )

        var toasts: [(String, String?)] = []
        let handlers = DocumentFileIOHandlers(
            saveAsync: { _ in .success(()) },
            loadAsync: { _ in .failure(deviceLostError) },
            exportAsync: { _, _ in .success(()) },
            autosaveAsync: { _ in .success(()) },
            saveSync: { _ in .success(()) },
            loadSync: { _ in .failure(deviceLostError) },
            exportSync: { _, _ in .success(()) },
            autosaveSync: { _ in true }
        )

        let controller = DocumentController(
            engineBridge: EngineBridge(),
            userDefaults: defaults,
            recentDocumentsStore: recents,
            autosaveManager: autosave,
            ioHandlers: handlers,
            systemRecentDocumentRecorder: { _ in }
        )
        defer { controller.stopAutosaveLoop() }
        controller.onToast = { message, detail in
            toasts.append((message, detail))
        }

        controller.handleEngineAttached()
        let result = await controller.restoreAutosaveRecoveryAsync()
        if case .success = result {
            Issue.record("Expected device-lost recovery attempt to fail")
        }

        // Snapshot remains intact even after dismissing the error alert (e.g. to recreate GPU engine first).
        #expect(FileManager.default.fileExists(atPath: recoveryURL.path))
        #expect((try? Data(contentsOf: recoveryURL)) == sentinelPayload)
        #expect(controller.isRecoveryBannerVisible)
        let alert = try #require(controller.pendingErrorAlert)
        #expect(alert.actions == [.recreateEngine, .discardRecovery, .cancel])

        controller.dismissErrorAlert()
        #expect(FileManager.default.fileExists(atPath: recoveryURL.path))
        #expect(controller.isRecoveryBannerVisible)

        // Only explicit user discard removes the recovery snapshot from disk.
        controller.discardAutosaveRecovery()
        #expect(!FileManager.default.fileExists(atPath: recoveryURL.path))
        #expect(!autosave.hasRecoverySnapshot)
        #expect(!controller.isRecoveryBannerVisible)
        #expect(controller.recoveryTimestamp == nil)
        #expect(toasts.last?.0 == StudioL10n.string("Recuperación automática descartada"))
    }

    @Test("Synchronous recovery failure also preserves snapshot for retry and cleans up on clean termination")
    func syncRecoveryFailurePreservesSnapshotAndAllowsRetry() throws {
        let (defaults, suiteName, tempDir, recents, autosave) = makeIsolatedEnvironment()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let recoveryURL = try writeSentinelRecoverySnapshot(using: autosave)
        let ioFailure = EngineError(status: .ioError, diagnosticMessage: "Transient read error")
        var syncAttempts = 0

        let handlers = DocumentFileIOHandlers(
            saveAsync: { _ in .success(()) },
            loadAsync: { _ in .success(()) },
            exportAsync: { _, _ in .success(()) },
            autosaveAsync: { _ in .success(()) },
            saveSync: { _ in .success(()) },
            loadSync: { _ in
                syncAttempts += 1
                return syncAttempts == 1 ? .failure(ioFailure) : .success(())
            },
            exportSync: { _, _ in .success(()) },
            autosaveSync: { _ in true }
        )

        let controller = DocumentController(
            engineBridge: EngineBridge(),
            userDefaults: defaults,
            recentDocumentsStore: recents,
            autosaveManager: autosave,
            ioHandlers: handlers,
            systemRecentDocumentRecorder: { _ in }
        )
        defer { controller.stopAutosaveLoop() }

        controller.handleEngineAttached()
        #expect(!controller.restoreAutosaveRecovery())
        #expect(FileManager.default.fileExists(atPath: recoveryURL.path))
        #expect(controller.isRecoveryBannerVisible)
        #expect(controller.pendingErrorAlert?.actions == [.retry, .discardRecovery, .cancel])

        #expect(controller.restoreAutosaveRecovery())
        #expect(!controller.isRecoveryBannerVisible)
        #expect(controller.hasUnsavedChanges)
        #expect(controller.pendingErrorAlert == nil)

        controller.prepareForCleanTermination()
        #expect(!FileManager.default.fileExists(atPath: recoveryURL.path))
        #expect(!autosave.hasRecoverySnapshot)
    }

    @Test("handleEngineAttached opens queued cold-launch .avpp asynchronously without blocking MainActor (ADR-0007)")
    func handleEngineAttachedOpensPendingDocumentAsynchronouslyRespectingADR0007() async throws {
        let (defaults, suiteName, tempDir, recents, autosave) = makeIsolatedEnvironment()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let firstDoc = tempDir.appendingPathComponent("estudio-uno.avpp").standardizedFileURL
        let latestDoc = tempDir.appendingPathComponent("estudio-dos.avpp").standardizedFileURL
        let ignoredImage = tempDir.appendingPathComponent("referencia.png").standardizedFileURL

        var syncLoadCalls: [URL] = []
        var asyncLoadedURLs: [URL] = []
        var observedOperationDuringLoad: FileOperationProgress?
        var documentLoadedCount = 0

        var controllerBox: DocumentController?
        let handlers = DocumentFileIOHandlers(
            saveAsync: { _ in .success(()) },
            loadAsync: { url in
                asyncLoadedURLs.append(url)
                observedOperationDuringLoad = controllerBox?.activeFileOperation
                try? await Task.sleep(for: .milliseconds(25))
                return .success(())
            },
            exportAsync: { _, _ in .success(()) },
            autosaveAsync: { _ in .success(()) },
            saveSync: { _ in .success(()) },
            loadSync: { url in
                syncLoadCalls.append(url)
                return .success(())
            },
            exportSync: { _, _ in .success(()) },
            autosaveSync: { _ in true }
        )

        let controller = DocumentController(
            engineBridge: EngineBridge(),
            userDefaults: defaults,
            recentDocumentsStore: recents,
            autosaveManager: autosave,
            ioHandlers: handlers,
            systemRecentDocumentRecorder: { _ in }
        )
        defer { controller.stopAutosaveLoop() }
        controllerBox = controller
        controller.onDocumentLoaded = {
            documentLoadedCount += 1
        }

        controller.enqueueOpenDocumentURLs([firstDoc, ignoredImage, latestDoc])
        #expect(controller.pendingOpenDocumentURLs == [firstDoc, latestDoc])

        // Must return immediately without invoking blocking synchronous loadSync on @MainActor.
        controller.handleEngineAttached()
        #expect(syncLoadCalls.isEmpty)
        #expect(controller.pendingOpenDocumentURLs.isEmpty)
        #expect(controller.currentDocumentURL == nil)

        // Wait (bounded) for the single asynchronous ADR-0007 document load to complete.
        for _ in 0..<150 {
            if !asyncLoadedURLs.isEmpty && controller.activeFileOperation == nil {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(syncLoadCalls.isEmpty)
        #expect(asyncLoadedURLs == [latestDoc])
        #expect(observedOperationDuringLoad?.kind == .opening)
        #expect(observedOperationDuringLoad?.documentName == latestDoc.lastPathComponent)
        #expect(controller.currentDocumentURL == latestDoc)
        #expect(controller.activeFileOperation == nil)
        #expect(!controller.hasUnsavedChanges)
        #expect(documentLoadedCount == 1)
        #expect(controller.pendingErrorAlert == nil)
    }

    @Test("Async cold-launch open failure reports open error without deleting an existing recovery snapshot")
    func coldLaunchOpenFailurePreservesExistingRecoverySnapshot() async throws {
        let (defaults, suiteName, tempDir, recents, autosave) = makeIsolatedEnvironment()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let recoveryURL = try writeSentinelRecoverySnapshot(using: autosave)
        let brokenDoc = tempDir.appendingPathComponent("dañado.avpp").standardizedFileURL
        let corruptError = EngineError(
            status: .corruptDocument,
            diagnosticMessage: "Unexpected EOF while reading manifest.json"
        )

        var syncLoadCalls = 0
        var asyncLoadCalls: [URL] = []

        let handlers = DocumentFileIOHandlers(
            saveAsync: { _ in .success(()) },
            loadAsync: { url in
                asyncLoadCalls.append(url)
                return .failure(corruptError)
            },
            exportAsync: { _, _ in .success(()) },
            autosaveAsync: { _ in .success(()) },
            saveSync: { _ in .success(()) },
            loadSync: { _ in
                syncLoadCalls += 1
                return .failure(corruptError)
            },
            exportSync: { _, _ in .success(()) },
            autosaveSync: { _ in true }
        )

        let controller = DocumentController(
            engineBridge: EngineBridge(),
            userDefaults: defaults,
            recentDocumentsStore: recents,
            autosaveManager: autosave,
            ioHandlers: handlers,
            systemRecentDocumentRecorder: { _ in }
        )
        defer { controller.stopAutosaveLoop() }

        controller.enqueueOpenDocumentURLs([brokenDoc])
        controller.handleEngineAttached()
        #expect(syncLoadCalls == 0)

        for _ in 0..<150 {
            if !asyncLoadCalls.isEmpty && controller.activeFileOperation == nil {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        #expect(syncLoadCalls == 0)
        #expect(asyncLoadCalls == [brokenDoc])
        #expect(controller.pendingErrorAlert?.context == .open(url: brokenDoc))
        #expect(FileManager.default.fileExists(atPath: recoveryURL.path))
        #expect(autosave.hasRecoverySnapshot)
    }
}
