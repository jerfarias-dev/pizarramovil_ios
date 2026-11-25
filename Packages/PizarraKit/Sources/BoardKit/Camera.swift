import SwiftUI
import Domain
import DesignSystem

/// Cámara world-space 2048x1152 → viewport del dispositivo (zoom/pan).
/// MISMA semántica que la web: los eventos NUNCA llevan píxeles de pantalla.
@MainActor
public final class Camera: ObservableObject {
    @Published public var scale: CGFloat = 1
    @Published public var offset: CGSize = .zero
    private var baseScale: CGFloat = 1

    public init() {}

    /// escala de ajuste inicial: world -> fit del viewSize
    @discardableResult
    public func updateFit(_ viewSize: CGSize) -> CGFloat {
        let s = min(viewSize.width / CGFloat(BoardScene.worldWidth),
                    viewSize.height / CGFloat(BoardScene.worldHeight))
        if abs(baseScale - s) > 0.001 { baseScale = s }
        return baseScale
    }
    public func fit(in viewSize: CGSize) { updateFit(viewSize) }
    public var totalScale: CGFloat { baseScale * scale }

    public func screenToWorld(_ p: CGPoint, in size: CGSize) -> WorldPoint {
        let s = totalScale
        let ox = (size.width - CGFloat(BoardScene.worldWidth) * s) / 2 + offset.width
        let oy = (size.height - CGFloat(BoardScene.worldHeight) * s) / 2 + offset.height
        return WorldPoint(Int32((p.x - ox) / s), Int32((p.y - oy) / s))
    }
    public func worldToScreen(_ p: WorldPoint) -> CGPoint {
        CGPoint(x: Double(p.x) * Double(totalScale), y: Double(p.y) * Double(totalScale))
    }
    public func zoom(by f: CGFloat, clamp: ClosedRange<CGFloat> = 0.4...4) {
        scale = min(max(scale * f, clamp.lowerBound), clamp.upperBound)
    }
    public func pan(_ d: CGSize) { offset.width += d.width; offset.height += d.height }
}
