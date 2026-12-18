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

    @Test("Artist hue wheel progresses monotonically around 360° with zero seam jump")
    func artistHueWheelMonotonicity() {
        let steps = 180
        var prevHue: Double?
        var totalPositiveDelta = 0.0

        for i in 0...steps {
            let theta = -Double.pi * 0.5 + (Double(i) / Double(steps)) * (Double.pi * 2.0)
            let hue = KidneyGradientSampler.artistWheelHueDegrees(forAngleRadians: theta)
            #expect(hue.isFinite && hue >= 0.0 && hue < 360.0)
            if let prev = prevHue {
                var diff = hue - prev
                if diff < -180.0 { diff += 360.0 }
                if diff > 180.0 { diff -= 360.0 }
                #expect(diff >= -0.001, "Hue must progress monotonically clockwise; got step \(diff) at step \(i)")
                #expect(diff < 12.0, "Hue must not jump discontinuously; got step \(diff) at step \(i)")
                totalPositiveDelta += diff
            }
            prevHue = hue
        }

        // One full revolution must advance by exactly 360°
        #expect(abs(totalPositiveDelta - 360.0) < 0.25)
    }

    @Test("Spectrum gradient resolves 144 disc samples into valid physical watercolor recipes with bright center and deep rim")
    func spectrumGradientPhysicalRecipesAndValueRamp() {
        let catalog = PigmentMetadata.loadFactoryCatalog()
        #expect(catalog.count == 14)

        // Dead center yields clean water wash
        let centerSample = KidneyGradientSampler.sampleSpectrum(
            normalizedPoint: .zero,
            catalog: catalog,
            paperP3: Self.defaultPaperP3,
            allowOpaqueWhite: false
        )
        #expect(centerSample.isCleanWater)
        #expect(centerSample.recipe.isCleanWater)

        var innerLumaSum = 0.0
        var outerLumaSum = 0.0
        var angleCount = 0

        for deg in stride(from: 0, to: 360, by: 10) {
            let rad = Double(deg) * .pi / 180.0
            let cosA = cos(rad)
            let sinA = sin(rad)
            angleCount += 1

            for radius in [0.22, 0.45, 0.65, 0.96] {
                let sample = KidneyGradientSampler.sampleSpectrum(
                    normalizedPoint: CGPoint(x: cosA * radius, y: sinA * radius),
                    catalog: catalog,
                    paperP3: Self.defaultPaperP3,
                    allowOpaqueWhite: false
                )
                #expect(!sample.isCleanWater)
                #expect(sample.recipe.totalWeight > 0.95 && sample.recipe.totalWeight <= 1.05)
                #expect(sample.achievedR.isFinite && sample.achievedG.isFinite && sample.achievedB.isFinite)
                #expect(sample.recipe.slots[13] == 0.0, "Transparent watercolor spectrum must not inject opaque PW6")

                let luma = 0.229 * Double(sample.achievedR) + 0.692 * Double(sample.achievedG) + 0.079 * Double(sample.achievedB)
                if radius == 0.22 { innerLumaSum += luma }
                if radius == 0.96 { outerLumaSum += luma }
            }
        }

        let avgInnerLuma = innerLumaSum / Double(angleCount)
        let avgOuterLuma = outerLumaSum / Double(angleCount)
        #expect(avgInnerLuma > avgOuterLuma + 0.25, "Inner watercolor wash (\(avgInnerLuma)) must be substantially lighter than outer masstone rim (\(avgOuterLuma))")
    }

    @Test("Harmony gradient blends neighboring perimeter pigments subtractively with zero solver error")
    func harmonyGradientSubtractiveBlending() {
        let catalog = PigmentMetadata.loadFactoryCatalog()
        let anchors = [
            KidneyHarmonyAnchor(angleRadians: -Double.pi * 0.5, recipe: .single(slot: 0, water: 0.65, load: 0.72)), // Top: PB29 Ultramarine
            KidneyHarmonyAnchor(angleRadians: 0.0, recipe: .single(slot: 1, water: 0.65, load: 0.72)),              // Right: PY110 Indian Yellow
            KidneyHarmonyAnchor(angleRadians: Double.pi * 0.5, recipe: .single(slot: 6, water: 0.65, load: 0.72)),  // Bottom: PR177 Alizarin
            KidneyHarmonyAnchor(angleRadians: Double.pi, recipe: .single(slot: 10, water: 0.65, load: 0.72)),       // Left: PBr7 Burnt Sienna
        ]

        // Midpoint between Ultramarine (top, -90°) and Indian Yellow (right, 0°) -> -45°
        let midAngle = -Double.pi * 0.25
        let sample = KidneyGradientSampler.sampleHarmony(
            normalizedPoint: CGPoint(x: cos(midAngle) * 0.85, y: sin(midAngle) * 0.85),
            anchors: anchors,
            catalog: catalog,
            customPigments: [:],
            paperP3: Self.defaultPaperP3
        )

        #expect(!sample.isCleanWater)
        #expect(sample.deltaE == 0.0)
        #expect(sample.recipe.slots[0] > 0.25, "Expected PB29 contribution in Ultramarine+Yellow midpoint")
        #expect(sample.recipe.slots[1] > 0.25, "Expected PY110 contribution in Ultramarine+Yellow midpoint")
        // Subtractive mixture of blue + yellow should yield green-dominant channel
        #expect(sample.achievedG > sample.achievedR && sample.achievedG >= sample.achievedB * 0.85)
    }

    @Test("Tone gradient modulates value vertically (up lighter, down deeper) and temperature horizontally (left cooler, right warmer)")
    func toneGradientAxes() {
        let catalog = PigmentMetadata.loadFactoryCatalog()
        let base = PigmentRecipeModel.single(slot: 4, water: 0.62, load: 0.66) // Yellow Ochre

        let lightSample = KidneyGradientSampler.sampleTone(
            normalizedPoint: CGPoint(x: 0.0, y: -0.92),
            baseRecipe: base,
            catalog: catalog,
            customPigments: [:],
            paperP3: Self.defaultPaperP3
        )
        let deepSample = KidneyGradientSampler.sampleTone(
            normalizedPoint: CGPoint(x: 0.0, y: 0.92),
            baseRecipe: base,
            catalog: catalog,
            customPigments: [:],
            paperP3: Self.defaultPaperP3
        )
        let coolSample = KidneyGradientSampler.sampleTone(
            normalizedPoint: CGPoint(x: -0.92, y: 0.0),
            baseRecipe: base,
            catalog: catalog,
            customPigments: [:],
            paperP3: Self.defaultPaperP3
        )
        let warmSample = KidneyGradientSampler.sampleTone(
            normalizedPoint: CGPoint(x: 0.92, y: 0.0),
            baseRecipe: base,
            catalog: catalog,
            customPigments: [:],
            paperP3: Self.defaultPaperP3
        )

        #expect(lightSample.recipe.water > deepSample.recipe.water + 0.30)
        #expect(lightSample.recipe.load < deepSample.recipe.load - 0.35)

        let lightLuma = 0.229 * lightSample.achievedR + 0.692 * lightSample.achievedG + 0.079 * lightSample.achievedB
        let deepLuma = 0.229 * deepSample.achievedR + 0.692 * deepSample.achievedG + 0.079 * deepSample.achievedB
        #expect(lightLuma > deepLuma + 0.20)

        let coolBlueBias = coolSample.achievedB - coolSample.achievedR
        let warmBlueBias = warmSample.achievedB - warmSample.achievedR
        #expect(coolBlueBias > warmBlueBias + 0.08, "Left cool shift must increase blue relative to red compared to right warm shift")
    }

    @Test("Gradient disc CGImage renders cleanly in Display P3 across all 3 modes with circular alpha mask", arguments: KidneyGradientMode.allCases)
    func gradientDiscImageRendering(mode: KidneyGradientMode) throws {
        let catalog = PigmentMetadata.loadFactoryCatalog()
        let anchors = [
            KidneyHarmonyAnchor(angleRadians: -1.5, recipe: .single(slot: 0, water: 0.65, load: 0.72)),
            KidneyHarmonyAnchor(angleRadians: 0.0, recipe: .single(slot: 1, water: 0.65, load: 0.72)),
            KidneyHarmonyAnchor(angleRadians: 1.5, recipe: .single(slot: 9, water: 0.65, load: 0.72)),
            KidneyHarmonyAnchor(angleRadians: 3.0, recipe: .single(slot: 6, water: 0.65, load: 0.72)),
        ]
        let img = try #require(
            KidneyGradientSampler.renderGradientDiscCGImage(
                diameterPx: 128,
                mode: mode,
                anchors: anchors,
                baseRecipe: .single(slot: 0, water: 0.65, load: 0.72),
                catalog: catalog,
                customPigments: [:],
                paperP3: Self.defaultPaperP3
            )
        )
        #expect(img.width == 128)
        #expect(img.height == 128)
        #expect(img.colorSpace?.name == CGColorSpace.displayP3)

        let data = try #require(img.dataProvider?.data as Data?)
        #expect(data.count == 128 * 128 * 4)

        // Corner pixel (0, 0) must be transparent outside the circular disc
        #expect(data[3] == 0)
        // Center pixel (64, 64) must be fully opaque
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
        let gradSample = KidneyGradientSampler.sampleSpectrum(
            normalizedPoint: CGPoint(x: 0.50, y: -0.25),
            catalog: model.factoryPigments,
            paperP3: model.activePaperDisplayP3(),
            allowOpaqueWhite: false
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
