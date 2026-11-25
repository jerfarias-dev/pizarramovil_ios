import Foundation
import CoreGraphics
import SwiftUI
import Domain

/// Constructores de Path compartidos — MISMA spec de suavizado en iOS/Android/web
/// (Bézier de punto medio) → paridad visual garantizada.
public enum InkPath {
    public static func strokePath(_ s: InkStroke) -> Path {
        previewPath(s.points, tool: s.tool)
    }

    public static func previewPath(_ points: [WorldPoint], tool: ToolType = .pen) -> Path {
        var p = Path()
        guard points.count >= 2 else { return p }
        let cg = points.map { CGPoint(x: Double($0.x), y: Double($0.y)) }
        switch tool {
        case .line:
            p.move(to: cg[0]); p.addLine(to: cg[cg.count - 1])
        case .rect:
            let r = bounds(cg)
            p.move(to: CGPoint(x: r.minX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.minY))
            p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
            p.addLine(to: CGPoint(x: r.minX, y: r.maxY))
            p.closeSubpath()
        case .circle:
            p = Path(ellipseIn: bounds(cg))
        default:
            p.move(to: cg[0])
            if cg.count == 2 { p.addLine(to: cg[1]) }
            else {
                for i in 1..<(cg.count - 1) {
                    let mid = CGPoint(x: (cg[i].x + cg[i+1].x) / 2, y: (cg[i].y + cg[i+1].y) / 2)
                    p.addQuadCurve(to: mid, control: cg[i])
                }
                p.addLine(to: cg[cg.count - 1])
            }
        }
        return p
    }

    private static func bounds(_ pts: [CGPoint]) -> CGRect {
        let xs = pts.map(\.x), ys = pts.map(\.y)
        let x0 = xs.min()!, x1 = xs.max()!, y0 = ys.min()!, y1 = ys.max()!
        return CGRect(x: x0, y: y0, width: max(x1 - x0, 1), height: max(y1 - y0, 1))
    }
}
