import SwiftUI
import AppKit

/// 海 — airy sea palette: milky white-blue base, sky / seafoam / deep-water haze, one aqua accent.
enum Theme {
    static func dynamic(
        light: UInt32,
        dark: UInt32,
        lightHighContrast: UInt32? = nil,
        darkHighContrast: UInt32? = nil,
        lightAlpha: CGFloat = 1,
        darkAlpha: CGFloat = 1
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [
                .accessibilityHighContrastDarkAqua,
                .accessibilityHighContrastAqua,
                .darkAqua,
                .aqua,
            ])
            switch match {
            case .accessibilityHighContrastDarkAqua:
                return NSColor(hex: darkHighContrast ?? dark, alpha: darkAlpha)
            case .accessibilityHighContrastAqua:
                return NSColor(hex: lightHighContrast ?? light, alpha: lightAlpha)
            case .darkAqua:
                return NSColor(hex: dark, alpha: darkAlpha)
            default:
                return NSColor(hex: light, alpha: lightAlpha)
            }
        }
    }

    // accent: ocean teal (WCAG 2.2 AA compliant on light and dark surfaces)
    static let accentNS = dynamic(light: 0x0E7A8E, dark: 0x7EDCE6, lightHighContrast: 0x085A6B, darkHighContrast: 0x8CE5EE)
    static let accentDeepNS = dynamic(light: 0x074A5A, dark: 0xA3EBF2, lightHighContrast: 0x043744, darkHighContrast: 0xBDF4F9)   // for small text on light backgrounds
    static let accent = Color(nsColor: accentNS)
    static let accentDeep = Color(nsColor: accentDeepNS)

    // sea haze: sky, seafoam, pale sand, deep water
    static let sky = Color(nsColor: dynamic(light: 0xBFE3F5, dark: 0x2F5E86))
    static let mint = Color(nsColor: dynamic(light: 0xC6EFE6, dark: 0x1F6B66))
    static let sand = Color(nsColor: dynamic(light: 0xF6EBDD, dark: 0x5A4F45))
    static let deep = Color(nsColor: dynamic(light: 0xBBD3F0, dark: 0x2A3F7A))
    static let base = Color(nsColor: dynamic(light: 0xF4F9FB, dark: 0x0E151C))

    // accessible opaque surface & high-contrast border
    static let surfaceOpaqueNS = dynamic(light: 0xFFFFFF, dark: 0x16202A)
    static let borderHighContrastNS = dynamic(light: 0x4E6473, dark: 0x829EB3)
    static let surfaceOpaque = Color(nsColor: surfaceOpaqueNS)
    static let borderHighContrast = Color(nsColor: borderHighContrastNS)

    // wheel glass tints
    static let discTintNS = dynamic(light: 0xFFFFFF, dark: 0xFFFFFF, lightAlpha: 0.22, darkAlpha: 0.04)
    static let coreTintNS = dynamic(light: 0x0E7A8E, dark: 0x7EDCE6, lightHighContrast: 0x085A6B, darkHighContrast: 0x8CE5EE, lightAlpha: 0.22, darkAlpha: 0.18)
}

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }
}
