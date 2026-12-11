import Foundation
import Testing
@testable import AVeryPersonalPainterCore

@Suite("String Catalog (Localizable.xcstrings) Integrity & Live es/en Runtime Resolution")
struct LocalizationCatalogTests {
    private static var resourcesDirectory: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // AVeryPersonalPainterTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // macos
            .appendingPathComponent("Sources/AVeryPersonalPainterCore/Resources", isDirectory: true)
    }

    @Test("Localizable.xcstrings is valid String Catalog v1.0 JSON with complete es and en translations")
    func xcstringsJSONSchemaAndCompleteness() throws {
        let catalogURL = Self.resourcesDirectory.appendingPathComponent("Localizable.xcstrings")
        let data = try Data(contentsOf: catalogURL)
        let root = try #require(
            try JSONSerialization.jsonObject(with: data) as? [String: Any],
            "Localizable.xcstrings must decode as a JSON object"
        )

        #expect(root["sourceLanguage"] as? String == "es")
        #expect(root["version"] as? String == "1.0")

        let strings = try #require(
            root["strings"] as? [String: Any],
            "Localizable.xcstrings must contain a 'strings' dictionary"
        )
        #expect(strings.count >= 600, "Expected comprehensive catalog coverage across app and core")

        var missingES: [String] = []
        var missingEN: [String] = []

        for (key, rawEntry) in strings {
            guard let entry = rawEntry as? [String: Any],
                  let localizations = entry["localizations"] as? [String: Any] else {
                missingES.append(key)
                missingEN.append(key)
                continue
            }

            let esUnit = (localizations["es"] as? [String: Any])?["stringUnit"] as? [String: Any]
            let enUnit = (localizations["en"] as? [String: Any])?["stringUnit"] as? [String: Any]

            let esVal = esUnit?["value"] as? String ?? ""
            let enVal = enUnit?["value"] as? String ?? ""

            if esVal.isEmpty { missingES.append(key) }
            if enVal.isEmpty { missingEN.append(key) }
        }

        #expect(missingES.isEmpty, "Missing Spanish values for: \(missingES.prefix(5))")
        #expect(missingEN.isEmpty, "Missing English values for: \(missingEN.prefix(5))")
    }

    @Test("Synchronized es.lproj and en.lproj Localizable.strings match Localizable.xcstrings 1-to-1")
    func compiledStringsTablesMatchCatalogParity() throws {
        let catalogURL = Self.resourcesDirectory.appendingPathComponent("Localizable.xcstrings")
        let esURL = Self.resourcesDirectory.appendingPathComponent("es.lproj/Localizable.strings")
        let enURL = Self.resourcesDirectory.appendingPathComponent("en.lproj/Localizable.strings")

        let catalogData = try Data(contentsOf: catalogURL)
        let root = try #require(try JSONSerialization.jsonObject(with: catalogData) as? [String: Any])
        let catalogStrings = try #require(root["strings"] as? [String: Any])

        let esTable = try #require(NSDictionary(contentsOf: esURL) as? [String: String])
        let enTable = try #require(NSDictionary(contentsOf: enURL) as? [String: String])

        #expect(Set(esTable.keys) == Set(catalogStrings.keys))
        #expect(Set(enTable.keys) == Set(catalogStrings.keys))

        for (key, rawEntry) in catalogStrings {
            let localizations = (rawEntry as? [String: Any])?["localizations"] as? [String: Any]
            let expectedES = ((localizations?["es"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
            let expectedEN = ((localizations?["en"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
            #expect(esTable[key] == expectedES)
            #expect(enTable[key] == expectedEN)
        }
    }

    @Test("StudioL10n resolves plain and interpolated keys cleanly in both Spanish (es) and English (en)")
    func liveRuntimeResolutionInSpanishAndEnglish() {
        let es = Locale(identifier: "es")
        let en = Locale(identifier: "en")

        // Core plain strings: menus, error recovery, tools, alerts, chrome
        #expect(StudioL10n.string("Obra sin título", locale: es) == "Obra sin título")
        #expect(StudioL10n.string("Obra sin título", locale: en) == "Untitled Artwork")

        #expect(StudioL10n.string("Guardar como…", locale: es) == "Guardar como…")
        #expect(StudioL10n.string("Guardar como…", locale: en) == "Save As…")

        #expect(StudioL10n.string("Recrear motor gráfico", locale: es) == "Recrear motor gráfico")
        #expect(StudioL10n.string("Recrear motor gráfico", locale: en) == "Recreate Graphics Engine")

        #expect(StudioL10n.string("Humedad del papel (%HR)", locale: es) == "Humedad del papel (%HR)")
        #expect(StudioL10n.string("Humedad del papel (%HR)", locale: en) == "Paper Humidity (%RH)")

        #expect(StudioL10n.string("Enjuaga el útil con agua limpia (carga 0%)", locale: es) == "Enjuaga el útil con agua limpia (carga 0%)")
        #expect(StudioL10n.string("Enjuaga el útil con agua limpia (carga 0%)", locale: en) == "Rinses the brush with clean water (0% load)")

        #expect(StudioL10n.string("Guardando obra…", locale: es) == "Guardando obra…")
        #expect(StudioL10n.string("Guardando obra…", locale: en) == "Saving artwork…")

        // Interpolated strings (Strings, Ints, and escaped %% signs)
        #expect(
            StudioL10n.string("No se pudo guardar «\("paisaje.avpp")»", locale: es)
                == "No se pudo guardar «paisaje.avpp»"
        )
        #expect(
            StudioL10n.string("No se pudo guardar «\("paisaje.avpp")»", locale: en)
                == "Could not save “paisaje.avpp”"
        )

        #expect(
            StudioL10n.string("Agua \(65)% · Carga \(40)%", locale: es)
                == "Agua 65% · Carga 40%"
        )
        #expect(
            StudioL10n.string("Agua \(65)% · Carga \(40)%", locale: en)
                == "Water 65% · Load 40%"
        )

        #expect(
            StudioL10n.string("Pocillo \(2) reemplazado", locale: es)
                == "Pocillo 2 reemplazado"
        )
        #expect(
            StudioL10n.string("Pocillo \(2) reemplazado", locale: en)
                == "Well 2 replaced"
        )

        #expect(
            StudioL10n.string(
                "Incompatibilidad de ABI entre la app y el motor nativo: se esperaba la versión \(1), pero se encontró la versión \(2).",
                locale: en
            ) == "ABI mismatch between the app and native engine: expected version 1, found version 2."
        )

        #expect(
            StudioL10n.string("Capas del soporte (\(3) · \("Seco"))", locale: en)
                == "Support layers (3 · Seco)"
        )
    }
}
