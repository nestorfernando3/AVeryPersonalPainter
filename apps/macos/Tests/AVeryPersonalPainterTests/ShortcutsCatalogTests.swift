import Foundation
import Testing
@testable import AVeryPersonalPainterCore

@Suite("ShortcutsCatalog Completeness, Uniqueness & Accessibility Safety")
struct ShortcutsCatalogTests {
    @Test("Every StudioShortcutID is cataloged once with non-empty labels and unique menu/canvas keys")
    func catalogCompletenessAndUniqueness() {
        let allEntries = ShortcutsCatalog.all
        let allIDs = allEntries.map(\.id)

        // Exact 1-to-1 coverage of StudioShortcutID.allCases
        #expect(allEntries.count == StudioShortcutID.allCases.count)
        #expect(Set(allIDs) == Set(StudioShortcutID.allCases))

        var seenMenuBindings = Set<MenuKeyBinding>()
        var seenCanvasChars = Set<String>()

        for entry in allEntries {
            #expect(!entry.displayKeys.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!entry.menuTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(!entry.guideLabel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            #expect(ShortcutsCatalog.entry(for: entry.id) == entry)

            if let menuBinding = entry.menuBinding {
                let normalized = MenuKeyBinding(
                    key: menuBinding.key.lowercased(),
                    modifiers: menuBinding.modifiers
                )
                #expect(!normalized.key.isEmpty)
                #expect(!normalized.modifiers.isEmpty, "Top-level menu shortcuts must require a modifier key")
                #expect(normalized.key != "\t", "Tab must never be bound as a global menu shortcut")
                #expect(normalized.key != " ", "Space must never be bound as a global menu shortcut")
                #expect(
                    seenMenuBindings.insert(normalized).inserted,
                    "Duplicate menu key binding \(normalized.key) with modifiers \(normalized.modifiers.rawValue)"
                )
            }

            if case .singleCharacter(let key) = entry.canvasBinding {
                let lowered = key.lowercased()
                #expect(lowered.count == 1)
                #expect(
                    seenCanvasChars.insert(lowered).inserted,
                    "Duplicate canvas single-character shortcut '\(lowered)'"
                )
            }
        }

        // Every category contains at least one entry and partitions the full catalog
        let partitionedCount = StudioShortcutCategory.allCases.reduce(0) { sum, category in
            let subset = ShortcutsCatalog.entries(in: category)
            #expect(!subset.isEmpty)
            return sum + subset.count
        }
        #expect(partitionedCount == allEntries.count)
    }

    @Test("Tab is never hijacked and Space only triggers canvas pan when modifier-free")
    func accessibilitySafeTabAndSpaceDispatch() {
        // Tab must NEVER be consumed by canvas dispatch
        #expect(
            ShortcutsCatalog.canvasDispatch(
                forKeyCode: ShortcutsCatalog.tabKeyCode,
                charactersIgnoringModifiers: "\t",
                hasModifierKeys: false
            ) == nil
        )
        #expect(
            ShortcutsCatalog.canvasDispatch(
                forKeyCode: ShortcutsCatalog.tabKeyCode,
                charactersIgnoringModifiers: "\t",
                hasModifierKeys: true
            ) == nil
        )

        // Focus mode lives on Control-Command-F, not Tab
        let focusEntry = ShortcutsCatalog.entry(for: .toggleFocusMode)
        #expect(focusEntry.displayKeys == "⌃⌘F")
        #expect(focusEntry.menuBinding == MenuKeyBinding(key: "f", modifiers: [.control, .command]))
        #expect(focusEntry.canvasBinding == nil)

        // Space only dispatches pan hold on modifier-free canvas keyDown, and releases cleanly
        #expect(
            ShortcutsCatalog.canvasDispatch(
                forKeyCode: ShortcutsCatalog.spaceKeyCode,
                charactersIgnoringModifiers: " ",
                hasModifierKeys: false
            ) == .panCanvasHold
        )
        #expect(
            ShortcutsCatalog.canvasDispatch(
                forKeyCode: ShortcutsCatalog.spaceKeyCode,
                charactersIgnoringModifiers: " ",
                hasModifierKeys: true
            ) == nil
        )
        #expect(
            ShortcutsCatalog.canvasReleaseDispatch(
                forKeyCode: ShortcutsCatalog.spaceKeyCode,
                charactersIgnoringModifiers: " "
            ) == .panCanvasHold
        )
    }

    @Test("Authoritative menu bindings and canvas single-letter dispatches match documented shortcuts")
    func authoritativeMenuAndCanvasBindings() {
        #expect(ShortcutsCatalog.entry(for: .resetRotation).menuBinding == MenuKeyBinding(key: "0", modifiers: [.command, .option]))
        #expect(ShortcutsCatalog.entry(for: .zoomIn).menuBinding == MenuKeyBinding(key: "=", modifiers: [.command]))
        #expect(ShortcutsCatalog.entry(for: .zoomOut).menuBinding == MenuKeyBinding(key: "-", modifiers: [.command]))
        #expect(ShortcutsCatalog.entry(for: .newLayer).menuBinding == MenuKeyBinding(key: "n", modifiers: [.command, .shift]))
        #expect(ShortcutsCatalog.entry(for: .duplicateLayer).menuBinding == MenuKeyBinding(key: "j", modifiers: [.command]))
        #expect(ShortcutsCatalog.entry(for: .mergeLayerDown).menuBinding == MenuKeyBinding(key: "e", modifiers: [.command]))
        #expect(ShortcutsCatalog.entry(for: .rotateLeft15).menuBinding == MenuKeyBinding(key: "[", modifiers: [.command, .option]))
        #expect(ShortcutsCatalog.entry(for: .rotateRight15).menuBinding == MenuKeyBinding(key: "]", modifiers: [.command, .option]))
        #expect(ShortcutsCatalog.entry(for: .sampleCanvasPhysical).menuBinding == MenuKeyBinding(key: "i", modifiers: [.command, .option]))
        #expect(ShortcutsCatalog.entry(for: .dryInstantly).menuBinding == MenuKeyBinding(key: "d", modifiers: [.command]))

        // Escape dismisses overlays
        #expect(
            ShortcutsCatalog.canvasDispatch(
                forKeyCode: ShortcutsCatalog.escapeKeyCode,
                charactersIgnoringModifiers: "\u{1B}",
                hasModifierKeys: false
            ) == .dismissOverlay
        )

        // Single-letter canvas shortcuts dispatch only when modifier-free
        let expectedLetters: [(String, CanvasShortcutDispatch)] = [
            ("b", .toggleBrushGallery),
            ("p", .togglePalette),
            ("w", .rinseBrush),
            ("d", .dryInstantly),
            ("i", .sampleCanvasPhysical),
            ("r", .rotateCanvasHold),
            ("f", .toggleFlipX),
            ("0", .fitToWindow),
            ("[", .decreaseBrushSize),
            ("]", .increaseBrushSize),
        ]
        for (char, expected) in expectedLetters {
            #expect(
                ShortcutsCatalog.canvasDispatch(
                    forKeyCode: 0,
                    charactersIgnoringModifiers: char,
                    hasModifierKeys: false
                ) == expected
            )
            #expect(
                ShortcutsCatalog.canvasDispatch(
                    forKeyCode: 0,
                    charactersIgnoringModifiers: char,
                    hasModifierKeys: true
                ) == nil
            )
        }

        // Favorite slots 1..6 dispatch cleanly; 7 does not
        for digit in 1...6 {
            #expect(
                ShortcutsCatalog.canvasDispatch(
                    forKeyCode: 0,
                    charactersIgnoringModifiers: "\(digit)",
                    hasModifierKeys: false
                ) == .selectFavoriteTool(digit)
            )
        }
        #expect(
            ShortcutsCatalog.canvasDispatch(
                forKeyCode: 0,
                charactersIgnoringModifiers: "7",
                hasModifierKeys: false
            ) == nil
        )

        // Spring-loaded release dispatch for R and I
        #expect(ShortcutsCatalog.canvasReleaseDispatch(forKeyCode: 15, charactersIgnoringModifiers: "R") == .rotateCanvasHold)
        #expect(ShortcutsCatalog.canvasReleaseDispatch(forKeyCode: 34, charactersIgnoringModifiers: "i") == .sampleCanvasPhysical)
        #expect(ShortcutsCatalog.canvasReleaseDispatch(forKeyCode: 11, charactersIgnoringModifiers: "b") == nil)
    }
}
