import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

// MARK: - Colour

/// Semantic colours. See DESIGN.md §2. Feature code must use these, never literal colours.
public enum SlateColor {
    public static let canvas = Color(light: 0xFFFFFF, dark: 0x1B1B1D)
    public static let surface = Color(light: 0xF7F7F8, dark: 0x212124)
    public static let surfaceRaised = Color(light: 0xFFFFFF, dark: 0x2A2A2E)
    public static let separator = Color(light: .black.withOpacity(0.09), dark: .white.withOpacity(0.08))

    public static let textPrimary = Color.primary
    public static let textSecondary = Color.secondary
    #if os(macOS)
    public static let textTertiary = Color(nsColor: .tertiaryLabelColor)
    #else
    public static let textTertiary = Color(uiColor: .tertiaryLabel)
    #endif

    /// Mirrors the `AccentColor` asset so system controls and custom views agree.
    public static let accent = Color(light: 0x3D63DD, dark: 0x7C9BFF)

    /// Fill behind AI-generated content. Never used for original email content.
    public static let aiFill = Color(light: PlatformColor(hex: 0x5B4BD6).withOpacity(0.07),
                                     dark: PlatformColor(hex: 0xA59BFF).withOpacity(0.10))
    /// Text and glyph colour for AI attribution.
    public static let aiText = Color(light: 0x4B3CC4, dark: 0xB7AEFF)

    public static let success = Color.green
    public static let warning = Color.orange
    public static let danger = Color.red
    public static let local = Color.green
    public static let cloud = Color.orange
}

// MARK: - Spacing, radius, layout

/// 4-pt spacing scale.
public enum SlateSpacing {
    public static let xxs: CGFloat = 2
    public static let xs: CGFloat = 4
    public static let s: CGFloat = 8
    public static let m: CGFloat = 12
    public static let l: CGFloat = 16
    public static let xl: CGFloat = 24
    public static let xxl: CGFloat = 32
    public static let xxxl: CGFloat = 48
}

public enum SlateRadius {
    public static let small: CGFloat = 4
    public static let medium: CGFloat = 8
    public static let large: CGFloat = 12
}

public enum SlateLayout {
    /// Maximum width for long-form reading (≈72 characters of body text).
    public static let readableWidth: CGFloat = 680
    public static let sidebarMinWidth: CGFloat = 190
    public static let sidebarIdealWidth: CGFloat = 220
    public static let listMinWidth: CGFloat = 280
    public static let listIdealWidth: CGFloat = 340
    public static let detailMinWidth: CGFloat = 420
    public static let inspectorMinWidth: CGFloat = 260
    public static let inspectorIdealWidth: CGFloat = 320
    public static let windowMinWidth: CGFloat = 900
    public static let windowMinHeight: CGFloat = 560
    /// Text fields and pickers inside Settings rows.
    public static let settingsFieldMaxWidth: CGFloat = 260
    /// Sheets presented from Settings (e.g. the cloud consent step).
    public static let settingsSheetWidth: CGFloat = 480
    /// Scrolling text inside a Settings sheet.
    public static let settingsSheetTextMaxHeight: CGFloat = 260
}

// MARK: - Typography

/// Text styles built on Dynamic Type. See DESIGN.md §2.
public enum SlateFont {
    public static let largeTitle = Font.largeTitle.weight(.semibold)
    public static let title = Font.title2.weight(.semibold)
    public static let headline = Font.headline
    public static let body = Font.body
    public static let subheadline = Font.subheadline
    public static let caption = Font.caption
    public static let sectionLabel = Font.caption.weight(.semibold)
}

// MARK: - Helpers

#if os(macOS)
typealias PlatformColor = NSColor
#else
typealias PlatformColor = UIColor
#endif

extension PlatformColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha)
    }

    func withOpacity(_ alpha: CGFloat) -> PlatformColor { withAlphaComponent(alpha) }
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(light: PlatformColor(hex: light), dark: PlatformColor(hex: dark))
    }

    init(light: PlatformColor, dark: PlatformColor) {
        #if os(macOS)
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .vibrantDark, .accessibilityHighContrastDarkAqua]) != nil ? dark : light
        })
        #else
        self.init(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
        #endif
    }
}
