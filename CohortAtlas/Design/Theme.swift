// OiOi Cohort Atlas · design tokens (b15 / v5 step 1, the approved prototype work/v5-proto/common.css).
// Calm, international, data-first:
//  • warm grey canvas #F3F1EE in light mode, graphite #121315 in dark; opaque cards one step up (#FFFFFF / #1E1F22);
//  • one accent — deep teal #1F6F8B — for primary actions, selection and focus; in dark mode text / icons use the
//    lifted #6CC0DB while filled buttons keep #1F6F8B under white text (AA both ways);
//  • semantic colours only for state: red error, amber warning, green done, purple AI / extraction suggestion;
//  • SF Pro for text, tabular figures for every number;
//  • Liquid Glass only on navigation, the bottom tab bar, sheets and floating buttons (iOS 26 glassEffect, system
//    material before); content cards stay opaque for legibility.
// Contrast (WCAG 2.1, text on canvas / card / well, both modes): t1 ≥ 13:1, t2 ≥ 6.8:1, t3 ≥ 4.8:1, accent ≥ 5.0:1,
// red / amber / green / purple ≥ 4.8:1; white on accentFill 5.7:1 (AA for body text everywhere).

import SwiftUI
import UIKit

enum Theme {
    // MARK: colour

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }
    private static func dynamic(_ light: UInt32, _ lightAlpha: CGFloat, _ dark: UInt32, _ darkAlpha: CGFloat) -> Color {
        Color(uiColor: UIColor {
            $0.userInterfaceStyle == .dark ? UIColor(hex: dark).withAlphaComponent(darkAlpha) : UIColor(hex: light).withAlphaComponent(lightAlpha)
        })
    }

    /// Canvas: warm grey / graphite.
    static let canvas = dynamic(0xF3F1EE, 0x121315)
    /// Cards and grouped rows (opaque).
    static let surface = dynamic(0xFFFFFF, 0x1E1F22)
    /// Secondary surface (inputs, chips, tiles inside a card, the original-page well).
    static let well = dynamic(0xF7F5F2, 0x26272B)
    /// 0.5 pt borders.
    static let hairline = dynamic(0xE2DED8, 0x2F3034)
    static let textPrimary = dynamic(0x1B1A19, 0xF2F0EC)
    static let textSecondary = dynamic(0x55524E, 0xB3AFA8)
    static let textTertiary = dynamic(0x6B6761, 0x97938C)
    /// Deep teal: text, icons, selection (lifted in dark mode).
    static let accent = dynamic(0x1F6F8B, 0x6CC0DB)
    /// Filled buttons (white text on top in both modes).
    static let accentFill = dynamic(0x1F6F8B, 0x1F6F8B)
    static let accentSoft = dynamic(0x1F6F8B, 0.10, 0x6CC0DB, 0.14)
    static let success = dynamic(0x25784A, 0x62CF92)
    static let caution = dynamic(0x9A5B00, 0xF2B84E)
    /// Amber dots / rings (brighter than the amber text colour).
    static let cautionDot = dynamic(0xD98A00, 0xF2B84E)
    static let critical = dynamic(0xB8322A, 0xFF7A70)
    /// AI / extraction suggestion.
    static let suggestion = dynamic(0x6A4BB8, 0xB9A2FF)
    static let criticalSoft = dynamic(0xB8322A, 0.10, 0xFF7A70, 0.14)
    static let cautionSoft = dynamic(0xD98A00, 0.13, 0xF2B84E, 0.14)
    static let successSoft = dynamic(0x25784A, 0.11, 0x62CF92, 0.13)
    static let suggestionSoft = dynamic(0x6A4BB8, 0.10, 0xB9A2FF, 0.14)
    /// Badge on the tab bar (white text).
    static let badge = dynamic(0xB8322A, 0xE2463C)
    /// Source text ("paper") and its highlighted line.
    static let paper = dynamic(0xFFFDF8, 0x24231F)
    static let paperText = dynamic(0x2A2723, 0xECE7DC)
    static let mark = dynamic(0xFFC400, 0.42, 0xFFC400, 0.30)

    // MARK: type (restrained; Dynamic Type is capped at the root)

    static let largeTitle = Font.system(size: 28, weight: .semibold)
    static let title = Font.system(.title3, weight: .semibold)
    static let headline = Font.system(.subheadline, weight: .semibold)
    static let body = Font.system(.subheadline)
    static let caption = Font.system(.caption)
    static let overline = Font.system(.caption2, weight: .semibold)
    /// Numbers: SF Mono, tabular.
    static func mono(_ style: Font.TextStyle = .subheadline, weight: Font.Weight = .regular) -> Font {
        Font.system(style, design: .monospaced, weight: weight).monospacedDigit()
    }

    // MARK: spacing & shape

    static let gutter: CGFloat = 20
    static let gap: CGFloat = 12
    static let radius: CGFloat = 16
    static let largeRadius: CGFloat = 22
    static let smallRadius: CGFloat = 11
    static let hairlineWidth: CGFloat = 0.5
    static let buttonHeight: CGFloat = 40
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

extension View {
    /// Bars (toolbars, bottom action bars): Liquid Glass on iOS 26+, system bar material before.
    @ViewBuilder func barSurface() -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: .rect(cornerRadius: Theme.radius))
        } else {
            self.background(.bar, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
        }
    }

    /// b15: floating glass (tab bar capsule, banners, floating buttons): Liquid Glass on iOS 26+, ultra-thin
    /// material with a hairline edge and a soft shadow on iOS 18–25.
    @ViewBuilder func glassSurface(cornerRadius: CGFloat = 22) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
        } else {
            self.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5))
                .shadow(color: Color.black.opacity(0.12), radius: 14, y: 6)
        }
    }

    /// b15: interactive glass for a floating button (iOS 26 reacts to touch); same fallback as glassSurface.
    @ViewBuilder func glassButtonSurface(cornerRadius: CGFloat = 22) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
        } else {
            self.glassSurface(cornerRadius: cornerRadius)
        }
    }

    /// b15: sheets keep the system glass on iOS 26; earlier systems get the ultra-thin material behind the cards.
    @ViewBuilder func glassSheetBackground() -> some View {
        if #available(iOS 26.0, *) {
            self
        } else {
            self.presentationBackground(.ultraThinMaterial)
        }
    }

    /// b15 polish: on iOS 26 a hard top scroll edge (opaque, no soft blur) so scrolled text does not ghost under the bar.
    @ViewBuilder func hardTopScrollEdge() -> some View {
        if #available(iOS 26.0, *) {
            self.scrollEdgeEffectStyle(.hard, for: .top)
        } else {
            self
        }
    }

    /// Card: opaque surface, hairline border, no shadow.
    func card(padding: CGFloat = 16) -> some View {
        self.padding(padding)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: Theme.radius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Theme.radius, style: .continuous).strokeBorder(Theme.hairline, lineWidth: Theme.hairlineWidth))
    }

    /// Canvas background for a whole screen.
    func canvas() -> some View {
        self.scrollContentBackground(.hidden).background(Theme.canvas.ignoresSafeArea())
    }
}
