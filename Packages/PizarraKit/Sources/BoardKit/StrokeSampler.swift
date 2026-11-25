import SwiftUI

#if canImport(UIKit)
import UIKit

/// Input de alta tasa para el pizarrón: overrides UIResponder touches* +
/// event.coalescedTouches(for:) / predictedTouches(for:) — la ruta CANÓNICA para Apple Pencil
/// (SDK 27 ya no expone esos helpers desde UIGestureRecognizer). Pencil-priority + palm rejection:
/// un lápiz activo hace caso omiso a dedos nuevos hasta su lift.
public final class StrokeSamplerUIView: UIView {
    public var pencilOnly: Bool = true
    public var enabled: Bool = true
    public var onBegin: ((CGPoint, Bool) -> Void)?
    public var onChange: (([CGPoint], [CGPoint]) -> Void)?
    public var onEnd: ((CGPoint) -> Void)?

    private weak var pen: UITouch?

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = true   // UIView: default false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard enabled, pen == nil, let e = event else { return }
        // preferir pencil si existe entre los nuevos
        let sorted = touches.sorted { ($0.type == .pencil) && ($1.type != .pencil) }
        guard let candidate = sorted.first(where: { $0.type == .pencil || !pencilOnly }) else { return }
        pen = candidate
        onBegin?(candidate.location(in: self), candidate.type == .pencil)
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard enabled, let p = pen, let e = event else { return }
        let co = (e.coalescedTouches(for: p) ?? [p]).map { $0.location(in: self) }
        let pr = (e.predictedTouches(for: p) ?? []).map { $0.location(in: self) }
        onChange?(co, pr)
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let p = pen, touches.contains(p) { onEnd?(p.location(in: self)) }
        pen = nil
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let p = pen, touches.contains(p) { onEnd?(p.location(in: self)) }
        pen = nil
    }
}

/// Representable SwiftUI. `enabled` deshabilita input cuando el usuario no tiene lápiz.
public struct StrokeSampler: UIViewRepresentable {
    var enabled: Bool
    var pencilOnly: Bool
    var onBegin: (CGPoint, Bool) -> Void
    var onChange: ([CGPoint], [CGPoint]) -> Void
    var onEnd: (CGPoint) -> Void

    public init(enabled: Bool, pencilOnly: Bool = true,
                onBegin: @escaping (CGPoint, Bool) -> Void,
                onChange: @escaping ([CGPoint], [CGPoint]) -> Void,
                onEnd: @escaping (CGPoint) -> Void) {
        self.enabled = enabled; self.pencilOnly = pencilOnly
        self.onBegin = onBegin; self.onChange = onChange; self.onEnd = onEnd
    }

    public func makeUIView(context: Context) -> StrokeSamplerUIView {
        let v = StrokeSamplerUIView()
        v.pencilOnly = pencilOnly
        v.backgroundColor = .clear
        return v
    }

    public func updateUIView(_ uiView: StrokeSamplerUIView, context: Context) {
        uiView.enabled = enabled
        uiView.pencilOnly = pencilOnly
        uiView.onBegin = onBegin
        uiView.onChange = onChange
        uiView.onEnd = onEnd
    }
}

#else
/// Fallback sin UIKit (host CI/tests): DragGesture simple — no se usa en producción.
public struct StrokeSampler: View {
    var enabled: Bool
    var pencilOnly: Bool
    var onBegin: (CGPoint, Bool) -> Void
    var onChange: ([CGPoint], [CGPoint]) -> Void
    var onEnd: (CGPoint) -> Void

    public init(enabled: Bool, pencilOnly: Bool = true,
                onBegin: @escaping (CGPoint, Bool) -> Void,
                onChange: @escaping ([CGPoint], [CGPoint]) -> Void,
                onEnd: @escaping (CGPoint) -> Void) {
        self.enabled = enabled; self.pencilOnly = pencilOnly
        self.onBegin = onBegin; self.onChange = onChange; self.onEnd = onEnd
    }

    public var body: some View {
        Color.clear.gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { v in
                    guard enabled else { return }
                    onChange([v.location], [])
                }
                .onEnded { v in if enabled { onEnd(v.location) } }
        )
    }
}
#endif
