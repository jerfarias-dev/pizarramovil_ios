import SwiftUI
import Domain
import DesignSystem

/// Pizarrón F0: Canvas de SwiftUI (redraw completo — válido para escenas de demo;
/// F2 añade capas cacheadas + muestreo coalesced UIKit sin cambiar la firma pública).
public struct InkCanvasView: View {
    @ObservedObject var store: SceneStore
    @ObservedObject var camera: Camera
    let canDraw: Bool
    let tool: ToolType
    let color: String
    let width: Double
    let onStroke: ([WorldPoint], ToolType) -> Void

    @State private var drawing = false
    @State private var localPts: [WorldPoint] = []

    public init(store: SceneStore, camera: Camera, canDraw: Bool, tool: ToolType,
                color: String, width: Double, onStroke: @escaping ([WorldPoint], ToolType) -> Void) {
        self.store = store; self.camera = camera; self.canDraw = canDraw
        self.tool = tool; self.color = color; self.width = width; self.onStroke = onStroke
    }

    public var body: some View {
        GeometryReader { geo in
            let size = geo.size
            Canvas { ctx, _ in
                ctx.translateBy(x: (size.width - CGFloat(BoardScene.worldWidth) * camera.totalScale) / 2 + camera.offset.width,
                                y: (size.height - CGFloat(BoardScene.worldHeight) * camera.totalScale) / 2 + camera.offset.height)
                ctx.scaleBy(x: camera.totalScale, y: camera.totalScale)
                // rejilla suave del mockup (guía visual, no objeto de escena)
                drawGrid(in: ctx)
                for obj in store.currentPage?.objects ?? [] {
                    switch obj {
                    case .stroke(let s): drawStroke(s.inkPoints(toCloseWith: nil), color: s.colorARGB,
                                                    width: s.width, closed: s.tool == .rect, ctx: ctx)
                    case .text(let t):
                        ctx.draw(Text(t.content).font(.system(size: t.size))
                                    .foregroundColor(hexColor(t.color)), at: CGPoint(x: Double(t.x), y: Double(t.y)),
                                 anchor: .topLeading)
                    }
                }
                if drawing, !localPts.isEmpty {
                    drawStroke(localPts, color: color, width: width,
                               closed: tool == .rect || tool == .circle, ctx: ctx)
                }
            }
            .gesture(drawGesture(in: size))
            .gesture(MagnificationGesture().onChanged { v in camera.zoom(by: Float(v) > 1 ? 1.02 : 0.98) })
            .background(AVColor.surface)
        }
    }

    // MARK: - dibujo

    private func drawGrid(in ctx: GraphicsContext) {
        var p = Path()
        for x in stride(from: 0, through: BoardScene.worldWidth, by: 256) {
            p.move(to: CGPoint(x: Double(x), y: 0)); p.addLine(to: CGPoint(x: Double(x), y: Double(BoardScene.worldHeight)))
        }
        for y in stride(from: 0, through: BoardScene.worldHeight, by: 256) {
            p.move(to: CGPoint(x: 0, y: Double(y))); p.addLine(to: CGPoint(x: Double(BoardScene.worldWidth), y: Double(y)))
        }
        ctx.stroke(p, with: .color(AVColor.background), lineWidth: 1)
    }

    private func drawStroke(_ pts: [WorldPoint], color: String, width: Double,
                            closed: Bool, ctx: GraphicsContext) {
        guard pts.count > 1 else { return }
        let path = smoothPath(pts, closed: closed)
        ctx.stroke(path, with: .color(hexColor(color)),
                   style: StrokeStyle(lineWidth: CGFloat(width), lineCap: .round, lineJoin: .round))
    }

    /// Bézier de punto medio (misma spec iOS/Android/web — plan §3.1 F2): suavizado idéntico.
    private func smoothPath(_ pts: [WorldPoint], closed: Bool) -> Path {
        var p = Path()
        guard pts.count > 1 else { return p }
        let cg = pts.map { CGPoint(x: Double($0.x), y: Double($0.y)) }
        p.move(to: cg[0])
        if cg.count == 2 { p.addLine(to: cg[1]); return p }
        for i in 1..<(cg.count - 1) {
            let mid = CGPoint(x: (cg[i].x + cg[i+1].x) / 2, y: (cg[i].y + cg[i+1].y) / 2)
            p.addQuadCurve(to: mid, control: cg[i])
        }
        if closed { p.closeSubpath() } else { p.addLine(to: cg[cg.count - 1]) }
        return p
    }

    // MARK: - gestos

    private func drawGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 1)
            .onChanged { v in
                guard canDraw else { return }
                if !drawing { drawing = true; localPts = [camera.screenToWorld(v.startLocation, in: size)] }
                let w = camera.screenToWorld(v.location, in: size)
                if w != localPts.last { localPts.append(w) }
            }
            .onEnded { v in
                guard canDraw, drawing else { drawing = false; return }
                drawing = false
                let pts = localPts
                localPts = []
                guard pts.count > 1 else { return }
                onStroke(pts, tool)
            }
    }
}

private extension InkStroke {
    func inkPoints(toCloseWith extra: WorldPoint?) -> [WorldPoint] {
        extra.map { points + [$0] } ?? points
    }
}

func hexColor(_ s: String) -> Color { AVColor.color(s) }
