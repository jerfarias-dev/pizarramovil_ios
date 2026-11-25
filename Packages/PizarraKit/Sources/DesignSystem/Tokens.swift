import SwiftUI

/// Tokens extraídos de img_referencia/ (branding "Aula Virtual" UVEG).
public enum AVColor {
    private static func hex(_ s: String) -> Color { AVColor.parse(s) }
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
    public static let brandPrimarySoft = hex("#7C3AED")
    public static let brandNavy = hex("#0F172A")      // headers/sidebars oscuros
    public static let brandNavySoft = hex("#172554")
    public static let brandBlue = hex("#2563EB")      // acento pizarrón del mockup maestro
    public static let surface = hex("#FFFFFF")
    public static let background = hex("#F5F7FB")
    public static let liveGreen = hex("#10B981")      // píldora "Clase en vivo"
    public static let leaveRed = hex("#EF4444")
    public static let warnAmber = hex("#F59E0B")
    public static let ink = hex("#111827")
    public static let inkMuted = hex("#6B7280")
    public static let cardStroke = hex("#E5E7EB")
}

public enum AVSpacing {
    public static let xs: CGFloat = 4, s: CGFloat = 8, m: CGFloat = 16, l: CGFloat = 24, xl: CGFloat = 32
}

public enum AVRadius {
    public static let card: CGFloat = 16, control: CGFloat = 12, pill: CGFloat = 999
}

public enum AVFont {
    public static func title(_ size: CGFloat = 28) -> Font { .system(size: size, weight: .bold, design: .default) }
    public static let body = Font.system(size: 16, weight: .regular)
    public static let caption = Font.system(size: 13, weight: .regular)
    public static let monoTimer = Font.system(size: 15, weight: .semibold, design: .rounded)
}
