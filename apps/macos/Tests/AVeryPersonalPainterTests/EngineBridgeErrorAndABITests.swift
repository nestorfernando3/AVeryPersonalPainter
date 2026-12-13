import CAvppEngine
import Foundation
import QuartzCore
import Testing
@testable import AVeryPersonalPainterCore

@Suite("EngineBridge ABI Version, Structured EngineError & Live Rust FFI Diagnostics")
@MainActor
struct EngineBridgeErrorAndABITests {
    @Test("Live linked Rust library ABI version matches C header AVPP_ABI_VERSION")
    func liveABIVersionMatchesHeader() {
        let runtimeVersion = EngineBridge.runtimeABIVersion()
        #expect(runtimeVersion == EngineBridge.expectedABIVersion)
        #expect(runtimeVersion == UInt32(AVPP_ABI_VERSION))

        let check = EngineBridge.verifyABICompatibility()
        if case .failure(let error) = check {
            Issue.record("Expected live ABI check to succeed, got \(error)")
        }

        let bridge = EngineBridge()
        #expect(bridge.abiCompatibilityError == nil)
    }

    @Test("ABI mismatch fails cleanly during initialization and attachWithResult without invoking engine_create")
    func abiMismatchFailsCleanly() {
        let badVersion = EngineBridge.expectedABIVersion &+ 99
        let bridge = EngineBridge(abiVersionProvider: { badVersion })

        #expect(bridge.abiCompatibilityError != nil)
        #expect(bridge.abiCompatibilityError?.isABIMismatch == true)
        #expect(bridge.abiCompatibilityError?.expectedABIVersion == EngineBridge.expectedABIVersion)
        #expect(bridge.abiCompatibilityError?.actualABIVersion == badVersion)
        #expect(bridge.abiCompatibilityError?.requiresEngineRecreation == false)
        #expect(bridge.lastError == bridge.abiCompatibilityError)

        var reportedFailure: EngineError?
        bridge.onEngineHealthFailure = { err in
            reportedFailure = err
        }

        let layer = CAMetalLayer()
        let result = bridge.attachWithResult(
            metalLayer: layer,
            surfaceWidth: 512,
            surfaceHeight: 512,
            scaleFactor: 2.0,
            canvasPreset: .preset2K
        )

        switch result {
        case .success:
            Issue.record("Expected attachWithResult to fail on ABI mismatch")
        case .failure(let err):
            #expect(err.isABIMismatch)
            #expect(err.expectedABIVersion == EngineBridge.expectedABIVersion)
            #expect(err.actualABIVersion == badVersion)
            #expect(err.errorDescription != nil)
            #expect(err.recoverySuggestion != nil)
        }
        #expect(!bridge.isAttached)
        #expect(reportedFailure?.isABIMismatch == true)
    }

    @Test("EngineStatusCode round-trips all 10 AvppStatus C codes plus unknown fallback")
    func statusCodeMappingCoversAllAvppStatuses() {
        let pairs: [(UInt32, EngineStatusCode)] = [
            (AvppStatus_Ok.rawValue, .ok),
            (AvppStatus_NullHandle.rawValue, .nullHandle),
            (AvppStatus_InvalidHandle.rawValue, .invalidHandle),
            (AvppStatus_InvalidArgument.rawValue, .invalidArgument),
            (AvppStatus_IoError.rawValue, .ioError),
            (AvppStatus_CorruptDocument.rawValue, .corruptDocument),
            (AvppStatus_GpuError.rawValue, .gpuError),
            (AvppStatus_Poisoned.rawValue, .poisoned),
            (AvppStatus_InternalPanic.rawValue, .internalPanic),
            (AvppStatus_BufferTooSmall.rawValue, .bufferTooSmall),
        ]

        for (raw, expected) in pairs {
            let mapped = EngineStatusCode(ffiRawValue: raw)
            #expect(mapped == expected)
            #expect(!mapped.localizedLabel.isEmpty)
        }

        let unknown = EngineStatusCode(ffiRawValue: 777)
        #expect(unknown == .unknown(777))
        #expect(unknown.localizedLabel.contains("777"))
    }

    @Test("Live Rust FFI error reporting populates engine_last_status and real UTF-8 engine_last_error_message")
    func liveRustFFIErrorReportingPopulatesStatusAndMessage() {
        let saveOk = engine_save_avpp(nil, nil)
        #expect(!saveOk)

        let status = EngineBridge.readLastStatus()
        let message = EngineBridge.readLastErrorMessage()

        #expect(status == .nullHandle)
        #expect(!message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        let bridge = EngineBridge()
        let captured = bridge.captureLastError()
        #expect(captured.status == .nullHandle)
        #expect(captured.diagnosticMessage == message.trimmingCharacters(in: .whitespacesAndNewlines))
        #expect(captured.userFacingDiagnosticDetail.contains(captured.diagnosticMessage))
    }

    @Test("EngineError surfaces LocalizedError fields and flags recreation for GPU device lost and poisoned states")
    func engineErrorLocalizedSemanticsAndRecreationFlags() {
        let deviceLostError = EngineError(
            status: .gpuError,
            diagnosticMessage: "Metal device invalidated by macOS display switch",
            gpuDiagnosticMessage: "MTLDeviceRemoved",
            isPoisoned: false,
            isDeviceLost: true
        )
        #expect(deviceLostError.requiresEngineRecreation)
        #expect(!deviceLostError.isABIMismatch)
        #expect(deviceLostError.userFacingDiagnosticDetail.contains("Metal device invalidated"))
        #expect(deviceLostError.userFacingDiagnosticDetail.contains("MTLDeviceRemoved"))
        #expect(deviceLostError.errorDescription != nil)
        #expect(deviceLostError.failureReason == deviceLostError.userFacingDiagnosticDetail)
        #expect(deviceLostError.recoverySuggestion != nil)

        let poisonedError = EngineError(
            status: .poisoned,
            diagnosticMessage: "caught panic inside wgpu submit",
            isPoisoned: true,
            isDeviceLost: false
        )
        #expect(poisonedError.requiresEngineRecreation)
        #expect(poisonedError.isPoisoned)

        let ioError = EngineError(
            status: .ioError,
            diagnosticMessage: "Permission denied (os error 13)"
        )
        #expect(!ioError.requiresEngineRecreation)
        #expect(!ioError.isABIMismatch)
        #expect(ioError.userFacingDiagnosticDetail == "Permission denied (os error 13)")

        // Verify `EngineFailure` typealias matches `EngineError`
        let failureAlias: EngineFailure = ioError
        #expect(failureAlias == ioError)
    }

    @Test("Async file operations return structured engineNotAttached failure cleanly when unattached")
    func unattachedAsyncOperationsReturnStructuredError() async {
        let bridge = EngineBridge()
        #expect(!bridge.isAttached)
        #expect(!bridge.isPerformingBackgroundIO)

        let saveResult = await bridge.saveAvppAsync(path: "/tmp/nonexistent-unattached.avpp")
        switch saveResult {
        case .success:
            Issue.record("Expected unattached saveAvppAsync to fail")
        case .failure(let err):
            #expect(err.status == .nullHandle)
            #expect(!err.userFacingDiagnosticDetail.isEmpty)
        }
        #expect(!bridge.isPerformingBackgroundIO)
    }
}
