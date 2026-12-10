import CoreGraphics
import Foundation
import Testing
@testable import AVeryPersonalPainterCore

@Suite("ViewportCamera Coordinate Alignment")
struct ViewportCameraTests {
    private static let viewSizes: [CGSize] = [
        CGSize(width: 1440, height: 900),
        CGSize(width: 1920, height: 1080),
        CGSize(width: 980, height: 660),
    ]

    private struct CameraConfig: Sendable {
        let panX: Float
        let panY: Float
        let zoom: Float
        let rotationRad: Float
        let flipX: Bool
    }

    private static let configs: [CameraConfig] = [
        CameraConfig(panX: 0, panY: 0, zoom: 1.0, rotationRad: 0.0, flipX: false),
        CameraConfig(panX: 185.5, panY: -240.25, zoom: 2.35, rotationRad: 0.42, flipX: false),
        CameraConfig(panX: -312.0, panY: 144.75, zoom: 0.62, rotationRad: -1.15, flipX: true),
        CameraConfig(panX: 420.0, panY: 310.0, zoom: 4.5, rotationRad: Float.pi * 0.5, flipX: false),
        CameraConfig(panX: -95.0, panY: -180.0, zoom: 1.75, rotationRad: Float.pi * 0.85, flipX: true),
    ]

    @Test("screenToCanvas and canvasToScreen round-trip across all 5 sheet presets", arguments: CanvasPresetChoice.allCases)
    func roundTripAllPresets(preset: CanvasPresetChoice) {
        let canvasSize = preset.pixelSize
        let testPoints: [CGPoint] = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5),
            CGPoint(x: canvasSize.width, y: canvasSize.height),
            CGPoint(x: canvasSize.width * 0.23, y: canvasSize.height * 0.77),
            CGPoint(x: canvasSize.width * 0.81, y: canvasSize.height * 0.19),
        ]

        for viewSize in Self.viewSizes {
            for cfg in Self.configs {
                let camera = ViewportCamera(
                    panX: cfg.panX,
                    panY: cfg.panY,
                    zoom: cfg.zoom,
                    rotationRad: cfg.rotationRad,
                    flipX: cfg.flipX
                )

                for canvasPt in testPoints {
                    let screenPt = camera.canvasToScreen(
                        canvasPoint: canvasPt,
                        viewSize: viewSize,
                        canvasSize: canvasSize
                    )
                    let recoveredCanvas = camera.screenToCanvas(
                        screenPointYDown: screenPt,
                        viewSize: viewSize,
                        canvasSize: canvasSize
                    )
                    #expect(abs(recoveredCanvas.x - canvasPt.x) < 1e-3)
                    #expect(abs(recoveredCanvas.y - canvasPt.y) < 1e-3)

                    let recoveredScreen = camera.canvasToScreen(
                        canvasPoint: recoveredCanvas,
                        viewSize: viewSize,
                        canvasSize: canvasSize
                    )
                    #expect(abs(recoveredScreen.x - screenPt.x) < 1e-3)
                    #expect(abs(recoveredScreen.y - screenPt.y) < 1e-3)
                }
            }
        }
    }

    @Test("anchorCanvasPoint pins canvas point under cursor across zoom, rotation, and flipX", arguments: CanvasPresetChoice.allCases)
    func anchorCanvasPointInvariant(preset: CanvasPresetChoice) {
        let viewSize = CGSize(width: 1440, height: 900)
        let canvasSize = preset.pixelSize
        let cursorScreen = CGPoint(x: 512.5, y: 318.25)

        var camera = ViewportCamera(panX: 75, panY: -40, zoom: 1.2, rotationRad: 0.25, flipX: true)
        let anchorCanvas = camera.screenToCanvas(
            screenPointYDown: cursorScreen,
            viewSize: viewSize,
            canvasSize: canvasSize
        )

        // Mutate zoom, rotation, and mirror state, then re-anchor
        camera.zoom = 2.85
        camera.rotationRad = -0.78
        camera.flipX = false
        camera.anchorCanvasPoint(
            anchorCanvas,
            at: cursorScreen,
            viewSize: viewSize,
            canvasSize: canvasSize
        )

        let afterCanvas = camera.screenToCanvas(
            screenPointYDown: cursorScreen,
            viewSize: viewSize,
            canvasSize: canvasSize
        )
        #expect(abs(afterCanvas.x - anchorCanvas.x) < 1e-2)
        #expect(abs(afterCanvas.y - anchorCanvas.y) < 1e-2)
    }

    @Test("panByScreenDelta translates screen projection by exact screen delta")
    func panByScreenDeltaExact() {
        let viewSize = CGSize(width: 1440, height: 900)
        let canvasSize = CanvasPresetChoice.a4Portrait.pixelSize
        var camera = ViewportCamera(panX: 30, panY: -50, zoom: 1.8, rotationRad: 0.65, flipX: true)
        let sampleCanvas = CGPoint(x: 840, y: 1520)

        let beforeScreen = camera.canvasToScreen(
            canvasPoint: sampleCanvas,
            viewSize: viewSize,
            canvasSize: canvasSize
        )

        let dx = 123.5
        let dy = -67.25
        camera.panByScreenDelta(dx: dx, dy: dy, viewSize: viewSize, canvasSize: canvasSize)

        let afterScreen = camera.canvasToScreen(
            canvasPoint: sampleCanvas,
            viewSize: viewSize,
            canvasSize: canvasSize
        )
        #expect(abs((afterScreen.x - beforeScreen.x) - dx) < 1e-2)
        #expect(abs((afterScreen.y - beforeScreen.y) - dy) < 1e-2)
    }

    @Test("Preset dimensions match expected pixel sizes")
    func presetDimensionsMatchSpecification() {
        #expect(CanvasPresetChoice.preset2K.pixelSize == CGSize(width: 2048, height: 2048))
        #expect(CanvasPresetChoice.preset4K.pixelSize == CGSize(width: 4096, height: 4096))
        #expect(CanvasPresetChoice.a4Portrait.pixelSize == CGSize(width: 2048, height: 2880))
        #expect(CanvasPresetChoice.a4Landscape.pixelSize == CGSize(width: 2880, height: 2048))
        #expect(CanvasPresetChoice.ratio3x2.pixelSize == CGSize(width: 3072, height: 2048))
        #expect(CanvasPresetChoice.matchingDimensions(width: 2048, height: 2880) == .a4Portrait)
        #expect(CanvasPresetChoice.matchingDimensions(width: 2880, height: 2048) == .a4Landscape)
        #expect(CanvasPresetChoice.matchingDimensions(width: 3072, height: 2048) == .ratio3x2)
    }

    @Test("screenToCanvas and canvasToScreen round-trip with left-handed and right-handed safeInsets", arguments: CanvasPresetChoice.allCases)
    func safeInsetsRoundTripBothHandedness(preset: CanvasPresetChoice) {
        let canvasSize = preset.pixelSize
        let viewSize = CGSize(width: 1440, height: 900)
        let rightHandedInsets = ViewportSafeInsetsModel(top: 56, left: 272, bottom: 16, right: 16)
        let leftHandedInsets = ViewportSafeInsetsModel(top: 56, left: 16, bottom: 16, right: 272)

        let testPoints: [CGPoint] = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5),
            CGPoint(x: canvasSize.width, y: canvasSize.height),
            CGPoint(x: canvasSize.width * 0.31, y: canvasSize.height * 0.64),
        ]

        for insets in [rightHandedInsets, leftHandedInsets] {
            // Default camera frames canvas center directly onto safeCenter (offset from raw view center!)
            let defaultCam = ViewportCamera(safeInsets: insets)
            let canvasCenter = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
            let projectedCenter = defaultCam.canvasToScreen(
                canvasPoint: canvasCenter,
                viewSize: viewSize,
                canvasSize: canvasSize
            )
            let expectedCenter = defaultCam.safeCenter(in: viewSize)
            #expect(abs(projectedCenter.x - expectedCenter.x) < 1e-3)
            #expect(abs(projectedCenter.y - expectedCenter.y) < 1e-3)
            #expect(abs(projectedCenter.x - viewSize.width * 0.5) > 100.0)

            for cfg in Self.configs {
                var camera = ViewportCamera(
                    panX: cfg.panX,
                    panY: cfg.panY,
                    zoom: cfg.zoom,
                    rotationRad: cfg.rotationRad,
                    flipX: cfg.flipX,
                    safeInsets: insets
                )

                for canvasPt in testPoints {
                    let screenPt = camera.canvasToScreen(
                        canvasPoint: canvasPt,
                        viewSize: viewSize,
                        canvasSize: canvasSize
                    )
                    let recoveredCanvas = camera.screenToCanvas(
                        screenPointYDown: screenPt,
                        viewSize: viewSize,
                        canvasSize: canvasSize
                    )
                    #expect(abs(recoveredCanvas.x - canvasPt.x) < 1e-3)
                    #expect(abs(recoveredCanvas.y - canvasPt.y) < 1e-3)
                }

                // Anchor invariant under safeInsets
                let cursorScreen = CGPoint(x: expectedCenter.x + 85.0, y: expectedCenter.y - 42.0)
                let beforeAnchor = camera.screenToCanvas(
                    screenPointYDown: cursorScreen,
                    viewSize: viewSize,
                    canvasSize: canvasSize
                )
                camera.zoom = 2.4
                camera.rotationRad = 0.55
                camera.flipX.toggle()
                camera.anchorCanvasPoint(
                    beforeAnchor,
                    at: cursorScreen,
                    viewSize: viewSize,
                    canvasSize: canvasSize
                )
                let afterAnchor = camera.screenToCanvas(
                    screenPointYDown: cursorScreen,
                    viewSize: viewSize,
                    canvasSize: canvasSize
                )
                #expect(abs(afterAnchor.x - beforeAnchor.x) < 1e-2)
                #expect(abs(afterAnchor.y - beforeAnchor.y) < 1e-2)

                // Reset preserves safeInsets while resetting camera transforms
                camera.reset()
                #expect(camera.isDefault)
                #expect(camera.safeInsets == insets)
            }
        }
    }

    @Test("AQUA Atelier 4-zone safeInsets and left-handed mirror frame canvas unobstructed across all 5 presets", arguments: CanvasPresetChoice.allCases)
    func aquaAtelier4ZoneSafeInsetsBothHandedness(preset: CanvasPresetChoice) {
        let canvasSize = preset.pixelSize
        let rightHandedAqua = ViewportSafeInsetsModel(top: 74, left: 78, bottom: 78, right: 286)
        let leftHandedAqua = ViewportSafeInsetsModel(top: 74, left: 286, bottom: 78, right: 78)

        let aquaViewSizes: [CGSize] = [
            CGSize(width: 1440, height: 900),
            CGSize(width: 1920, height: 1080),
            CGSize(width: 1200, height: 760),
        ]

        let cornersAndSamples: [CGPoint] = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: canvasSize.width, y: 0),
            CGPoint(x: 0, y: canvasSize.height),
            CGPoint(x: canvasSize.width, y: canvasSize.height),
            CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5),
            CGPoint(x: canvasSize.width * 0.27, y: canvasSize.height * 0.73),
        ]

        for viewSize in aquaViewSizes {
            let rightDefaultCam = ViewportCamera(safeInsets: rightHandedAqua)
            let leftDefaultCam = ViewportCamera(safeInsets: leftHandedAqua)
            let rightCenter = rightDefaultCam.safeCenter(in: viewSize)
            let leftCenter = leftDefaultCam.safeCenter(in: viewSize)

            // Left-handed AQUA safeCenter mirrors right-handed horizontally around view center
            #expect(abs((rightCenter.x + leftCenter.x) - viewSize.width) < 1e-3)
            #expect(abs(rightCenter.y - leftCenter.y) < 1e-3)

            for insets in [rightHandedAqua, leftHandedAqua] {
                let defaultCam = ViewportCamera(safeInsets: insets)
                let expectedCenter = defaultCam.safeCenter(in: viewSize)
                let canvasCenter = CGPoint(x: canvasSize.width * 0.5, y: canvasSize.height * 0.5)
                let projectedCenter = defaultCam.canvasToScreen(
                    canvasPoint: canvasCenter,
                    viewSize: viewSize,
                    canvasSize: canvasSize
                )
                #expect(abs(projectedCenter.x - expectedCenter.x) < 1e-3)
                #expect(abs(projectedCenter.y - expectedCenter.y) < 1e-3)

                // Every sheet corner fits strictly inside the unobstructed 4-zone AQUA safe rect at default zoom
                for corner in cornersAndSamples.prefix(4) {
                    let pt = defaultCam.canvasToScreen(
                        canvasPoint: corner,
                        viewSize: viewSize,
                        canvasSize: canvasSize
                    )
                    #expect(pt.x >= insets.left - 1e-3)
                    #expect(pt.x <= viewSize.width - insets.right + 1e-3)
                    #expect(pt.y >= insets.top - 1e-3)
                    #expect(pt.y <= viewSize.height - insets.bottom + 1e-3)
                }

                // Round-trip, anchor invariance, pan delta, and reset under full camera transforms
                for cfg in Self.configs {
                    var camera = ViewportCamera(
                        panX: cfg.panX,
                        panY: cfg.panY,
                        zoom: cfg.zoom,
                        rotationRad: cfg.rotationRad,
                        flipX: cfg.flipX,
                        safeInsets: insets
                    )

                    for canvasPt in cornersAndSamples {
                        let screenPt = camera.canvasToScreen(
                            canvasPoint: canvasPt,
                            viewSize: viewSize,
                            canvasSize: canvasSize
                        )
                        let recovered = camera.screenToCanvas(
                            screenPointYDown: screenPt,
                            viewSize: viewSize,
                            canvasSize: canvasSize
                        )
                        #expect(abs(recovered.x - canvasPt.x) < 1e-3)
                        #expect(abs(recovered.y - canvasPt.y) < 1e-3)
                    }

                    let cursorScreen = CGPoint(x: expectedCenter.x - 64.0, y: expectedCenter.y + 52.0)
                    let beforeAnchor = camera.screenToCanvas(
                        screenPointYDown: cursorScreen,
                        viewSize: viewSize,
                        canvasSize: canvasSize
                    )
                    camera.zoom = 2.6
                    camera.rotationRad = -0.45
                    camera.flipX.toggle()
                    camera.anchorCanvasPoint(
                        beforeAnchor,
                        at: cursorScreen,
                        viewSize: viewSize,
                        canvasSize: canvasSize
                    )
                    let afterAnchor = camera.screenToCanvas(
                        screenPointYDown: cursorScreen,
                        viewSize: viewSize,
                        canvasSize: canvasSize
                    )
                    #expect(abs(afterAnchor.x - beforeAnchor.x) < 1e-2)
                    #expect(abs(afterAnchor.y - beforeAnchor.y) < 1e-2)

                    camera.reset()
                    #expect(camera.isDefault)
                    #expect(camera.safeInsets == insets)
                }
            }
        }
    }
}
