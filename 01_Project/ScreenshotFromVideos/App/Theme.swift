//
//  Theme.swift
//  ScreenshotFromVideos
//
import SwiftUI
import AppKit

struct Theme {
    static let accent = Color(red: 0.9, green: 0.5, blue: 0.2)

    var primaryBackground = Color(light: 0xF4F4F4, dark: 0x1A1A1A)
    var secondaryBackground = Color(light: 0xE6E6E6, dark: 0x262626)
    var primaryText = Color(light: 0x1E1E1E, dark: 0xFFFFFF)
    var secondaryText = Color(light: 0x5A5A5A, dark: 0xFFFFFF, darkAlpha: 0.65)
    var emptyCell = Color(light: 0xD2D2D2, dark: 0x121212)

    static func usesDarkText(_ grey: Double) -> Bool { grey >= 0.46 }

    init(customGrey grey: Double? = nil) {
        guard let grey else { return }
        let darkText = Self.usesDarkText(grey)
        // Keep both surfaces on the same side of the text contrast crossover.
        let secondary = darkText ? max(0.46, grey - 0.05) : min(0.45, grey + 0.05)
        primaryBackground = Color(.sRGB, white: grey, opacity: 1)
        secondaryBackground = Color(.sRGB, white: secondary, opacity: 1)
        emptyCell = Color(.sRGB, white: min(grey, secondary) - 0.05, opacity: 1)
        primaryText = darkText ? .black : .white
        // Mid-grey needs full contrast even for captions.
        let ink = darkText ? max(0, grey - 0.62) : min(1, grey + 0.73)
        secondaryText = Color(.sRGB, white: ink, opacity: 1)
    }
}

extension EnvironmentValues {
    @Entry var workspaceTheme = Theme()
}

extension Color {
    /// Adaptive color from two sRGB hex literals — resolves `light` in an Aqua
    /// appearance, `dark` otherwise (against the window's live `NSAppearance`).
    init(light: UInt32, dark: UInt32, darkAlpha: CGFloat = 1) {
        self = Color(nsColor: NSColor(name: nil) { appearance in
            appearance.isLight
                ? NSColor(srgbHex: light)
                : NSColor(srgbHex: dark).withAlphaComponent(darkAlpha)
        })
    }
}

private extension NSColor {
    /// Opaque sRGB color from a 24-bit hex literal.
    convenience init(srgbHex hex: UInt32) {
        self.init(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension NSAppearance {
    /// True for the Aqua (light) family.
    var isLight: Bool {
        bestMatch(from: [.aqua, .darkAqua]) != .darkAqua
    }
}
