import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import AVeryPersonalPainterCore

@Suite("Liquid Glass WCAG AA Display P3 Contrast & Color Token Verification")
struct AccessibilityContrastTests {
    private static let schemeContrastPairs: [(scheme: ColorScheme, contrast: ColorSchemeContrast, label: String)] = [
        (.light, .standard, "Light/Standard"),
        (.light, .increased, "Light/Increased"),
        (.dark, .standard, "Dark/Standard"),
        (.dark, .increased, "Dark/Increased"),
    ]

    private func glassBacking(for scheme: ColorScheme) -> LiquidGlassColorTokens.P3Color {
        scheme == .dark
            ? LiquidGlassColorTokens.glassApproximationDark
            : LiquidGlassColorTokens.glassApproximationLight
    }

    @Test("Display P3 to sRGB conversion and WCAG 2.1 relative luminance produce finite, accurate ratios")
    func displayP3ToSrgbConversionAndLuminanceSanity() throws {
        let black = LiquidGlassColorTokens.P3Color(red: 0, green: 0, blue: 0)
        let white = LiquidGlassColorTokens.P3Color(red: 1, green: 1, blue: 1)
        let blackOnWhite = LiquidGlassColorTokens.contrastRatio(foreground: black, background: white)
        let whiteOnBlack = LiquidGlassColorTokens.contrastRatio(foreground: white, background: black)
        #expect(blackOnWhite.isFinite)
        #expect(abs(blackOnWhite - 21.0) < 1e-3)
        #expect(abs(whiteOnBlack - 21.0) < 1e-3)

        let neutral = LiquidGlassColorTokens.P3Color(red: 0.5, green: 0.5, blue: 0.5)
        let selfRatio = LiquidGlassColorTokens.contrastRatio(foreground: neutral, background: neutral)
        #expect(abs(selfRatio - 1.0) < 1e-6)

        // Wide-gamut Display P3 primaries must convert cleanly to finite clamped sRGB 0...1 components.
        let p3Red = LiquidGlassColorTokens.P3Color(red: 1.0, green: 0.0, blue: 0.0)
        let srgbRed = try #require(LiquidGlassColorTokens.srgbComponents(from: p3Red.cgColor))
        #expect(srgbRed.red.isFinite && srgbRed.green.isFinite && srgbRed.blue.isFinite)
        #expect((0.0...1.0).contains(srgbRed.red))
        #expect((0.0...1.0).contains(srgbRed.green))
        #expect((0.0...1.0).contains(srgbRed.blue))
        #expect(srgbRed.red > 0.9)

        let neutralSrgb = try #require(LiquidGlassColorTokens.srgbComponents(from: neutral.cgColor))
        #expect(abs(neutralSrgb.red - 0.5) < 0.02)
        #expect(abs(neutralSrgb.green - 0.5) < 0.02)
        #expect(abs(neutralSrgb.blue - 0.5) < 0.02)

        // Translucent foreground compositing reduces contrast relative to opaque ink.
        let translucentInk = LiquidGlassColorTokens.Ramp.inkLightP3.opacity(0.60)
        let bg = LiquidGlassColorTokens.Ramp.surfaceLightP3
        let opaqueContrast = LiquidGlassColorTokens.contrastRatio(
            foreground: LiquidGlassColorTokens.Ramp.inkLightP3,
            background: bg
        )
        let translucentContrast = LiquidGlassColorTokens.contrastRatio(
            foreground: translucentInk,
            background: bg
        )
        #expect(translucentContrast > 1.0)
        #expect(translucentContrast < opaqueContrast)

        // SwiftUI Color overload agrees closely with P3Color overload.
        let swiftUIRatio = try #require(
            LiquidGlassColorTokens.contrastRatio(
                foreground: LiquidGlassColorTokens.color(.onSurface, for: .light, contrast: .increased),
                background: LiquidGlassColorTokens.color(.surface, for: .light, contrast: .increased)
            )
        )
        let p3Ratio = LiquidGlassColorTokens.contrastRatio(
            foreground: LiquidGlassColorTokens.p3Token(.onSurface, for: .light, contrast: .increased),
            background: LiquidGlassColorTokens.p3Token(.surface, for: .light, contrast: .increased)
        )
        #expect(swiftUIRatio.isFinite)
        #expect(abs(swiftUIRatio - p3Ratio) < 0.15)
    }

    @Test("All semantic text roles satisfy WCAG AA (>= 4.5:1) against studio surfaces across Light, Dark, and Increased Contrast")
    func semanticTextRolesMeetWCAGAA() {
        let requiredTextRoles: [LiquidGlassColorTokens.Role] = [
            .onSurface,
            .onSurfaceMuted,
            .accentText,
            .wet,
            .dry,
            .success,
            .warning,
            .destructive,
            .highlight,
            .terracotta,
            .glaze,
        ]

        for entry in Self.schemeContrastPairs {
            let surface = LiquidGlassColorTokens.p3Token(.surface, for: entry.scheme, contrast: entry.contrast)
            let glass = glassBacking(for: entry.scheme)
            let solidWash = LiquidGlassColorTokens.fallbackSurfaceWashP3(
                for: entry.scheme,
                reduceTransparency: true
            )

            for role in requiredTextRoles {
                #expect(role.requiresTextContrast, "\(role) should require text contrast")
                let fg = LiquidGlassColorTokens.p3Token(role, for: entry.scheme, contrast: entry.contrast)

                for (bgName, bg) in [("surface", surface), ("glassBacking", glass), ("reduceTransparencyWash", solidWash)] {
                    let ratio = LiquidGlassColorTokens.contrastRatio(foreground: fg, background: bg)
                    #expect(ratio.isFinite, "\(entry.label) \(role) on \(bgName) ratio must be finite")
                    #expect(
                        ratio >= 4.5,
                        "\(entry.label) \(role) on \(bgName) failed WCAG AA text 4.5:1 (got \(String(format: "%.2f", ratio)):1)"
                    )
                }
            }

            // Increased contrast mode must never regress primary/secondary/accent text contrast vs standard.
            if entry.contrast == .increased {
                for role in [LiquidGlassColorTokens.Role.onSurface, .onSurfaceMuted, .accentText, .destructive] {
                    let highFg = LiquidGlassColorTokens.p3Token(role, for: entry.scheme, contrast: .increased)
                    let stdFg = LiquidGlassColorTokens.p3Token(role, for: entry.scheme, contrast: .standard)
                    let highRatio = LiquidGlassColorTokens.contrastRatio(foreground: highFg, background: surface)
                    let stdRatio = LiquidGlassColorTokens.contrastRatio(foreground: stdFg, background: surface)
                    #expect(
                        highRatio >= stdRatio - 0.01,
                        "\(entry.label) \(role) increased contrast (\(highRatio)) should be >= standard (\(stdRatio))"
                    )
                }
            }
        }
    }

    @Test("UI accents, active borders, and high-contrast bezelRim satisfy WCAG AA non-text (>= 3.0:1) against surfaces")
    func uiAccentsAndBezelRimMeetNonTextWCAGAA() throws {
        for entry in Self.schemeContrastPairs {
            let surface = LiquidGlassColorTokens.p3Token(.surface, for: entry.scheme, contrast: entry.contrast)
            let glass = glassBacking(for: entry.scheme)
            let solidWash = LiquidGlassColorTokens.fallbackSurfaceWashP3(
                for: entry.scheme,
                reduceTransparency: true
            )

            // Semantic UI accent (.accent) and SwiftUI accentForeground against surface fills
            let accent = LiquidGlassColorTokens.p3Token(.accent, for: entry.scheme, contrast: entry.contrast)
            for (bgName, bg) in [("surface", surface), ("glassBacking", glass), ("reduceTransparencyWash", solidWash)] {
                let ratio = LiquidGlassColorTokens.contrastRatio(foreground: accent, background: bg)
                #expect(
                    ratio >= 3.0,
                    "\(entry.label) .accent on \(bgName) failed WCAG AA 3.0:1 (got \(String(format: "%.2f", ratio)):1)"
                )
            }

            let accentFgRatio = try #require(
                LiquidGlassColorTokens.contrastRatio(
                    foreground: LiquidGlassColorTokens.accentForeground(for: entry.scheme, contrast: entry.contrast),
                    background: LiquidGlassColorTokens.color(.surface, for: entry.scheme, contrast: entry.contrast)
                )
            )
            #expect(accentFgRatio >= 4.5, "\(entry.label) accentForeground must meet 4.5:1, got \(accentFgRatio)")

            // High-contrast bezelRim stops must maintain >= 3.0:1 against surface & glass backing.
            let rimStops = LiquidGlassColorTokens.highContrastBezelRimP3(for: entry.scheme)
            #expect(rimStops.count >= 2)
            for (idx, stop) in rimStops.enumerated() {
                let ratioSurface = LiquidGlassColorTokens.contrastRatio(foreground: stop, background: surface)
                let ratioGlass = LiquidGlassColorTokens.contrastRatio(foreground: stop, background: glass)
                #expect(
                    ratioSurface >= 3.0,
                    "\(entry.label) highContrastBezelRimP3[\(idx)] on surface failed 3.0:1 (got \(String(format: "%.2f", ratioSurface)):1)"
                )
                #expect(
                    ratioGlass >= 3.0,
                    "\(entry.label) highContrastBezelRimP3[\(idx)] on glassBacking failed 3.0:1 (got \(String(format: "%.2f", ratioGlass)):1)"
                )
            }

            // Selected bezelRim active accent edge (accent @ 0.82/0.72) against surface
            let activeBorderAlpha = entry.scheme == .dark ? 0.82 : 0.72
            let activeBorderRatio = LiquidGlassColorTokens.contrastRatio(
                foreground: accent.opacity(activeBorderAlpha),
                background: surface
            )
            #expect(
                activeBorderRatio >= 3.0,
                "\(entry.label) active bezel border failed 3.0:1 (got \(String(format: "%.2f", activeBorderRatio)):1)"
            )
        }
    }
}
