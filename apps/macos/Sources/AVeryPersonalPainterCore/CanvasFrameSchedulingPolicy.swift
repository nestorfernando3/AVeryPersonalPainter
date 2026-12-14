import Foundation
import QuartzCore

/// Frame-rate target selected by `CanvasFrameSchedulingPolicy` for the ProMotion `CADisplayLink`.
public enum CanvasFrameRateTier: Equatable, Sendable {
    /// Full 120 Hz ProMotion responsiveness while actively painting, gesturing the camera, or
    /// coasting down from an interactive input event.
    case interactive120Hz
    /// Matches the watercolor simulation's nominal 60 Hz cadence during passive drying or settle.
    case passiveSimulation60Hz
    /// Matches the simulation's degraded 30 Hz cadence on heavy 4K wet sheets (or gentle settle).
    case passiveSimulation30Hz

    public var minimumHz: Float {
        switch self {
        case .interactive120Hz: 60
        case .passiveSimulation60Hz: 30
        case .passiveSimulation30Hz: 24
        }
    }

    public var maximumHz: Float {
        switch self {
        case .interactive120Hz: 120
        case .passiveSimulation60Hz: 60
        case .passiveSimulation30Hz: 30
        }
    }

    public var preferredHz: Float {
        switch self {
        case .interactive120Hz: 120
        case .passiveSimulation60Hz: 60
        case .passiveSimulation30Hz: 30
        }
    }

    public var frameRateRange: CAFrameRateRange {
        CAFrameRateRange(minimum: minimumHz, maximum: maximumHz, preferred: preferredHz)
    }
}

/// Snapshot of inputs that govern whether `CanvasNSView`'s `CADisplayLink` should run or pause,
/// and at which ProMotion refresh rate tier.
public struct CanvasFrameSchedulingInput: Equatable, Sendable {
    public var isWindowVisible: Bool
    public var isWindowMiniaturized: Bool
    public var isAppHidden: Bool
    public var isPerformingBackgroundIO: Bool

    public var isActivelyPainting: Bool
    public var isCameraGestureActive: Bool
    public var hasPendingInteractiveMotion: Bool
    public var hasGravityTilt: Bool

    public var wetStatus: WetStatus
    public var activeTiles: UInt32
    public var simHz: Float
    /// Note: kept explicitly in the input so callers/tests verify that enabling the Telemetry HUD
    /// on a dry idle sheet NEVER forces continuous 120 Hz rendering.
    public var showTelemetryHUD: Bool

    public init(
        isWindowVisible: Bool = true,
        isWindowMiniaturized: Bool = false,
        isAppHidden: Bool = false,
        isPerformingBackgroundIO: Bool = false,
        isActivelyPainting: Bool = false,
        isCameraGestureActive: Bool = false,
        hasPendingInteractiveMotion: Bool = false,
        hasGravityTilt: Bool = false,
        wetStatus: WetStatus = .dry,
        activeTiles: UInt32 = 0,
        simHz: Float = 60,
        showTelemetryHUD: Bool = false
    ) {
        self.isWindowVisible = isWindowVisible
        self.isWindowMiniaturized = isWindowMiniaturized
        self.isAppHidden = isAppHidden
        self.isPerformingBackgroundIO = isPerformingBackgroundIO
        self.isActivelyPainting = isActivelyPainting
        self.isCameraGestureActive = isCameraGestureActive
        self.hasPendingInteractiveMotion = hasPendingInteractiveMotion
        self.hasGravityTilt = hasGravityTilt
        self.wetStatus = wetStatus
        self.activeTiles = activeTiles
        self.simHz = simHz
        self.showTelemetryHUD = showTelemetryHUD
    }

    public var isVisibleForRendering: Bool {
        isWindowVisible && !isWindowMiniaturized && !isAppHidden && !isPerformingBackgroundIO
    }

    public var isInteractive: Bool {
        isActivelyPainting || isCameraGestureActive || hasPendingInteractiveMotion
    }
}

/// Output decision emitted by `CanvasFrameSchedulingPolicy` after each display-link tick or redraw
/// request.
public struct CanvasFrameSchedulingDecision: Equatable, Sendable {
    public var shouldPause: Bool
    public var frameRateTier: CanvasFrameRateTier

    public init(shouldPause: Bool, frameRateTier: CanvasFrameRateTier) {
        self.shouldPause = shouldPause
        self.frameRateTier = frameRateTier
    }
}

/// Pure value-type state machine governing `CADisplayLink` pause/resume and ProMotion frame-rate
/// scaling so idle, occluded, minimized, hidden, background-IO, HUD-only, and settled `wetPaused`
/// canvases drop to 0 Hz while active painting stays pinned at 120 Hz.
public struct CanvasFrameSchedulingPolicy: Equatable, Sendable {
    /// Short coast-down after discrete non-interactive redraws (theme, layer toggle, window key)
    /// — 3 frames instead of 18–24 avoids burning ~150–200 ms of 120 Hz GPU frames on dry sheets.
    public static let discreteRedrawCoastFrames: Int = 3
    /// Brief coast-down after interactive stroke/camera end so async telemetry & final tiles flush.
    public static let interactiveCoastFrames: Int = 4
    /// Bounded settle budget (~1 s at 60 Hz) when drying is paused (`wetStatus == .wetPaused`)
    /// with zero gravity tilt so residual advection finishes, then pauses cleanly until next edit.
    public static let wetPausedSettleFrames: Int = 60

    public private(set) var idleFramesRemaining: Int
    public private(set) var wetPausedSettleFramesRemaining: Int

    public init(
        initialIdleFrames: Int = CanvasFrameSchedulingPolicy.discreteRedrawCoastFrames,
        wetPausedSettleFramesRemaining: Int = 0
    ) {
        self.idleFramesRemaining = max(0, initialIdleFrames)
        self.wetPausedSettleFramesRemaining = max(0, wetPausedSettleFramesRemaining)
    }

    /// Evaluates whether a redraw request may wake the display link and updates coast-down budgets.
    public mutating func recordRedrawRequest(
        interactive: Bool,
        input: CanvasFrameSchedulingInput
    ) -> CanvasFrameSchedulingDecision {
        let budget = interactive ? Self.interactiveCoastFrames : Self.discreteRedrawCoastFrames
        idleFramesRemaining = max(idleFramesRemaining, budget)
        if interactive || input.wetStatus == .wetPaused {
            wetPausedSettleFramesRemaining = max(wetPausedSettleFramesRemaining, Self.wetPausedSettleFrames)
        }
        guard input.isVisibleForRendering else {
            return CanvasFrameSchedulingDecision(shouldPause: true, frameRateTier: .passiveSimulation60Hz)
        }
        let tier = preferredTier(for: input, interactiveRequest: interactive)
        return CanvasFrameSchedulingDecision(shouldPause: false, frameRateTier: tier)
    }

    /// Evaluates whether the display link should keep running or pause after rendering one frame.
    public mutating func evaluateAfterFrame(
        input: CanvasFrameSchedulingInput
    ) -> CanvasFrameSchedulingDecision {
        guard input.isVisibleForRendering else {
            return CanvasFrameSchedulingDecision(shouldPause: true, frameRateTier: .passiveSimulation60Hz)
        }

        if input.isInteractive {
            idleFramesRemaining = Self.interactiveCoastFrames
            if input.wetStatus == .wetPaused {
                wetPausedSettleFramesRemaining = Self.wetPausedSettleFrames
            }
            return CanvasFrameSchedulingDecision(shouldPause: false, frameRateTier: .interactive120Hz)
        }

        // Active drying or wet simulation with gravity: keep ticking at simulation cadence (30–60 Hz).
        let isPassivelyDrying = input.wetStatus == .wetActive || (input.wetStatus == .dry && input.activeTiles > 0)
        if isPassivelyDrying {
            idleFramesRemaining = max(idleFramesRemaining, Self.discreteRedrawCoastFrames)
            return CanvasFrameSchedulingDecision(
                shouldPause: false,
                frameRateTier: passiveSimulationTier(simHz: input.simHz)
            )
        }

        // Paused drying ("wet-on-wet"): run while gravity drives flow or during the brief post-edit
        // settle window, then pause cleanly instead of spinning at 120 Hz indefinitely.
        if input.wetStatus == .wetPaused {
            if input.hasGravityTilt {
                wetPausedSettleFramesRemaining = Self.wetPausedSettleFrames
                return CanvasFrameSchedulingDecision(
                    shouldPause: false,
                    frameRateTier: passiveSimulationTier(simHz: input.simHz)
                )
            }
            if wetPausedSettleFramesRemaining > 0 {
                wetPausedSettleFramesRemaining -= 1
                if wetPausedSettleFramesRemaining > 0 {
                    return CanvasFrameSchedulingDecision(
                        shouldPause: false,
                        frameRateTier: passiveSimulationTier(simHz: input.simHz)
                    )
                }
            }
        } else {
            wetPausedSettleFramesRemaining = 0
        }

        // Pure dry/settled coast-down: `showTelemetryHUD` intentionally does NOT keep the loop alive.
        if idleFramesRemaining > 0 {
            idleFramesRemaining -= 1
        }
        if idleFramesRemaining > 0 {
            return CanvasFrameSchedulingDecision(shouldPause: false, frameRateTier: .passiveSimulation60Hz)
        }
        return CanvasFrameSchedulingDecision(shouldPause: true, frameRateTier: .passiveSimulation60Hz)
    }

    private func preferredTier(
        for input: CanvasFrameSchedulingInput,
        interactiveRequest: Bool
    ) -> CanvasFrameRateTier {
        if interactiveRequest || input.isInteractive {
            return .interactive120Hz
        }
        if input.wetStatus == .wetActive || input.wetStatus == .wetPaused || input.activeTiles > 0 {
            return passiveSimulationTier(simHz: input.simHz)
        }
        return .passiveSimulation60Hz
    }

    private func passiveSimulationTier(simHz: Float) -> CanvasFrameRateTier {
        (simHz.isFinite && simHz > 0 && simHz <= 30.5)
            ? .passiveSimulation30Hz
            : .passiveSimulation60Hz
    }
}
