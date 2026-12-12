// OiOi Cohort Atlas · design tokens.
// Calm, international, data-first (references: Apple Health records, Things 3, Linear):
//  • warm off-white canvas in light mode, true black in dark mode; surfaces one step up with hairline borders;
//  • one accent — deep teal-indigo — used for primary actions, selection and focus only;
//  • SF Pro for text, SF Mono with tabular figures for every number, restrained sizes;
//  • semantic colours (success / caution / critical) reserved for review state and QC, never decoration;
//  • Liquid Glass only on bars (iOS 26+); content surfaces stay opaque for legibility.

import SwiftUI
import UIKit

enum Theme {
    // MARK: colour

    private static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }

    /// Canvas: warm off-white / true black.
    static let canvas = dynamic(0xF7F5F0, 0x000000)
    /// Cards and grouped rows.
    static let surface = dynamic(0xFFFFFF, 0x111214)
    /// Secondary surface (inputs, chips, the original-page well).
    static let well = dynamic(0xF0EEE8, 0x1A1B1E)
    /// 0.5 pt borders.
    static let hairline = dynamic(0xE3E0D8, 0x2A2C30)
    static let textPrimary = dynamic(0x1B1D21, 0xF2F2F3)
    static let textSecondary = dynamic(0x5F636B, 0xA0A4AC)
    static let textTertiary = dynamic(0x8E9198, 0x6E727A)
    /// Deep teal-indigo accent (AA contrast on canvas in both modes).
    static let accent = dynamic(0x1F5C78, 0x6FB3D2)
    static let accentSoft = dynamic(0xE3EEF3, 0x14303D)
    static let success = dynamic(0x2E7D5B, 0x5CC495)
    static let caution = dynamic(0xA4660C, 0xE5A84B)
    static let critical = dynamic(0xB3372F, 0xF0766C)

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
    static let radius: CGFloat = 14
    static let smallRadius: CGFloat = 9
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
