import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Tokens extraídos de img_referencia/ (branding "Aula Virtual" UVEG).
public enum AVColor {
    private static func hex(_ s: String) -> Color { AVColor.parse(s) }

    /// Color dinámico light/dark con variante opcional de alto contraste (iOS 15+).
    /// Sin UIKit (host CI) cae al valor light.
    private static func dyn(_ lightHex: String, _ darkHex: String, highContrast: String? = nil) -> Color {
        #if canImport(UIKit)
        return Color(UIColor { traits in
            let isDark = traits.userInterfaceStyle == .dark
            let high = traits.accessibilityContrast == .high || UIAccessibility.isDarkerSystemColorsEnabled
            if high, let highContrast { return uiColor(highContrast) }
            return uiColor(isDark ? darkHex : lightHex)
        })
        #else
        return parse(lightHex)
        #endif
    }

    #if canImport(UIKit)
    private static func uiColor(_ s: String) -> UIColor {
        var h = s.replacingOccurrences(of: "#", with: "")
        if h.count == 6 { h = "FF" + h }
        let v = UInt64(h, radix: 16) ?? 0xFF_FFFFFF
        return UIColor(red: CGFloat((v >> 16) & 0xFF) / 255,
                       green: CGFloat((v >> 8) & 0xFF) / 255,
                       blue: CGFloat(v & 0xFF) / 255,
                       alpha: CGFloat((v >> 24) & 0xFF) / 255)
    }
    #endif
    public static func color(_ s: String) -> Color { parse(s) }
    private static func parse(_ s: String) -> Color {
        var h = s.replacingOccurrences(of: "#", with: "")
        if h.count == 6 { h = "FF" + h }
        let v = UInt64(h, radix: 16) ?? 0xFF_FFFFFF
        let a = Double((v >> 24) & 0xFF) / 255, r = Double((v >> 16) & 0xFF) / 255
        let g = Double((v >> 8) & 0xFF) / 255, b = Double(v & 0xFF) / 255
        return Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }
    public static let brandPrimary = hex("#6D28D9")   // violeta CTA/logo
    public static let brandInk = dyn("#6D28D9", "#C4B5FD")
    public static let liveInk = dyn("#047857", "#6EE7B7")
    public static let brandPrimarySoft = hex("#7C3AED")
    public static let brandNavy = hex("#0F172A")      // headers/sidebars oscuros
    public static let brandNavySoft = hex("#172554")
    public static let brandBlue = hex("#2563EB")      // acento pizarrón del mockup maestro
    public static let surface = dyn("#FFFFFF", "#151B26")
    public static let background = dyn("#F5F7FB", "#0B0F17")
    public static let liveGreen = hex("#10B981")      // píldora "Clase en vivo"
    public static let leaveRed = hex("#EF4444")
    public static let warnAmber = hex("#F59E0B")
    public static let ink = dyn("#111827", "#EDF1F7")
    public static let inkMuted = dyn("#6B7280", "#9AA4B2", highContrast: "#374151")
    public static let cardStroke = dyn("#E5E7EB", "#2A3342")
}

public enum AVSpacing {
    public static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 16, l: CGFloat = 24, xl: CGFloat = 32
}

public enum AVRadius {
    public static let card: CGFloat = 16, control: CGFloat = 12, pill: CGFloat = 999
}

public enum AVFont {
    /// Los tamaños fijos se usan solo en encabezados decorativos; el resto usa estilos de texto
    /// para respetar Dynamic Type (Ajustes → Tamaño de texto).
    public static func title(_ size: CGFloat = 28) -> Font {
        switch size {
        case ..<20: return .system(.title3, design: .default).weight(.bold)
        case ..<26: return .system(.title2, design: .default).weight(.bold)
        default: return .system(.title, design: .default).weight(.bold)
        }
    }
    public static let body = Font.body
    public static let caption = Font.caption
    public static let monoTimer = Font.system(.footnote, design: .rounded).weight(.semibold)
}
