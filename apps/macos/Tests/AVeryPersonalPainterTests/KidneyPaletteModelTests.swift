import CoreGraphics
import Foundation
import Testing
@testable import AVeryPersonalPainterCore

@Suite("Kidney Palette Banks, Curated Simple Mixes & Center Gradient Engine")
@MainActor
struct KidneyPaletteModelTests {
    private static let defaultPaperP3 = (r: 0.960, g: 0.955, b: 0.935)

    private func makeIsolatedModel() -> (StudioModel, UserDefaults, String, URL) {
        let suiteName = "org.averypersonalpainter.tests.kidney.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("avpp-kidney-test-\(UUID().uuidString)", isDirectory: true)
        let recents = RecentDocumentsStore(
            defaults: defaults,
            storageKey: "test.kidney.recents",
            requireExistingFiles: false
        )
        let autosave = AutosaveManager(recoveryDirectory: tempDir)
        let model = StudioModel(
            userDefaults: defaults,
            recentDocumentsStore: recents,
            autosaveManager: autosave,
            systemRecentDocumentRecorder: { _ in }
        )
        return (model, defaults, suiteName, tempDir)
    }

    private var approx: KidneyRecipeColorEvaluator {
        KidneyGradientSampler.approximateEvaluator(
            catalog: PigmentMetadata.loadFactoryCatalog(),
            customPigments: [:],
            paperP3: Self.defaultPaperP3
        )
    }

    private func luma(_ s: KidneyGradientSample) -> Double {
        0.229 * Double(s.achievedR) + 0.692 * Double(s.achievedG) + 0.079 * Double(s.achievedB)
    }

    @Test("Spectrum ring is a continuous artist color circle of real 1–2 pigment watercolor mixtures")
    func spectrumRingContinuity() {
        var previous: PigmentRecipeModel?
        for i in 0...360 {
            let a = -Double.pi * 0.5 + Double(i) * .pi / 180.0
            let recipe = KidneyGradientSampler.spectrumRecipe(nx: cos(a) * 0.7, ny: sin(a) * 0.7)
            #expect(!recipe.isCleanWater)
            #expect(recipe.topComponents.count >= 1 && recipe.topComponents.count <= 2)
            #expect(abs(recipe.totalWeight - 1.0) < 1e-3)
            #expect(recipe.slots[13] == 0.0, "Transparent spectrum must not inject opaque PW6")
            if let prev = previous {
                var diff: Float = 0
                for s in 0..<PigmentRecipeModel.slotCount { diff += abs(prev.slots[s] - recipe.slots[s]) }
                #expect(diff < 0.25, "Spectrum ring must not jump between distant pigments (step \(i), Δ=\(diff))")
            }
            previous = recipe
        }
        // Every ring pigment sits exactly at its advertised angle.
        for entry in KidneyGradientSampler.spectrumRing {
            let a = KidneyGradientSampler.spectrumAngle(forSlot: entry.slot)!
            let recipe = KidneyGradientSampler.spectrumRecipe(nx: cos(a) * 0.7, ny: sin(a) * 0.7)
            #expect(recipe.dominantSlot == entry.slot)
            #expect(recipe.slots[entry.slot] > 0.95)
        }
    }

    @Test("Gradient samples are WYSIWYG: disc color == loupe color == evaluated recipe color, center is clean water")
    func gradientSamplesAreSelfConsistent() {
        let anchors = [
            KidneyHarmonyAnchor(angleRadians: -1.5, recipe: .single(slot: 0, water: 0.65, load: 0.72)),
            KidneyHarmonyAnchor(angleRadians: 0.0, recipe: .single(slot: 1, water: 0.65, load: 0.72)),
        ]
        for mode in KidneyGradientMode.allCases {
            for deg in stride(from: 0, to: 360, by: 20) {
                for radius in [0.2, 0.5, 0.9] {
                    let a = Double(deg) * .pi / 180
                    let s = KidneyGradientSampler.sample(
                        mode: mode,
                        normalizedPoint: CGPoint(x: cos(a) * radius, y: sin(a) * radius),
                        anchors: anchors,
                        baseRecipe: .single(slot: 4, water: 0.62, load: 0.66),
                        evaluate: approx
                    )
                    let expected = approx([s.recipe])[0]
                    #expect(s.deltaE == 0.0)
                    #expect(s.targetR == s.achievedR && s.targetG == s.achievedG && s.targetB == s.achievedB)
                    #expect(abs(s.achievedR - expected.r) < 1e-6 && abs(s.achievedG - expected.g) < 1e-6)
                }
            }
        }
        let center = KidneyGradientSampler.sample(
            mode: .spectrum, normalizedPoint: .zero, anchors: [], baseRecipe: .cleanWater(water: 0.8), evaluate: approx
        )
        #expect(center.isCleanWater && center.recipe.isCleanWater)
    }

    @Test("Every gradient mode is a seam-free continuous recipe field (no jumps between neighbouring points)", arguments: KidneyGradientMode.allCases)
    func gradientFieldsAreContinuous(mode: KidneyGradientMode) {
        let anchors = [
            KidneyHarmonyAnchor(angleRadians: -1.5, recipe: .single(slot: 0, water: 0.65, load: 0.72)),
            KidneyHarmonyAnchor(angleRadians: -0.6, recipe: CuratedSimpleMix.catalog[5].recipe),
            KidneyHarmonyAnchor(angleRadians: 0.4, recipe: .single(slot: 1, water: 0.65, load: 0.72)),
            KidneyHarmonyAnchor(angleRadians: 1.6, recipe: CuratedSimpleMix.catalog[7].recipe),
            KidneyHarmonyAnchor(angleRadians: 2.8, recipe: .single(slot: 6, water: 0.65, load: 0.72)),
        ]
        let base = CuratedSimpleMix.catalog[3].recipe
        func recipeAt(_ deg: Double, _ r: Double) -> PigmentRecipeModel {
            let a = deg * .pi / 180
            return KidneyGradientSampler.recipe(
                mode: mode, normalizedPoint: CGPoint(x: cos(a) * r, y: sin(a) * r), anchors: anchors, baseRecipe: base
            )
        }
        func delta(_ a: PigmentRecipeModel, _ b: PigmentRecipeModel) -> Float {
            var d: Float = abs(a.water - b.water) + abs(a.load - b.load)
            for s in 0..<PigmentRecipeModel.slotCount { d += abs(a.slots[s] - b.slots[s]) }
            return d
        }
        // Polar lattice: 1° around and 0.01 outward. A seam shows up as a large jump between
        // neighbours; the unavoidable hue convergence at the very center is excluded (r > 0.1).
        for r in stride(from: 0.12, through: 0.98, by: 0.06) {
            for deg in stride(from: 0.0, to: 360.0, by: 1.0) {
                let here = recipeAt(deg, r)
                let around = delta(here, recipeAt(deg + 1.0, r))
                let outward = delta(here, recipeAt(deg, r + 0.01))
                #expect(around < 0.15, "\(mode) angular seam at \(deg)° r\(r): Δ=\(around)")
                #expect(outward < 0.15, "\(mode) radial seam at \(deg)° r\(r): Δ=\(outward)")
            }
        }
    }

    @Test("Spectrum and Harmony deepen from airy wash near the center to masstone at the rim")
    func radialValueRamp() {
        let anchors = [KidneyHarmonyAnchor(angleRadians: 0.0, recipe: .single(slot: 0, water: 0.65, load: 0.72))]
        for mode in [KidneyGradientMode.spectrum, .harmony] {
            var inner = 0.0, outer = 0.0, n = 0.0
            for deg in stride(from: 0, to: 360, by: 15) {
                let a = Double(deg) * .pi / 180
                func at(_ r: Double) -> KidneyGradientSample {
                    KidneyGradientSampler.sample(
                        mode: mode,
                        normalizedPoint: CGPoint(x: cos(a) * r, y: sin(a) * r),
                        anchors: anchors,
                        baseRecipe: .cleanWater(water: 0.8),
                        evaluate: approx
                    )
                }
                let i = at(0.15), o = at(0.97)
                #expect(i.recipe.water > o.recipe.water + 0.3)
                #expect(i.recipe.load < o.recipe.load - 0.5)
                inner += luma(i); outer += luma(o); n += 1
            }
            #expect(inner / n > outer / n + 0.08, "\(mode): inner wash must be lighter than rim masstone")
        }
    }

    @Test("Harmony blends neighboring perimeter pigments into a real two-pigment mixture")
    func harmonyGradientSubtractiveBlending() {
        let anchors = [
            KidneyHarmonyAnchor(angleRadians: -Double.pi * 0.5, recipe: .single(slot: 0, water: 0.65, load: 0.72)),
            KidneyHarmonyAnchor(angleRadians: 0.0, recipe: .single(slot: 1, water: 0.65, load: 0.72)),
            KidneyHarmonyAnchor(angleRadians: Double.pi * 0.5, recipe: .single(slot: 6, water: 0.65, load: 0.72)),
            KidneyHarmonyAnchor(angleRadians: Double.pi, recipe: .single(slot: 10, water: 0.65, load: 0.72)),
        ]
        let mid = -Double.pi * 0.25
        let recipe = KidneyGradientSampler.harmonyRecipe(nx: cos(mid) * 0.85, ny: sin(mid) * 0.85, anchors: anchors)
        #expect(recipe.slots[0] > 0.25, "Expected PB29 contribution in Ultramarine+Yellow midpoint")
        #expect(recipe.slots[1] > 0.25, "Expected PY110 contribution in Ultramarine+Yellow midpoint")
    }

    @Test("Tone modulates value vertically and temperature horizontally")
    func toneGradientAxes() {
        let base = PigmentRecipeModel.single(slot: 4, water: 0.62, load: 0.66)
        let light = KidneyGradientSampler.toneRecipe(nx: 0, ny: -0.92, baseRecipe: base)
        let deep = KidneyGradientSampler.toneRecipe(nx: 0, ny: 0.92, baseRecipe: base)
        let cool = KidneyGradientSampler.toneRecipe(nx: -0.92, ny: 0, baseRecipe: base)
        let warm = KidneyGradientSampler.toneRecipe(nx: 0.92, ny: 0, baseRecipe: base)
        #expect(light.water > deep.water + 0.30)
        #expect(light.load < deep.load - 0.35)
        #expect(cool.slots[7] + cool.slots[0] > 0.25, "Cool side must add cobalt/ultramarine")
        #expect(warm.slots[1] + warm.slots[10] > 0.25, "Warm side must add Indian yellow/sienna")
    }

    @Test("Gradient disc CGImage renders cleanly in Display P3 across all 3 modes with circular alpha mask", arguments: KidneyGradientMode.allCases)
    func gradientDiscImageRendering(mode: KidneyGradientMode) throws {
        let anchors = [
            KidneyHarmonyAnchor(angleRadians: -1.5, recipe: .single(slot: 0, water: 0.65, load: 0.72)),
            KidneyHarmonyAnchor(angleRadians: 0.0, recipe: .single(slot: 1, water: 0.65, load: 0.72)),
            KidneyHarmonyAnchor(angleRadians: 1.5, recipe: .single(slot: 9, water: 0.65, load: 0.72)),
            KidneyHarmonyAnchor(angleRadians: 3.0, recipe: .single(slot: 6, water: 0.65, load: 0.72)),
        ]
        var evaluatedCount = 0
        let counting: KidneyRecipeColorEvaluator = { recipes in
            evaluatedCount += recipes.count
            return self.approx(recipes)
        }
        let img = try #require(
            KidneyGradientSampler.renderGradientDiscCGImage(
                diameterPx: 128,
                gridSize: 48,
                mode: mode,
                anchors: anchors,
                baseRecipe: .single(slot: 0, water: 0.65, load: 0.72),
                evaluate: counting
            )
        )
        #expect(evaluatedCount == 48 * 48, "Disc must be evaluated in a single batched lattice")
        #expect(img.width == 128)
        #expect(img.height == 128)
        #expect(img.colorSpace?.name == CGColorSpace.displayP3)

        let data = try #require(img.dataProvider?.data as Data?)
        #expect(data.count == 128 * 128 * 4)
        #expect(data[3] == 0)
        let centerIdx = (64 * 128 + 64) * 4
        #expect(data[centerIdx + 3] == 255)
    }

    @Test("All 9 curated simple mixes have valid normalized multi-pigment recipes, distinct P3 colors, and es/en labels")
    func curatedSimpleMixesCatalogIntegrity() {
        let catalog = PigmentMetadata.loadFactoryCatalog()
        let mixes = CuratedSimpleMix.catalog
        #expect(mixes.count == 9)

        var previews: [(Float, Float, Float)] = []
        let es = Locale(identifier: "es")
        let en = Locale(identifier: "en")

        for mix in mixes {
            #expect(mix.components.count >= 2, "Each curated mix must combine at least 2 physical pigments")
            let recipe = mix.recipe
            #expect(!recipe.isCleanWater)
            #expect(abs(recipe.totalWeight - 1.0) < 1e-4)
            #expect(recipe.topComponents.count >= 2)

            let p3 = mix.previewDisplayP3(catalog: catalog, paperP3: Self.defaultPaperP3)
            #expect(p3.r.isFinite && p3.g.isFinite && p3.b.isFinite)
            previews.append(p3)

            let esName = StudioL10n.string(String.LocalizationValue(mix.fullNameKey), locale: es)
            let enName = StudioL10n.string(String.LocalizationValue(mix.fullNameKey), locale: en)
            #expect(!esName.isEmpty && !enName.isEmpty)
            #expect(esName != enName, "Expected distinct English translation for curated mix '\(mix.fullNameKey)'")
        }

        // Ensure all 9 mixes are visually distinct colors (no redundant duplicates)
        for i in 0..<previews.count {
            for j in (i + 1)..<previews.count {
                let dE = ReferenceImageModel.deltaECIE76DisplayP3(
                    r1: previews[i].0, g1: previews[i].1, b1: previews[i].2,
                    r2: previews[j].0, g2: previews[j].1, b2: previews[j].2
                )
                #expect(dE > 8.0, "Curated mixes \(mixes[i].id) and \(mixes[j].id) are too visually similar (ΔE=\(dE))")
            }
        }
    }

    @Test("StudioModel curated mix selection, dash blending (+35%), recent color pearls, and bank/gradient persistence")
    func studioModelKidneyPaletteWorkflow() throws {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        // Starts with 3 curated starter recent pearls
        #expect(model.recentPaletteColors.count == StudioModel.maxRecentPaletteColors)
        #expect(model.selectedKidneyBank == .essential)
        #expect(model.selectedKidneyGradientMode == .spectrum)

        // Bank and gradient mode persist via UserDefaults
        model.selectedKidneyBank = .mixes
        model.selectedKidneyGradientMode = .harmony

        let reloaded = StudioModel(
            userDefaults: defaults,
            recentDocumentsStore: RecentDocumentsStore(defaults: defaults, storageKey: "test.kidney.recents2", requireExistingFiles: false),
            autosaveManager: AutosaveManager(recoveryDirectory: tempDir)
        )
        #expect(reloaded.selectedKidneyBank == .mixes)
        #expect(reloaded.selectedKidneyGradientMode == .harmony)

        // Selecting a curated simple mix applies its real multi-pigment recipe and switches off dry tools
        model.selectTool(.graphite2B)
        let janesGrey = try #require(CuratedSimpleMix.catalog.first { $0.id == "janes_grey" })
        model.selectCuratedMix(janesGrey)
        #expect(model.selectedTool.usesPigmentLoad)
        #expect(model.activeRecipe.slots[0] > 0.45 && model.activeRecipe.slots[10] > 0.40)

        // Dash-blending (+35%) a pigment into Ultramarine yields a true 65/35 binary mixture
        model.selectPigmentWell(slot: 0) // PB29 Ultramarine
        model.blendPigmentIntoActiveRecipe(slot: 1, ratio: 0.35) // +35% PY110 Indian Yellow
        #expect(abs(model.activeRecipe.slots[0] - 0.65) < 0.02)
        #expect(abs(model.activeRecipe.slots[1] - 0.35) < 0.02)

        // Previous Ultramarine rotated into recent pearls without exceeding max count
        #expect(model.recentPaletteColors.count == StudioModel.maxRecentPaletteColors)
        #expect(model.recentPaletteColors.first?.recipe.dominantSlot == 0)

        // Applying a center gradient sample updates active recipe cleanly
        let gradSample = KidneyGradientSampler.sample(
            mode: .spectrum,
            normalizedPoint: CGPoint(x: 0.50, y: -0.25),
            anchors: [],
            baseRecipe: model.activeRecipe,
            evaluate: model.recipeColorEvaluator
        )
        model.applyKidneyGradientSample(gradSample)
        #expect(model.activeRecipe == gradSample.recipe)
        #expect(model.recentPaletteColors.count == StudioModel.maxRecentPaletteColors)
    }

    @Test("Curated mix names persist cleanly into activeRecipeTitle, saved mixtures, and compact well labels")
    func curatedAndSavedRecipeNamingAndCompactLabels() throws {
        let (model, defaults, suiteName, tempDir) = makeIsolatedModel()
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let sky = try #require(CuratedSimpleMix.catalog.first { $0.id == "sky_wash" })
        model.selectCuratedMix(sky)
        #expect(model.activeNamedRecipeTitle == sky.fullName)
        #expect(model.activeRecipeTitle == sky.fullName)

        let savedSlot = try #require(model.saveActiveMixture(into: 0))
        #expect(savedSlot == 0)
        #expect(model.savedMixtures[0]?.name == sky.fullName)
        #expect(KidneyPaletteFormatting.compactSavedWellLabel(name: sky.fullName, slotIndex: 0) == sky.shortName)

        // Switching to a pure pigment clears the curated named title
        model.selectPigmentWell(slot: 0)
        #expect(model.activeNamedRecipeTitle == nil)

        // Loading the saved mixture restores its friendly name
        #expect(model.loadSavedMixture(at: 0))
        #expect(model.activeNamedRecipeTitle == sky.fullName)

        // Rinsing clears the friendly name back to Clean Water
        model.rinseBrush()
        #expect(model.activeNamedRecipeTitle == nil)

        // Generic auto-mix prefixes strip cleanly so pigment codes stay visible instead of "Mix ·…"
        #expect(KidneyPaletteFormatting.compactSavedWellLabel(name: "Mezcla · PB28 + PB29", slotIndex: 1) == "PB28+")
        #expect(KidneyPaletteFormatting.compactSavedWellLabel(name: "Mix · PR177 + PY110", slotIndex: 2) == "PR177+")
        #expect(KidneyPaletteFormatting.compactSavedWellLabel(name: "Atardecer", slotIndex: 3) == "Atarde…")
        #expect(KidneyPaletteFormatting.compactSavedWellLabel(name: "   ", slotIndex: 4) == "#5")
    }
}
