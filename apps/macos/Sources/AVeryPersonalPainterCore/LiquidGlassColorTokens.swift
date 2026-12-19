import AppKit
import CoreGraphics
import Foundation
import SwiftUI

/// Single source of truth for Display P3 studio chrome color tokens, semantic roles,
/// surface washes, Fresnel bezel rims, and WCAG 2.1 sRGB contrast evaluation.
///
/// Extracted into `AVeryPersonalPainterCore` so both the macOS app target and
/// `AVeryPersonalPainterTests` verify identical color definitions.
public enum LiquidGlassColorTokens {
    // MARK: - Display P3 Color Primitive

    /// Immutable Display P3 RGBA token preserving exact wide-gamut components for rendering
    /// while supporting lossless `CGColorSpace.displayP3 -> CGColorSpace.sRGB` conversion for
    /// headless WCAG luminance and contrast-ratio verification.
    public struct P3Color: Equatable, Hashable, Sendable {
        public let red: Double
        public let green: Double
        public let blue: Double
        public let opacity: Double

        public init(red: Double, green: Double, blue: Double, opacity: Double = 1.0) {
            self.red = red
            self.green = green
            self.blue = blue
            self.opacity = opacity
        }

        public var color: Color {
            Color(.displayP3, red: red, green: green, blue: blue, opacity: opacity)
        }

        public func opacity(_ alpha: Double) -> P3Color {
            P3Color(red: red, green: green, blue: blue, opacity: opacity * alpha)
        }

        public var cgColor: CGColor {
            let space = LiquidGlassColorTokens.displayP3ColorSpace
            return CGColor(
                colorSpace: space,
                components: [CGFloat(red), CGFloat(green), CGFloat(blue), CGFloat(opacity)]
            ) ?? CGColor(red: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(opacity))
        }
    }

    public static let displayP3ColorSpace: CGColorSpace =
        CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    public static let srgbColorSpace: CGColorSpace =
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// Flat glass backing approximations documented for static WCAG contrast auditing:
    /// P3 neutral grey 0.93 in Light (*Claro piedra*) and 0.20 in Dark (*Oscuro neutro*).
    public static let glassApproximationLight = P3Color(red: 0.93, green: 0.93, blue: 0.93)
    public static let glassApproximationDark = P3Color(red: 0.20, green: 0.20, blue: 0.20)

    /// Radiant AQUA • Atelier sky-cerulean aquatic fill endpoints.
    public static let aquaCeruleanLightP3 = P3Color(red: 0.72, green: 0.91, blue: 0.99)
    public static let aquaCeruleanDeepP3 = P3Color(red: 0.32, green: 0.72, blue: 0.95)
    public static var aquaCeruleanLight: Color { aquaCeruleanLightP3.color }
    public static var aquaCeruleanDeep: Color { aquaCeruleanDeepP3.color }

    // MARK: - Primitive Tonal Ramps (Display P3)

    public enum Ramp {
        // — cerulean
        public static let cerulean320 = Color(.displayP3, red: 0.1, green: 0.3, blue: 0.54, opacity: 1.0)
        public static let cerulean330 = Color(.displayP3, red: 0.12, green: 0.32, blue: 0.54, opacity: 1.0)
        public static let cerulean420 = Color(.displayP3, red: 0.08, green: 0.4, blue: 0.76, opacity: 1.0)
        public static let cerulean420a = Color(.displayP3, red: 0.22, green: 0.43, blue: 0.62, opacity: 1.0)
        public static let cerulean430 = Color(.displayP3, red: 0.18, green: 0.44, blue: 0.68, opacity: 1.0)
        public static let cerulean480 = Color(.displayP3, red: 0.22, green: 0.48, blue: 0.74, opacity: 1.0)
        public static let cerulean480a = Color(.displayP3, red: 0.26, green: 0.5, blue: 0.7, opacity: 1.0)
        public static let cerulean495 = Color(.displayP3, red: 0.11, green: 0.52, blue: 0.88, opacity: 1.0)
        public static let cerulean510 = Color(.displayP3, red: 0.16, green: 0.52, blue: 0.86, opacity: 1.0)
        public static let cerulean515 = Color(.displayP3, red: 0.14, green: 0.56, blue: 0.89, opacity: 1.0)
        public static let cerulean530 = Color(.displayP3, red: 0.18, green: 0.57, blue: 0.88, opacity: 1.0)
        public static let cerulean530a = Color(.displayP3, red: 0.22, green: 0.56, blue: 0.84, opacity: 1.0)
        public static let cerulean530b = Color(.displayP3, red: 0.14, green: 0.58, blue: 0.92, opacity: 1.0)
        public static let cerulean535 = Color(.displayP3, red: 0.34, green: 0.55, blue: 0.73, opacity: 1.0)
        public static let cerulean560 = Color(.displayP3, red: 0.24, green: 0.58, blue: 0.88, opacity: 1.0)
        public static let cerulean570 = Color(.displayP3, red: 0.18, green: 0.6, blue: 0.96, opacity: 1.0)
        public static let cerulean570a = Color(.displayP3, red: 0.22, green: 0.6, blue: 0.92, opacity: 1.0)
        public static let cerulean570b = Color(.displayP3, red: 0.2, green: 0.62, blue: 0.94, opacity: 1.0)
        public static let cerulean570c = Color(.displayP3, red: 0.26, green: 0.62, blue: 0.88, opacity: 1.0)
        public static let cerulean590 = Color(.displayP3, red: 0.22, green: 0.66, blue: 0.96, opacity: 1.0)
        public static let cerulean590a = Color(.displayP3, red: 0.2, green: 0.64, blue: 0.98, opacity: 1.0)
        public static let cerulean590b = Color(.displayP3, red: 0.22, green: 0.64, blue: 0.96, opacity: 1.0)
        public static let cerulean600 = Color(.displayP3, red: 0.34, green: 0.62, blue: 0.86, opacity: 1.0)
        public static let cerulean610 = Color(.displayP3, red: 0.26, green: 0.7, blue: 0.96, opacity: 1.0)
        public static let cerulean630 = Color(.displayP3, red: 0.34, green: 0.68, blue: 0.92, opacity: 1.0)
        public static let cerulean630a = Color(.displayP3, red: 0.28, green: 0.72, blue: 0.98, opacity: 1.0)
        public static let cerulean650 = Color(.displayP3, red: 0.46, green: 0.68, blue: 0.84, opacity: 1.0)
        public static let cerulean650a = Color(.displayP3, red: 0.34, green: 0.74, blue: 0.96, opacity: 1.0)
        public static let cerulean670 = Color(.displayP3, red: 0.36, green: 0.76, blue: 0.98, opacity: 1.0)
        public static let cerulean690 = Color(.displayP3, red: 0.38, green: 0.8, blue: 1.0, opacity: 1.0)
        public static let cerulean695 = Color(.displayP3, red: 0.44, green: 0.74, blue: 0.95, opacity: 1.0)
        public static let cerulean705 = Color(.displayP3, red: 0.44, green: 0.79, blue: 0.97, opacity: 1.0)
        public static let cerulean710 = Color(.displayP3, red: 0.42, green: 0.84, blue: 1.0, opacity: 1.0)
        public static let cerulean715 = Color(.displayP3, red: 0.44, green: 0.82, blue: 0.99, opacity: 1.0)
        public static let cerulean720 = Color(.displayP3, red: 0.44, green: 0.84, blue: 1.0, opacity: 1.0)
        public static let cerulean725 = Color(.displayP3, red: 0.46, green: 0.8, blue: 0.99, opacity: 1.0)
        public static let cerulean735 = Color(.displayP3, red: 0.48, green: 0.8, blue: 0.99, opacity: 1.0)
        public static let cerulean740 = Color(.displayP3, red: 0.56, green: 0.76, blue: 0.92, opacity: 1.0)
        public static let cerulean750 = Color(.displayP3, red: 0.5, green: 0.84, blue: 1.0, opacity: 1.0)
        public static let cerulean755 = Color(.displayP3, red: 0.52, green: 0.86, blue: 0.99, opacity: 1.0)
        public static let cerulean770 = Color(.displayP3, red: 0.54, green: 0.88, blue: 1.0, opacity: 1.0)
        public static let cerulean770a = Color(.displayP3, red: 0.54, green: 0.82, blue: 1.0, opacity: 1.0)
        public static let cerulean775 = Color(.displayP3, red: 0.56, green: 0.84, blue: 0.99, opacity: 1.0)
        public static let cerulean775a = Color(.displayP3, red: 0.56, green: 0.87, blue: 0.99, opacity: 1.0)
        public static let cerulean775b = Color(.displayP3, red: 0.56, green: 0.82, blue: 0.99, opacity: 1.0)
        public static let cerulean780 = Color(.displayP3, red: 0.56, green: 0.88, blue: 1.0, opacity: 1.0)
        public static let cerulean785 = Color(.displayP3, red: 0.58, green: 0.86, blue: 0.99, opacity: 1.0)
        public static let cerulean790 = Color(.displayP3, red: 0.58, green: 0.88, blue: 1.0, opacity: 1.0)
        public static let cerulean790a = Color(.displayP3, red: 0.62, green: 0.82, blue: 0.96, opacity: 1.0)
        public static let cerulean790b = Color(.displayP3, red: 0.58, green: 0.86, blue: 1.0, opacity: 1.0)
        public static let cerulean810 = Color(.displayP3, red: 0.62, green: 0.9, blue: 1.0, opacity: 1.0)
        public static let cerulean810a = Color(.displayP3, red: 0.62, green: 0.88, blue: 1.0, opacity: 1.0)
        public static let cerulean810b = Color(.displayP3, red: 0.62, green: 0.89, blue: 1.0, opacity: 1.0)
        public static let cerulean810c = Color(.displayP3, red: 0.64, green: 0.84, blue: 0.98, opacity: 1.0)
        public static let cerulean815 = Color(.displayP3, red: 0.64, green: 0.89, blue: 0.99, opacity: 1.0)
        public static let cerulean820 = Color(.displayP3, red: 0.64, green: 0.92, blue: 1.0, opacity: 1.0)
        public static let cerulean820a = Color(.displayP3, red: 0.64, green: 0.88, blue: 1.0, opacity: 1.0)
        public static let cerulean820b = Color(.displayP3, red: 0.66, green: 0.86, blue: 0.98, opacity: 1.0)
        public static let cerulean830 = Color(.displayP3, red: 0.66, green: 0.9, blue: 1.0, opacity: 1.0)
        public static let cerulean830a = Color(.displayP3, red: 0.66, green: 0.86, blue: 1.0, opacity: 1.0)
        public static let cerulean835 = Color(.displayP3, red: 0.68, green: 0.88, blue: 0.99, opacity: 1.0)
        public static let cerulean840 = Color(.displayP3, red: 0.68, green: 0.9, blue: 1.0, opacity: 1.0)
        public static let cerulean840a = Color(.displayP3, red: 0.68, green: 0.88, blue: 1.0, opacity: 1.0)
        public static let cerulean850 = Color(.displayP3, red: 0.7, green: 0.91, blue: 1.0, opacity: 1.0)
        public static let ceruleanLight = Color(.displayP3, red: 0.52, green: 0.82, blue: 0.98, opacity: 1.0)

        // — slate
        public static let slate105 = Color(.displayP3, red: 0.07, green: 0.1, blue: 0.14, opacity: 1.0)
        public static let slate110 = Color(.displayP3, red: 0.08, green: 0.1, blue: 0.14, opacity: 1.0)
        public static let slate155 = Color(.displayP3, red: 0.12, green: 0.15, blue: 0.19, opacity: 1.0)
        public static let slate170 = Color(.displayP3, red: 0.14, green: 0.16, blue: 0.2, opacity: 1.0)
        public static let slate200 = Color(.displayP3, red: 0.16, green: 0.19, blue: 0.24, opacity: 1.0)
        public static let slate210 = Color(.displayP3, red: 0.14, green: 0.2, blue: 0.28, opacity: 1.0)
        public static let slate240 = Color(.displayP3, red: 0.14, green: 0.24, blue: 0.34, opacity: 1.0)
        public static let slate240a = Color(.displayP3, red: 0.18, green: 0.23, blue: 0.3, opacity: 1.0)
        public static let slate255 = Color(.displayP3, red: 0.18, green: 0.24, blue: 0.33, opacity: 1.0)
        public static let slate260 = Color(.displayP3, red: 0.22, green: 0.25, blue: 0.3, opacity: 1.0)
        public static let slate270 = Color(.displayP3, red: 0.22, green: 0.26, blue: 0.32, opacity: 1.0)
        public static let slate280 = Color(.displayP3, red: 0.16, green: 0.28, blue: 0.4, opacity: 1.0)
        public static let slate295 = Color(.displayP3, red: 0.24, green: 0.29, blue: 0.35, opacity: 1.0)
        public static let slate340 = Color(.displayP3, red: 0.22, green: 0.34, blue: 0.46, opacity: 1.0)
        public static let slate340a = Color(.displayP3, red: 0.3, green: 0.34, blue: 0.38, opacity: 1.0)
        public static let slate355 = Color(.displayP3, red: 0.24, green: 0.35, blue: 0.47, opacity: 1.0)
        public static let slate370 = Color(.displayP3, red: 0.28, green: 0.36, blue: 0.46, opacity: 1.0)
        public static let slate400 = Color(.displayP3, red: 0.28, green: 0.4, blue: 0.52, opacity: 1.0)
        public static let slate410 = Color(.displayP3, red: 0.32, green: 0.4, blue: 0.5, opacity: 1.0)
        public static let slate430 = Color(.displayP3, red: 0.3, green: 0.44, blue: 0.56, opacity: 1.0)
        public static let slate450 = Color(.displayP3, red: 0.32, green: 0.45, blue: 0.58, opacity: 1.0)
        public static let slate450a = Color(.displayP3, red: 0.36, green: 0.44, blue: 0.54, opacity: 1.0)
        public static let slate480 = Color(.displayP3, red: 0.34, green: 0.48, blue: 0.62, opacity: 1.0)
        public static let slate490 = Color(.displayP3, red: 0.35, green: 0.49, blue: 0.63, opacity: 1.0)
        public static let slate510 = Color(.displayP3, red: 0.38, green: 0.52, blue: 0.64, opacity: 1.0)
        public static let slate540 = Color(.displayP3, red: 0.4, green: 0.54, blue: 0.68, opacity: 1.0)
        public static let slate555 = Color(.displayP3, red: 0.46, green: 0.55, blue: 0.65, opacity: 1.0)
        public static let slate560 = Color(.displayP3, red: 0.52, green: 0.56, blue: 0.6, opacity: 1.0)
        public static let slate560a = Color(.displayP3, red: 0.44, green: 0.56, blue: 0.68, opacity: 1.0)
        public static let slate580 = Color(.displayP3, red: 0.46, green: 0.58, blue: 0.7, opacity: 1.0)
        public static let slate590 = Color(.displayP3, red: 0.56, green: 0.58, blue: 0.62, opacity: 1.0)
        public static let slate605 = Color(.displayP3, red: 0.54, green: 0.6, blue: 0.67, opacity: 1.0)
        public static let slate650 = Color(.displayP3, red: 0.52, green: 0.66, blue: 0.78, opacity: 1.0)
        public static let slate680 = Color(.displayP3, red: 0.56, green: 0.69, blue: 0.8, opacity: 1.0)
        public static let slate680a = Color(.displayP3, red: 0.56, green: 0.68, blue: 0.8, opacity: 1.0)
        public static let slate690 = Color(.displayP3, red: 0.58, green: 0.7, blue: 0.8, opacity: 1.0)
        public static let slate770 = Color(.displayP3, red: 0.64, green: 0.79, blue: 0.9, opacity: 1.0)
        public static let slate780 = Color(.displayP3, red: 0.7, green: 0.78, blue: 0.86, opacity: 1.0)
        public static let slate780a = Color(.displayP3, red: 0.72, green: 0.78, blue: 0.84, opacity: 1.0)
        public static let slate815 = Color(.displayP3, red: 0.78, green: 0.81, blue: 0.85, opacity: 1.0)
        public static let slate840 = Color(.displayP3, red: 0.72, green: 0.86, blue: 0.96, opacity: 1.0)
        public static let slate850 = Color(.displayP3, red: 0.82, green: 0.84, blue: 0.88, opacity: 1.0)
        public static let slate855 = Color(.displayP3, red: 0.72, green: 0.91, blue: 0.99, opacity: 1.0)
        public static let slate860 = Color(.displayP3, red: 0.72, green: 0.92, blue: 1.0, opacity: 1.0)
        public static let slate860a = Color(.displayP3, red: 0.74, green: 0.88, blue: 0.98, opacity: 1.0)
        public static let slate860b = Color(.displayP3, red: 0.72, green: 0.9, blue: 1.0, opacity: 1.0)
        public static let slate860c = Color(.displayP3, red: 0.72, green: 0.88, blue: 1.0, opacity: 1.0)
        public static let slate870 = Color(.displayP3, red: 0.82, green: 0.87, blue: 0.92, opacity: 1.0)
        public static let slate870a = Color(.displayP3, red: 0.74, green: 0.94, blue: 1.0, opacity: 1.0)
        public static let slate875 = Color(.displayP3, red: 0.78, green: 0.89, blue: 0.97, opacity: 1.0)
        public static let slate885 = Color(.displayP3, red: 0.84, green: 0.88, blue: 0.93, opacity: 1.0)
        public static let slate890 = Color(.displayP3, red: 0.78, green: 0.93, blue: 1.0, opacity: 1.0)
        public static let slate895 = Color(.displayP3, red: 0.82, green: 0.9, blue: 0.97, opacity: 1.0)
        public static let slate910 = Color(.displayP3, red: 0.84, green: 0.91, blue: 0.98, opacity: 1.0)
        public static let slate920 = Color(.displayP3, red: 0.84, green: 0.94, blue: 1.0, opacity: 1.0)
        public static let slate925 = Color(.displayP3, red: 0.88, green: 0.93, blue: 0.97, opacity: 1.0)
        public static let slate930 = Color(.displayP3, red: 0.86, green: 0.94, blue: 1.0, opacity: 1.0)
        public static let slate930a = Color(.displayP3, red: 0.9, green: 0.93, blue: 0.96, opacity: 1.0)
        public static let slate930b = Color(.displayP3, red: 0.86, green: 0.96, blue: 1.0, opacity: 1.0)
        public static let slate940 = Color(.displayP3, red: 0.88, green: 0.95, blue: 1.0, opacity: 1.0)
        public static let slate960 = Color(.displayP3, red: 0.92, green: 0.97, blue: 1.0, opacity: 1.0)
        public static let slate970 = Color(.displayP3, red: 0.94, green: 0.99, blue: 1.0, opacity: 1.0)
        public static let slate975 = Color(.displayP3, red: 0.95, green: 0.98, blue: 1.0, opacity: 1.0)

        // — graphite
        public static let graphite094 = Color(.displayP3, red: 0.085, green: 0.09, blue: 0.102, opacity: 1.0)
        public static let graphite126 = Color(.displayP3, red: 0.115, green: 0.122, blue: 0.136, opacity: 1.0)
        public static let graphite965 = Color(.displayP3, red: 0.958, green: 0.964, blue: 0.972, opacity: 1.0)
        public static let graphite993 = Color(.displayP3, red: 0.99, green: 0.992, blue: 0.996, opacity: 1.0)

        // — stone
        public static let stone835 = Color(.displayP3, red: 0.86, green: 0.84, blue: 0.81, opacity: 1.0)
        public static let stone885 = Color(.displayP3, red: 0.9, green: 0.89, blue: 0.87, opacity: 1.0)

        // — amber
        public static let amber630 = Color(.displayP3, red: 0.96, green: 0.72, blue: 0.3, opacity: 1.0)
        public static let amber650 = Color(.displayP3, red: 0.96, green: 0.74, blue: 0.34, opacity: 1.0)
        public static let amber670 = Color(.displayP3, red: 1.0, green: 0.8, blue: 0.34, opacity: 1.0)
        public static let amber740 = Color(.displayP3, red: 0.94, green: 0.78, blue: 0.54, opacity: 1.0)
        public static let amber855 = Color(.displayP3, red: 0.88, green: 0.86, blue: 0.83, opacity: 1.0)
        public static let amber880 = Color(.displayP3, red: 0.9, green: 0.89, blue: 0.86, opacity: 1.0)
        public static let amberUnsaved = Color(.displayP3, red: 0.86, green: 0.54, blue: 0.16, opacity: 1.0)

        // — Semantic Role Anchors (Display P3)
        public static let surfaceLightP3 = P3Color(red: 0.965, green: 0.960, blue: 0.950)
        public static let surfaceDarkP3 = P3Color(red: 0.165, green: 0.160, blue: 0.154)
        public static let surfaceRaisedLightP3 = P3Color(red: 0.985, green: 0.980, blue: 0.968)
        public static let surfaceRaisedDarkP3 = P3Color(red: 0.24, green: 0.29, blue: 0.35)
        public static let surfaceSunkenLightP3 = P3Color(red: 0.91, green: 0.90, blue: 0.88)
        public static let surfaceSunkenDarkP3 = P3Color(red: 0.13, green: 0.126, blue: 0.120)
        public static let inkLightP3 = P3Color(red: 0.11, green: 0.17, blue: 0.24)
        public static let inkDarkP3 = P3Color(red: 1.0, green: 1.0, blue: 1.0)
        public static let inkDisabledLightP3 = P3Color(red: 0.14, green: 0.20, blue: 0.28)
        public static let mutedLightP3 = P3Color(red: 0.22, green: 0.35, blue: 0.48)
        public static let mutedLightHighP3 = P3Color(red: 0.16, green: 0.26, blue: 0.37)
        public static let mutedDarkP3 = P3Color(red: 0.82, green: 0.89, blue: 0.96)
        public static let mutedDarkHighP3 = P3Color(red: 0.90, green: 0.94, blue: 0.98)
        public static let accentLightP3 = P3Color(red: 0.16, green: 0.58, blue: 0.89)
        public static let accentGlyphLightP3 = P3Color(red: 0.05, green: 0.41, blue: 0.75)
        public static let accentDarkP3 = P3Color(red: 0.50, green: 0.84, blue: 1.0)
        public static let accentTextLightP3 = P3Color(red: 0.04, green: 0.39, blue: 0.83)
        public static let accentTextLightHighP3 = P3Color(red: 0.03, green: 0.29, blue: 0.62)
        public static let accentTextDarkP3 = P3Color(red: 0.44, green: 0.77, blue: 1.0)
        public static let accentTextDarkHighP3 = P3Color(red: 0.66, green: 0.87, blue: 1.0)
        public static let strokeLightP3 = P3Color(red: 0.22, green: 0.34, blue: 0.46)
        public static let wetLightP3 = P3Color(red: 0.05, green: 0.39, blue: 0.72)
        public static let wetLightHighP3 = P3Color(red: 0.05, green: 0.31, blue: 0.55)
        public static let wetDarkP3 = P3Color(red: 0.36, green: 0.78, blue: 1.0)
        public static let dryLightP3 = P3Color(red: 0.42, green: 0.41, blue: 0.40)
        public static let dryLightHighP3 = P3Color(red: 0.31, green: 0.31, blue: 0.29)
        public static let dryDarkP3 = P3Color(red: 0.62, green: 0.63, blue: 0.65)
        public static let destructiveLightP3 = P3Color(red: 0.77, green: 0.15, blue: 0.15)
        public static let destructiveLightHighP3 = P3Color(red: 0.58, green: 0.12, blue: 0.12)
        public static let destructiveDarkP3 = P3Color(red: 1.0, green: 0.48, blue: 0.46)
        public static let destructiveDarkHighP3 = P3Color(red: 1.0, green: 0.62, blue: 0.60)
        public static let warningLightP3 = P3Color(red: 0.59, green: 0.36, blue: 0.04)
        public static let warningLightHighP3 = P3Color(red: 0.43, green: 0.26, blue: 0.03)
        public static let warningDarkP3 = P3Color(red: 0.98, green: 0.76, blue: 0.34)
        public static let successLightP3 = P3Color(red: 0.08, green: 0.46, blue: 0.26)
        public static let successLightHighP3 = P3Color(red: 0.07, green: 0.36, blue: 0.20)
        public static let successDarkP3 = P3Color(red: 0.36, green: 0.86, blue: 0.54)
        public static let highlightLightP3 = P3Color(red: 0.54, green: 0.38, blue: 0.05)
        public static let highlightLightHighP3 = P3Color(red: 0.40, green: 0.28, blue: 0.04)
        public static let highlightDarkP3 = P3Color(red: 0.98, green: 0.80, blue: 0.34)
        public static let terracottaLightP3 = P3Color(red: 0.65, green: 0.31, blue: 0.20)
        public static let terracottaLightHighP3 = P3Color(red: 0.48, green: 0.23, blue: 0.15)
        public static let terracottaDarkP3 = P3Color(red: 1.0, green: 0.64, blue: 0.48)
        public static let glazeLightP3 = P3Color(red: 0.42, green: 0.24, blue: 0.74)
        public static let glazeDarkP3 = P3Color(red: 0.72, green: 0.58, blue: 0.98)

        public static var surfaceLight: Color { surfaceLightP3.color }
        public static var surfaceDark: Color { surfaceDarkP3.color }
        public static var surfaceRaisedLight: Color { surfaceRaisedLightP3.color }
        public static var surfaceRaisedDark: Color { surfaceRaisedDarkP3.color }
        public static var surfaceSunkenLight: Color { surfaceSunkenLightP3.color }
        public static var surfaceSunkenDark: Color { surfaceSunkenDarkP3.color }
        public static var inkLight: Color { inkLightP3.color }
        public static var inkDisabledLight: Color { inkDisabledLightP3.color }
        public static var mutedLight: Color { mutedLightP3.color }
        public static var mutedLightHigh: Color { mutedLightHighP3.color }
        public static var mutedDark: Color { mutedDarkP3.color }
        public static var mutedDarkHigh: Color { mutedDarkHighP3.color }
        public static var accentLight: Color { accentLightP3.color }
        public static var accentGlyphLight: Color { accentGlyphLightP3.color }
        public static var accentDark: Color { accentDarkP3.color }
        public static var accentTextLight: Color { accentTextLightP3.color }
        public static var accentTextLightHigh: Color { accentTextLightHighP3.color }
        public static var accentTextDark: Color { accentTextDarkP3.color }
        public static var accentTextDarkHigh: Color { accentTextDarkHighP3.color }
        public static var strokeLight: Color { strokeLightP3.color }
        public static var wetLight: Color { wetLightP3.color }
        public static var wetLightHigh: Color { wetLightHighP3.color }
        public static var wetDark: Color { wetDarkP3.color }
        public static var dryLight: Color { dryLightP3.color }
        public static var dryLightHigh: Color { dryLightHighP3.color }
        public static var dryDark: Color { dryDarkP3.color }
        public static var destructiveLight: Color { destructiveLightP3.color }
        public static var destructiveLightHigh: Color { destructiveLightHighP3.color }
        public static var destructiveDark: Color { destructiveDarkP3.color }
        public static var destructiveDarkHigh: Color { destructiveDarkHighP3.color }
        public static var warningLight: Color { warningLightP3.color }
        public static var warningLightHigh: Color { warningLightHighP3.color }
        public static var warningDark: Color { warningDarkP3.color }
        public static var successLight: Color { successLightP3.color }
        public static var successLightHigh: Color { successLightHighP3.color }
        public static var successDark: Color { successDarkP3.color }
        public static var highlightLight: Color { highlightLightP3.color }
        public static var highlightLightHigh: Color { highlightLightHighP3.color }
        public static var highlightDark: Color { highlightDarkP3.color }
        public static var terracottaLight: Color { terracottaLightP3.color }
        public static var terracottaLightHigh: Color { terracottaLightHighP3.color }
        public static var terracottaDark: Color { terracottaDarkP3.color }
        public static var glazeLight: Color { glazeLightP3.color }
        public static var glazeDark: Color { glazeDarkP3.color }
    }

    // MARK: - Semantic Colour Roles

    public enum Role: CaseIterable, Sendable {
        case surface
        case surfaceRaised
        case surfaceSunken
        case onSurface
        case onSurfaceMuted
        case onSurfaceDisabled
        case accent
        case accentText
        case stroke
        case wet
        case dry
        case destructive
        case warning
        case success
        case highlight
        case terracotta
        case glaze

        public var requiresTextContrast: Bool {
            switch self {
            case .onSurface, .onSurfaceMuted, .accentText, .wet, .dry,
                 .destructive, .warning, .success, .highlight, .terracotta, .glaze:
                return true
            case .surface, .surfaceRaised, .surfaceSunken, .onSurfaceDisabled, .accent, .stroke:
                return false
            }
        }
    }

    public static func p3Token(
        _ role: Role,
        for scheme: ColorScheme,
        contrast: ColorSchemeContrast = .standard
    ) -> P3Color {
        let dark = scheme == .dark
        let high = contrast == .increased
        switch role {
        case .surface:
            return dark ? Ramp.surfaceDarkP3 : Ramp.surfaceLightP3
        case .surfaceRaised:
            return dark ? Ramp.surfaceRaisedDarkP3 : Ramp.surfaceRaisedLightP3
        case .surfaceSunken:
            return dark ? Ramp.surfaceSunkenDarkP3 : Ramp.surfaceSunkenLightP3
        case .onSurface:
            return dark
                ? Ramp.inkDarkP3.opacity(high ? 1.0 : 0.92)
                : Ramp.inkLightP3.opacity(high ? 1.0 : 0.92)
        case .onSurfaceMuted:
            if dark { return high ? Ramp.mutedDarkHighP3 : Ramp.mutedDarkP3.opacity(0.92) }
            return high ? Ramp.mutedLightHighP3 : Ramp.mutedLightP3.opacity(0.92)
        case .onSurfaceDisabled:
            return dark
                ? Ramp.inkDarkP3.opacity(high ? 0.46 : 0.34)
                : Ramp.inkDisabledLightP3.opacity(high ? 0.50 : 0.36)
        case .accent:
            if dark { return Ramp.accentDarkP3 }
            return high ? Ramp.accentTextLightHighP3 : Ramp.accentGlyphLightP3
        case .accentText:
            if dark { return high ? Ramp.accentTextDarkHighP3 : Ramp.accentTextDarkP3 }
            return high ? Ramp.accentTextLightHighP3 : Ramp.accentTextLightP3
        case .stroke:
            return dark
                ? Ramp.inkDarkP3.opacity(high ? 0.24 : 0.12)
                : Ramp.strokeLightP3.opacity(high ? 0.20 : 0.10)
        case .wet:
            if dark { return Ramp.wetDarkP3 }
            return high ? Ramp.wetLightHighP3 : Ramp.wetLightP3
        case .dry:
            if dark { return Ramp.dryDarkP3 }
            return high ? Ramp.dryLightHighP3 : Ramp.dryLightP3
        case .destructive:
            if dark { return high ? Ramp.destructiveDarkHighP3 : Ramp.destructiveDarkP3 }
            return high ? Ramp.destructiveLightHighP3 : Ramp.destructiveLightP3
        case .warning:
            if dark { return Ramp.warningDarkP3 }
            return high ? Ramp.warningLightHighP3 : Ramp.warningLightP3
        case .success:
            if dark { return Ramp.successDarkP3 }
            return high ? Ramp.successLightHighP3 : Ramp.successLightP3
        case .highlight:
            if dark { return Ramp.highlightDarkP3 }
            return high ? Ramp.highlightLightHighP3 : Ramp.highlightLightP3
        case .terracotta:
            if dark { return Ramp.terracottaDarkP3 }
            return high ? Ramp.terracottaLightHighP3 : Ramp.terracottaLightP3
        case .glaze:
            return dark ? Ramp.glazeDarkP3 : Ramp.glazeLightP3
        }
    }

    public static func color(
        _ role: Role,
        for scheme: ColorScheme,
        contrast: ColorSchemeContrast = .standard
    ) -> Color {
        p3Token(role, for: scheme, contrast: contrast).color
    }

    public static func accentForeground(
        for scheme: ColorScheme,
        contrast: ColorSchemeContrast = .standard
    ) -> Color {
        color(.accentText, for: scheme, contrast: contrast)
    }

    public static func fallbackSurfaceWashP3(for scheme: ColorScheme, reduceTransparency: Bool) -> P3Color {
        if reduceTransparency {
            return scheme == .dark
                ? P3Color(red: 0.165, green: 0.160, blue: 0.154, opacity: 0.96)
                : P3Color(red: 0.965, green: 0.960, blue: 0.950, opacity: 0.96)
        }
        return scheme == .dark
            ? P3Color(red: 0.140, green: 0.145, blue: 0.155, opacity: 0.34)
            : P3Color(red: 0.985, green: 0.990, blue: 0.996, opacity: 0.42)
    }

    public static func fallbackSurfaceWash(for scheme: ColorScheme, reduceTransparency: Bool) -> Color {
        fallbackSurfaceWashP3(for: scheme, reduceTransparency: reduceTransparency).color
    }

    public static func highContrastBezelRimP3(for scheme: ColorScheme) -> [P3Color] {
        if scheme == .dark {
            return [
                P3Color(red: 1.0, green: 1.0, blue: 1.0, opacity: 0.68),
                P3Color(red: 1.0, green: 1.0, blue: 1.0, opacity: 0.48),
            ]
        } else {
            return [
                Ramp.inkLightP3.opacity(0.62),
                Ramp.inkLightP3.opacity(0.56),
            ]
        }
    }

    public static func bezelRim(
        for scheme: ColorScheme,
        accent: Color? = nil,
        isSelected: Bool = false,
        highContrast: Bool = false
    ) -> LinearGradient {
        if isSelected, let accent {
            return LinearGradient(
                colors: [
                    Color.white.opacity(scheme == .dark ? 0.56 : 0.96),
                    accent.opacity(scheme == .dark ? 0.82 : 0.90),
                    accent.opacity(scheme == .dark ? 0.58 : 0.62),
                    Color.white.opacity(scheme == .dark ? 0.34 : 0.72),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }

        if highContrast {
            return LinearGradient(
                colors: highContrastBezelRimP3(for: scheme).map(\.color),
                startPoint: .top,
                endPoint: .bottom
            )
        }

        if scheme == .dark {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.54),
                    Color(.displayP3, red: 0.74, green: 0.88, blue: 0.98, opacity: 0.26),
                    Color.white.opacity(0.11),
                    Color(.displayP3, red: 0.62, green: 0.86, blue: 0.99, opacity: 0.30),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        } else {
            return LinearGradient(
                colors: [
                    Color.white.opacity(0.98),
                    Color(.displayP3, red: 0.95, green: 0.98, blue: 1.0, opacity: 0.82),
                    Color(.displayP3, red: 0.56, green: 0.65, blue: 0.75, opacity: 0.34),
                    Color.white.opacity(0.88),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        }
    }

    // MARK: - Physical Media Previews (Non-Themeable)

    public enum MediaPreview {
        public static let sumiInk = Color(.displayP3, red: 0.11, green: 0.11, blue: 0.12, opacity: 0.92)
        public static let dipPenInk = Color(.displayP3, red: 0.10, green: 0.10, blue: 0.13, opacity: 0.94)
        public static let graphite2H = Color(.displayP3, red: 0.48, green: 0.47, blue: 0.46, opacity: 0.68)
        public static let graphite2B = Color(.displayP3, red: 0.30, green: 0.30, blue: 0.31, opacity: 0.84)
        public static let graphite6B = Color(.displayP3, red: 0.18, green: 0.18, blue: 0.19, opacity: 0.92)
        public static let willowCharcoal = Color(.displayP3, red: 0.10, green: 0.10, blue: 0.10, opacity: 0.90)
        public static let kneadedEraserShade = Color(.displayP3, red: 0.36, green: 0.36, blue: 0.37, opacity: 0.25)
        public static let dryMediaStroke = Color(.displayP3, red: 0.22, green: 0.22, blue: 0.24, opacity: 1.0)
        public static let maskingLatex = Color(.displayP3, red: 0.93, green: 0.80, blue: 0.36, opacity: 1.0)
        public static let maskingFluidStroke = Color(.displayP3, red: 0.86, green: 0.70, blue: 0.24, opacity: 1.0)
        public static let cottonPaper = Color(.displayP3, red: 0.962, green: 0.954, blue: 0.934, opacity: 1.0)
        public static let paperWarmGlaze = Color(.displayP3, red: 0.94, green: 0.80, blue: 0.56, opacity: 1.0)
        public static let paperCoolGlaze = Color(.displayP3, red: 0.90, green: 0.95, blue: 1.0, opacity: 1.0)
    }

    // MARK: - WCAG 2.1 sRGB Conversion, Luminance & Contrast Ratio

    /// Converts any `CGColor` (typically Display P3) into clamped `0...1` sRGB components.
    public static func srgbComponents(
        from cgColor: CGColor
    ) -> (red: Double, green: Double, blue: Double, alpha: Double)? {
        guard let converted = cgColor.converted(
            to: srgbColorSpace,
            intent: .relativeColorimetric,
            options: nil
        ),
        let comps = converted.components,
        comps.count >= 3 else {
            return nil
        }
        let r = min(max(Double(comps[0]), 0.0), 1.0)
        let g = min(max(Double(comps[1]), 0.0), 1.0)
        let b = min(max(Double(comps[2]), 0.0), 1.0)
        let a = comps.count >= 4 ? min(max(Double(comps[3]), 0.0), 1.0) : Double(converted.alpha)
        return (r, g, b, a)
    }

    /// Alpha-composites `foreground` over opaque `background` in Display P3 before converting to sRGB.
    public static func composite(_ foreground: P3Color, over background: P3Color) -> P3Color {
        let a = min(max(foreground.opacity, 0.0), 1.0)
        guard a < 1.0 else {
            return P3Color(red: foreground.red, green: foreground.green, blue: foreground.blue, opacity: 1.0)
        }
        return P3Color(
            red: foreground.red * a + background.red * (1.0 - a),
            green: foreground.green * a + background.green * (1.0 - a),
            blue: foreground.blue * a + background.blue * (1.0 - a),
            opacity: 1.0
        )
    }

    /// WCAG 2.1 relative luminance for gamma-encoded sRGB components in `0...1`.
    public static func relativeLuminance(srgbRed r: Double, green g: Double, blue b: Double) -> Double {
        func linearize(_ c: Double) -> Double {
            let clamped = min(max(c, 0.0), 1.0)
            return clamped <= 0.04045 ? (clamped / 12.92) : pow((clamped + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    /// Converts a Display P3 token to sRGB via CoreGraphics and returns its WCAG 2.1 relative luminance.
    public static func relativeLuminance(of p3: P3Color) -> Double {
        guard let srgb = srgbComponents(from: p3.cgColor) else {
            return relativeLuminance(srgbRed: p3.red, green: p3.green, blue: p3.blue)
        }
        return relativeLuminance(srgbRed: srgb.red, green: srgb.green, blue: srgb.blue)
    }

    /// Computes the WCAG 2.1 contrast ratio (`1.0...21.0`) between two Display P3 tokens,
    /// compositing any translucent foreground or background appropriately.
    public static func contrastRatio(foreground: P3Color, background: P3Color) -> Double {
        let resolvedBg = background.opacity < 1.0
            ? composite(background, over: P3Color(red: 0.5, green: 0.5, blue: 0.5))
            : background
        let resolvedFg = foreground.opacity < 1.0
            ? composite(foreground, over: resolvedBg)
            : foreground
        let l1 = relativeLuminance(of: resolvedFg)
        let l2 = relativeLuminance(of: resolvedBg)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }

    /// Computes WCAG 2.1 contrast ratio between two SwiftUI `Color` values via AppKit `NSColor`.
    public static func contrastRatio(foreground: Color, background: Color) -> Double? {
        guard let bgSrgb = srgbComponents(from: NSColor(background).cgColor),
              let fgSrgb = srgbComponents(from: NSColor(foreground).cgColor) else {
            return nil
        }
        let bgR = bgSrgb.red
        let bgG = bgSrgb.green
        let bgB = bgSrgb.blue
        let a = fgSrgb.alpha
        let compR = fgSrgb.red * a + bgR * (1.0 - a)
        let compG = fgSrgb.green * a + bgG * (1.0 - a)
        let compB = fgSrgb.blue * a + bgB * (1.0 - a)

        let l1 = relativeLuminance(srgbRed: compR, green: compG, blue: compB)
        let l2 = relativeLuminance(srgbRed: bgR, green: bgG, blue: bgB)
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
    }
}
