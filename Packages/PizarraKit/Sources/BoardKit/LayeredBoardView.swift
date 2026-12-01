import SwiftUI
import Domain
import DesignSystem
import OSLog
#if canImport(UIKit)
import UIKit
typealias BoardBitmap = UIImage
#else
import AppKit
typealias BoardBitmap = NSImage
#endif

/// Render de 3 capas (plan F2):
///  1) CAPA COMMITTED: página rasterizada a Image (ImageRenderer) solo en commits → frame O(1).
///  2) CAPA ACTIVA: Canvas con `activeRemote` + `draft` (redraw completo pero solo trazos abiertos).
///  3) OVERLAY: cursores remotos (F3). Input: StrokeSampler (UIKit coalesced) en la cima.
public struct LayeredBoardView: View {
    @ObservedObject var store: SceneStore
    @ObservedObject var camera: Camera
    var canDraw: Bool
    var pencilOnly: Bool
    var onBegin: (CGPoint) -> Void
    var onChange: ([CGPoint], [CGPoint]) -> Void   // puntos en coords de vista
    var onEnd: (CGPoint) -> Void
    var lastColor: String
    var lastWidth: Double
    var cursorLabels: [String: String]
    var latencyUserId: String?

    public init(store: SceneStore, camera: Camera, canDraw: Bool, pencilOnly: Bool,
                onBegin: @escaping (CGPoint) -> Void,
                onChange: @escaping ([CGPoint], [CGPoint]) -> Void,
                onEnd: @escaping (CGPoint) -> Void,
                lastColor: String, lastWidth: Double,
                cursorLabels: [String: String] = [:], latencyUserId: String? = nil) {
        self.store = store; self.camera = camera; self.canDraw = canDraw; self.pencilOnly = pencilOnly
        self.onBegin = onBegin; self.onChange = onChange; self.onEnd = onEnd
        self.lastColor = lastColor; self.lastWidth = lastWidth; self.cursorLabels = cursorLabels
        self.latencyUserId = latencyUserId
    }

    @State private var committed: BoardBitmap?
    @State private var committedRevision = -1
    @State private var cachedStrokeIds: Set<String> = []
    @State private var committedTraceIds: [String] = []

    private let quality: CGFloat = 1.5   // raster 1.5× world (memoria ≈22MB/ pág actual)

    public var body: some View {
        GeometryReader { geo in
            let size = geo.size
            let _ = camera.updateFit(size)
            let s = camera.totalScale
            let ox = (size.width - CGFloat(BoardScene.worldWidth) * s) / 2 + camera.offset.width
            let oy = (size.height - CGFloat(BoardScene.worldHeight) * s) / 2 + camera.offset.height

            ZStack(alignment: .topLeading) {
                Color.white
                // capa 1
                if let img = committed {
                    boardImage(img)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: CGFloat(BoardScene.worldWidth) * s,
                               height: CGFloat(BoardScene.worldHeight) * s)
                        .position(x: ox + CGFloat(BoardScene.worldWidth) * s / 2,
                                  y: oy + CGFloat(BoardScene.worldHeight) * s / 2)
                }
                // capa 2 + 3
                Canvas { ctx, _ in
                    for id in committedTraceIds { BoardLatency.record("draw", id) }
                    ctx.translateBy(x: ox, y: oy); ctx.scaleBy(x: s, y: s)
                    for stroke in store.transitionalStrokes(cachedIds: cachedStrokeIds, cachedRevision: committedRevision) {
                        if stroke.fill == true { ctx.fill(InkPath.strokePath(stroke), with: .color(hexA(stroke.colorARGB))) }
                        ctx.stroke(InkPath.strokePath(stroke), with: .color(hexA(stroke.colorARGB)),
                                   style: StrokeStyle(lineWidth: stroke.width, lineCap: .round, lineJoin: .round))
                        if let latencyUserId, stroke.authorId != latencyUserId, stroke.points.count >= 2 {
                            BoardLatency.record("draw", stroke.id)
                        }
                    }
                    if store.draft.count >= 2 {
                        ctx.stroke(InkPath.previewPath(store.draft), with: .color(hexA(lastColor)),
                                   style: StrokeStyle(lineWidth: lastWidth, lineCap: .round, lineJoin: .round))
                    }
                    // cursores remotos (overlay) + etiqueta
                    for (uid, c) in store.cursors {
                        let p = CGPoint(x: Double(c.0.x), y: Double(c.0.y))
                        ctx.fill(Path(ellipseIn: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)),
                                 with: .color(hexA(cursorColor(uid))))
                        if let name = cursorLabels[uid] {
                            ctx.draw(Text(name).font(.title2.weight(.medium))
                                        .foregroundColor(hexA(cursorColor(uid))),
                                     at: CGPoint(x: p.x + 26, y: p.y - 10), anchor: .leading)
                        }
                    }
                }
                // input
                StrokeSampler(enabled: canDraw, pencilOnly: pencilOnly,
                              onBegin: { p, _ in onBegin(p) },
                              onChange: { co, pr in onChange(co, pr) },
                              onEnd: { onEnd($0) })
                    .frame(width: size.width, height: size.height)
                    .allowsHitTesting(canDraw)
            }
            .task(id: store.commitRevision) { raster() }
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("boardStats")
            .accessibilityLabel("\(trazoCount()) trazos")
            // pinch zoom global
            .gesture(MagnificationGesture().onChanged { camera.zoom(by: ($0 > 1 ? 1.01 : 0.99)) })
        }
    }

    private func trazoCount() -> Int {
        store.currentPage?.objects.count ?? 0
    }

    @MainActor
    private func raster() {
        let objects = store.currentPage?.objects ?? []
        let pageView = PageCanvasView(objects: objects,
                                      width: CGFloat(BoardScene.worldWidth),
                                      height: CGFloat(BoardScene.worldHeight),
                                      colorProvider: { hexA($0) })
        let renderer = ImageRenderer(content: pageView.frame(
            width: CGFloat(BoardScene.worldWidth),
            height: CGFloat(BoardScene.worldHeight)))
        renderer.scale = quality
        #if canImport(UIKit)
        let img = renderer.uiImage
        #else
        let img = renderer.nsImage
        #endif
        if let img {
            if let latencyUserId {
                committedTraceIds = objects.compactMap { object in
                    guard case .stroke(let stroke) = object, stroke.authorId != latencyUserId,
                          stroke.id.hasPrefix("s-\(stroke.authorId)-") else { return nil }
                    return stroke.id
                }
            }
            cachedStrokeIds = Set(objects.compactMap { object in
                if case .stroke(let stroke) = object { return stroke.id }; return nil
            })
            committed = img
            committedRevision = store.commitRevision
        }
    }

    func cursorColor(_ uid: String) -> String { "#FF2563EB" }
}

/// Página rasterizada (capa 1) — mismo dibujo vectorial que la web.
public struct PageCanvasView: View {
    let objects: [SceneObject]
    let width: CGFloat
    let height: CGFloat
    let colorProvider: (String) -> Color

    /// El tamaño del texto es una propiedad del objeto de pizarra; se aproxima a un estilo de
    /// texto del sistema para que también respete Dynamic Type.
    static func textFont(_ size: Double) -> Font {
        switch size {
        case ..<14: return .caption2
        case ..<20: return .caption
        case ..<30: return .body
        default: return .title3
        }
    }

    public var body: some View {
        Canvas { ctx, _ in
            // rejilla suave
            for gx in stride(from: CGFloat(0), through: width, by: 256) {
                var p = Path(); p.move(to: CGPoint(x: gx, y: 0))
                p.addLine(to: CGPoint(x: gx, y: height))
                ctx.stroke(p, with: .color(Color(white: 0.94)), lineWidth: 1)
            }
            for gy in stride(from: CGFloat(0), through: height, by: 256) {
                var p = Path(); p.move(to: CGPoint(x: 0, y: gy))
                p.addLine(to: CGPoint(x: width, y: gy))
                ctx.stroke(p, with: .color(Color(white: 0.94)), lineWidth: 1)
            }
            for obj in objects {
                switch obj {
                case .stroke(let s):
                    if s.fill == true { ctx.fill(InkPath.strokePath(s), with: .color(colorProvider(s.colorARGB))) }
                    ctx.stroke(InkPath.strokePath(s), with: .color(colorProvider(s.colorARGB)),
                               style: StrokeStyle(lineWidth: s.width, lineCap: .round, lineJoin: .round))
                case .text(let t):
                    ctx.draw(Text(t.content).font(Self.textFont(t.size))
                                .foregroundColor(colorProvider(t.color)),
                             at: CGPoint(x: Double(t.x), y: Double(t.y)), anchor: .topLeading)
                }
            }
        }
    }
}

private func hexA(_ s: String) -> Color { AVColor.color(s) }

private func boardImage(_ bmp: BoardBitmap) -> Image {
    #if canImport(UIKit)
    return Image(uiImage: bmp)
    #else
    return Image(nsImage: bmp)
    #endif
}

/// Marcadores QA correlacionados por strokeId con el emulador Android.
public enum BoardLatency {
    public static let enabled = CommandLine.arguments.contains("--qa-latency")
    private static let log = Logger(subsystem: "mx.uveg.pizarra.qa", category: "latency")
    private static let lock = NSLock()
    private static var recorded: Set<String> = []

    public static func record(_ stage: String, _ strokeId: String) {
        lock.lock()
        let first = recorded.insert(stage + ":" + strokeId).inserted
        lock.unlock()
        guard first else { return }
        let ms = Int64(Date().timeIntervalSince1970 * 1000)
        log.notice("PIZARRA_LATENCY \(stage, privacy: .public) \(strokeId, privacy: .public) \(ms, privacy: .public)")
    }
}
