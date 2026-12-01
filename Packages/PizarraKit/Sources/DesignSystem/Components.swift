import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// Feedback táctil discreto; se omite si el usuario activó Reducir movimiento.
public enum AVHaptics {
    public static func tap() {
        #if canImport(UIKit)
        guard !UIAccessibility.isReduceMotionEnabled else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        #endif
    }
}

public struct PrimaryButton: View {
    let title: String
    let system: String?
    var style: Style = .violet
    let action: () -> Void

    public enum Style { case violet, outline, danger }

    public init(_ title: String, system: String? = nil, style: Style = .violet, action: @escaping () -> Void) {
        self.title = title; self.system = system; self.style = style; self.action = action
    }

    public var body: some View {
        Button(action: { AVHaptics.tap(); action() }) {
            HStack(spacing: AVSpacing.s) {
                if let system { Image(systemName: system) }
                Text(title).fontWeight(.semibold)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
        }
        .buttonStyle(.plain)
        .foregroundStyle(style == .violet || style == .danger ? .white : AVColor.ink)
        .background(background, in: RoundedRectangle(cornerRadius: AVRadius.control))
        .overlay(RoundedRectangle(cornerRadius: AVRadius.control).stroke(border, lineWidth: style == .outline ? 1.5 : 0))
    }
    private var background: some ShapeStyle {
        switch style {
        case .violet: return AnyShapeStyle(LinearGradient(colors: [AVColor.brandPrimary, AVColor.brandPrimarySoft],
                                                           startPoint: .leading, endPoint: .trailing))
        case .outline: return AnyShapeStyle(AVColor.surface)
        case .danger: return AnyShapeStyle(AVColor.leaveRed)
        }
    }
    private var border: Color { style == .outline ? AVColor.cardStroke : .clear }
}

public struct LiveBadge: View {
    public init() {}
    public var body: some View {
        HStack(spacing: 6) {
            Circle().fill(.white).frame(width: 8, height: 8)
            Text("Clase en vivo").fontWeight(.semibold)
        }
        .font(AVFont.caption)
        .foregroundStyle(.white)
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(AVColor.liveGreen, in: RoundedRectangle(cornerRadius: AVRadius.pill))
    }
}

public struct ChipCounter: View {
    let count: Int
    public init(_ count: Int) { self.count = count }
    public var body: some View {
        HStack(spacing: 4) {
            Image(systemName: "person.2.fill").font(.caption)
            Text("\(count)").fontWeight(.semibold).font(AVFont.caption)
        }
        .foregroundStyle(AVColor.brandNavy)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(AVColor.background, in: Capsule())
        .overlay(Capsule().stroke(AVColor.cardStroke))
    }
}

public struct AvatarCircle: View {
    let initials: String
    let colorARGB: String
    var size: CGFloat = 40
    public init(initials: String, colorARGB: String, size: CGFloat = 40) {
        self.initials = initials; self.colorARGB = colorARGB; self.size = size
    }
    public var body: some View {
        ZStack {
            Circle().fill(Self.colorFromARGB(colorARGB).opacity(0.18))
            Text(initials).font(.body.weight(.bold))
                .foregroundStyle(Self.colorFromARGB(colorARGB))
        }
        .frame(width: size, height: size)
    }
    static func colorFromARGB(_ s: String) -> Color {
        var h = s.replacingOccurrences(of: "#", with: "")
        if h.count == 6 { h = "FF" + h }
        let v = UInt64(h, radix: 16) ?? 0xFF_6D28D9
        return Color(.sRGB, red: Double((v >> 16) & 0xFF) / 255,
                     green: Double((v >> 8) & 0xFF) / 255,
                     blue: Double(v & 0xFF) / 255,
                     opacity: Double((v >> 24) & 0xFF) / 255)
    }
}

public struct AppCard<Content: View>: View {
    @ViewBuilder let content: Content
    public init(@ViewBuilder content: () -> Content) { self.content = content() }
    public var body: some View {
        content
            .padding(AVSpacing.m)
            .background(AVColor.surface, in: RoundedRectangle(cornerRadius: AVRadius.card))
            .overlay(RoundedRectangle(cornerRadius: AVRadius.card).stroke(AVColor.cardStroke, lineWidth: 0.5))
            .shadow(color: .black.opacity(0.05), radius: 8, y: 2)
    }
}
