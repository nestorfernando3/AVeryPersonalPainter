import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import AVeryPersonalPainterCore

/// End-to-end color fidelity against a live headless Rust engine: what the palette shows must be
/// exactly the recipe (and color) the brush paints.
@Suite("Palette Color Fidelity (live headless engine)", .serialized)
@MainActor
struct PaletteColorFidelityTests {
    private func makeAttachedModel() async throws -> (StudioModel, UserDefaults, String) {
        let suite = "org.averypersonalpainter.tests.fidelity.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let bridge = EngineBridge()
        let result = await bridge.attachHeadlessAsync(canvasPreset: .preset2K)
        if case .failure(let error) = result {
            Issue.record("attachHeadlessAsync failed: \(error.userFacingDiagnosticDetail)")
            throw error
        }
        let model = StudioModel(
            userDefaults: defaults,
            recentDocumentsStore: RecentDocumentsStore(defaults: defaults, storageKey: "fidelity.recents", requireExistingFiles: false),
            autosaveManager: AutosaveManager(recoveryDirectory: FileManager.default.temporaryDirectory
                .appendingPathComponent("avpp-fidelity-\(UUID().uuidString)", isDirectory: true)),
            systemRecentDocumentRecorder: { _ in },
            engineBridge: bridge
        )
        return (model, defaults, suite)
    }

    private func p3(_ color: Color) -> (Float, Float, Float) {
        let ns = NSColor(color).usingColorSpace(.displayP3) ?? .black
        return (Float(ns.redComponent), Float(ns.greenComponent), Float(ns.blueComponent))
    }

    private func deltaE(_ a: (Float, Float, Float), _ b: (Float, Float, Float)) -> Double {
        ReferenceImageModel.deltaECIE76DisplayP3(r1: a.0, g1: a.1, b1: a.2, r2: b.0, g2: b.1, b2: b.2)
    }

    private func slotsMatch(_ a: PigmentRecipeModel, _ b: PigmentRecipeModel) -> Bool {
        let ta = max(a.totalWeight, 1e-4)
        let tb = max(b.totalWeight, 1e-4)
        for i in 0..<PigmentRecipeModel.slotCount where abs(a.slots[i] / ta - b.slots[i] / tb) > 0.01 {
            return false
        }
        return abs(a.water - b.water) < 0.01 && abs(a.load - b.load) < 0.01
    }

    private func engineColor(_ model: StudioModel) -> (Float, Float, Float) {
        let t = model.engineBridge.pollTelemetry()
        return (t.activeRecipeR, t.activeRecipeG, t.activeRecipeB)
    }

    @Test("Selecting a curated mix keeps every pigment in the engine brush (no single-pigment collapse)")
    func curatedMixesReachEngineIntact() async throws {
        let (model, defaults, suite) = try await makeAttachedModel()
        defer { defaults.removePersistentDomain(forName: suite) }

        for mix in CuratedSimpleMix.catalog {
            model.selectCuratedMix(mix)
            let painted = model.engineBridge.activePigmentRecipe()
            #expect(slotsMatch(painted, mix.recipe), "Engine brush lost pigments for \(mix.id): \(painted.topComponents)")
            let shown = p3(model.activeDisplayRecipeColor)
            #expect(deltaE(shown, engineColor(model)) < 1.0, "Shown color differs from painted color for \(mix.id)")
        }
    }

    @Test("Gradient picks, saved mixtures, recents and dash blends show exactly what the engine paints")
    func everyPaletteSourceIsWYSIWYG() async throws {
        let (model, defaults, suite) = try await makeAttachedModel()
        defer { defaults.removePersistentDomain(forName: suite) }
        let evaluate = model.recipeColorEvaluator

        // Every gradient mode: disc color at the point == loupe color == engine painted color.
        let anchors = [
            KidneyHarmonyAnchor(angleRadians: -1.5, recipe: .single(slot: 0, water: 0.65, load: 0.72)),
            KidneyHarmonyAnchor(angleRadians: 0.2, recipe: .single(slot: 1, water: 0.65, load: 0.72)),
            KidneyHarmonyAnchor(angleRadians: 2.0, recipe: .single(slot: 6, water: 0.65, load: 0.72)),
        ]
        for mode in KidneyGradientMode.allCases {
            for deg in stride(from: 0, to: 360, by: 45) {
                for radius in [0.25, 0.6, 0.95] {
                    let a = Double(deg) * .pi / 180
                    let sample = KidneyGradientSampler.sample(
                        mode: mode,
                        normalizedPoint: CGPoint(x: cos(a) * radius, y: sin(a) * radius),
                        anchors: anchors,
                        baseRecipe: .single(slot: 10, water: 0.62, load: 0.70),
                        evaluate: evaluate
                    )
                    model.applyKidneyGradientSample(sample)
                    let painted = model.engineBridge.activePigmentRecipe()
                    #expect(slotsMatch(painted, sample.recipe), "\(mode) \(deg)° r\(radius) recipe collapsed")
                    let eng = engineColor(model)
                    #expect(deltaE((sample.achievedR, sample.achievedG, sample.achievedB), eng) < 1.0,
                            "\(mode) \(deg)° r\(radius): loupe color != painted color")
                    #expect(deltaE((sample.targetR, sample.targetG, sample.targetB), eng) < 1.0,
                            "\(mode) \(deg)° r\(radius): disc color != painted color")
                    #expect(deltaE(p3(model.activeDisplayRecipeColor), eng) < 1.0)
                }
            }
        }

        // Saved mixture round-trip.
        let plum = try #require(CuratedSimpleMix.catalog.first { $0.id == "dusk_plum" })
        model.selectCuratedMix(plum)
        _ = model.saveActiveMixture(into: 0)
        model.selectPigmentWell(slot: 1)
        #expect(model.loadSavedMixture(at: 0))
        #expect(slotsMatch(model.engineBridge.activePigmentRecipe(), plum.recipe))
        #expect(deltaE(p3(model.activeDisplayRecipeColor), engineColor(model)) < 1.0)

        // Recent pearl round-trip.
        let recent = try #require(model.recentPaletteColors.first)
        model.selectRecentPaletteColor(recent)
        #expect(slotsMatch(model.engineBridge.activePigmentRecipe(), recent.recipe))
        #expect(deltaE(p3(model.activeDisplayRecipeColor), engineColor(model)) < 1.0)

        // ⌥ dash blend keeps both pigments in the engine.
        model.selectPigmentWell(slot: 0)
        model.blendPigmentIntoActiveRecipe(slot: 1, ratio: 0.35)
        let blended = model.engineBridge.activePigmentRecipe()
        #expect(blended.slots[0] > 0.5 && blended.slots[1] > 0.25, "Dash blend collapsed: \(blended.topComponents)")
        #expect(deltaE(p3(model.activeDisplayRecipeColor), engineColor(model)) < 1.0)

        // Palette previews (wells/pearls) use the same engine model.
        let previews = evaluate(CuratedSimpleMix.catalog.map(\.recipe))
        for (mix, shown) in zip(CuratedSimpleMix.catalog, previews) {
            model.selectCuratedMix(mix)
            #expect(deltaE((shown.r, shown.g, shown.b), engineColor(model)) < 1.0, "Well preview drift for \(mix.id)")
        }

        // Adjusting Water Flow / Pigment Dilution sliders live-updates the displayed swatch to match painted wash.
        model.selectPigmentWell(slot: 0) // PB29 Ultramarine
        model.brushWater = 0.92
        model.brushLoad = 0.16
        let dilutedExpected = try #require(evaluate([model.activeRecipe]).first)
        #expect(deltaE(p3(model.activeDisplayRecipeColor), dilutedExpected) < 1.0)
    }
}
