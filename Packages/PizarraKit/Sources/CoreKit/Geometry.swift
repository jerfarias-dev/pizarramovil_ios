import Foundation

/// Geometría de tinta compartida (espejo Android/esp. web para paridad de decimación).
public enum InkGeometry {

    /// Ramer–Douglas–Peucker: reduce puntos de entrada (120–240 Hz) a ~30 Hz de red
    /// sin pérdida visual (tolerancia en unidades world).
    public static func simplify(_ points: [CGPoint], epsilon: CGFloat) -> [CGPoint] {
        guard points.count > 2 else { return points }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true; keep[points.count - 1] = true
        rdp(points, 0, points.count - 1, epsilon, &keep)
        return points.enumerated().filter { keep[$0.offset] }.map(\.element)
    }

    private static func rdp(_ pts: [CGPoint], _ first: Int, _ last: Int,
                            _ eps: CGFloat, _ keep: inout [Bool]) {
        var maxD: CGFloat = 0; var index = first
        let a = pts[first], b = pts[last]
        for i in (first + 1)..<last {
            let d = perpDistance(pts[i], a, b)
            if d > maxD { maxD = d; index = i }
        }
        if maxD > eps {
            keep[index] = true
            rdp(pts, first, index, eps, &keep)
            rdp(pts, index, last, eps, &keep)
        }
    }

    private static func perpDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        if len2 == 0 { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// Minimiza puntos consecutivos idénticos/temblorosos (<2 unidades world).
    public static func dedupe(_ points: [CGPoint], minSpacing: CGFloat = 2) -> [CGPoint] {
        guard var out = points.first.map({ [$0] }) else { return [] }
        for p in points.dropFirst() {
            if hypot(p.x - out[out.count - 1].x, p.y - out[out.count - 1].y) >= minSpacing { out.append(p) }
        }
        return out
    }
}
