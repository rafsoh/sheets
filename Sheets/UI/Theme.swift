import SwiftUI
import UIKit

extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }

    static func dynamic(light: UInt32, lightAlpha: CGFloat = 1, dark: UInt32, darkAlpha: CGFloat = 1) -> UIColor {
        UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(hex: dark, alpha: darkAlpha)
                : UIColor(hex: light, alpha: lightAlpha)
        }
    }

    static let sheetsCanvas = dynamic(light: 0xF3F2EE, dark: 0x0B0B0C)
    static let sheetsCard = dynamic(light: 0xFFFFFF, dark: 0x171719)
    static let sheetsInk = dynamic(light: 0x1B1A17, dark: 0xF3F2EE)
    static let sheetsInk2 = dynamic(light: 0x75726A, dark: 0x9C998F)
    static let sheetsInk3 = dynamic(light: 0xAEAAA0, dark: 0x5E5B55)
    static let sheetsHairline = dynamic(light: 0x1B1A17, lightAlpha: 0.075, dark: 0xFFFFFF, darkAlpha: 0.075)
    static let sheetsGutter = dynamic(light: 0xFBFAF8, dark: 0x131315)
    static let sheetsAccent = dynamic(light: 0x2F6BFF, dark: 0x5C8DFF)
    static let sheetsAccentSoft = dynamic(light: 0x2F6BFF, lightAlpha: 0.11, dark: 0x5C8DFF, darkAlpha: 0.17)
    static let sheetsChip = dynamic(light: 0x1B1A17, lightAlpha: 0.055, dark: 0xFFFFFF, darkAlpha: 0.075)
}

extension Color {
    static let canvas = Color(uiColor: .sheetsCanvas)
    static let card = Color(uiColor: .sheetsCard)
    static let ink = Color(uiColor: .sheetsInk)
    static let ink2 = Color(uiColor: .sheetsInk2)
    static let ink3 = Color(uiColor: .sheetsInk3)
    static let hairline = Color(uiColor: .sheetsHairline)
    static let gutter = Color(uiColor: .sheetsGutter)
    static let accentBlue = Color(uiColor: .sheetsAccent)
    static let accentSoft = Color(uiColor: .sheetsAccentSoft)
    static let chip = Color(uiColor: .sheetsChip)
}

enum Allo: String {
    case regular = "Allo-Regular"
    case medium = "Allo-Medium"
    case semibold = "Allo-SemiBold"
    case bold = "Allo-Bold"
    case oblique = "Allo-Oblique"
    case boldOblique = "Allo-BoldOblique"
}

extension Font {
    static func allo(_ size: CGFloat, _ weight: Allo = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        .custom(weight.rawValue, size: size, relativeTo: style)
    }
}

extension UIFont {
    static func allo(_ size: CGFloat, _ weight: Allo = .regular) -> UIFont {
        UIFont(name: weight.rawValue, size: size) ?? .systemFont(ofSize: size)
    }

    static func alloTabular(_ size: CGFloat, _ weight: Allo = .regular) -> UIFont {
        let base = allo(size, weight)
        let descriptor = base.fontDescriptor.addingAttributes([
            .featureSettings: [[
                UIFontDescriptor.FeatureKey.type: kNumberSpacingType,
                UIFontDescriptor.FeatureKey.selector: kMonospacedNumbersSelector,
            ]],
        ])
        return UIFont(descriptor: descriptor, size: size)
    }
}

enum PeoplePalette {
    private static let colors: [UInt32] = [0xF2784B, 0x2FB380, 0x8A6FF0, 0xE27D97, 0x3E9BE0, 0xD9A520]

    static func color(for id: String) -> Color {
        let hash = id.unicodeScalars.reduce(UInt32(0)) { $0 &* 31 &+ $1.value }
        return Color(uiColor: UIColor(hex: colors[Int(hash % UInt32(colors.count))]))
    }

    static func initial(_ name: String) -> String {
        name.first.map { String($0).uppercased() } ?? "?"
    }
}
