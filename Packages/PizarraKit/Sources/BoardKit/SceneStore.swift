import Foundation
import SwiftUI
import Combine
import Domain
import CoreKit

/// Motor de escena observable (F2): **3 capas de verdad** —
/// `scene` = objetos COMMITS (cacheables), `activeRemote` = trazos abiertos de terceros,
/// `draft` = trazo local en curso. La invalidación del caché solo ocurre en commit
/// (strokeEnd/erase/textSet/page/snapshot) → el costo por frame NO crece con la escena.
@MainActor
public final class SceneStore: ObservableObject {
    @Published public private(set) var scene: BoardScene
    @Published public private(set) var pencil = PencilState()
    @Published public private(set) var activeRemote: [String: InkStroke] = [:]
    @Published public private(set) var pendingLocal: [String: (page: Int, stroke: InkStroke)] = [:]
    private var messageStrokes: [String: String] = [:]
    @Published public var draft: [WorldPoint] = []
    /// bump en cada commit → dispara re-rasterizado de la capa cacheada
    @Published public private(set) var commitRevision: Int = 0
    /// cursores efímeros (F3): userId -> (punto, ts)
    @Published public var cursors: [String: (WorldPoint, Int64)] = [:]

    private(set) var recorded: [(ts: Int64, ev: DocEvent)] = []
    public var recordedEvents: [(ts: Int64, ev: DocEvent)] { recorded }
    private var recording = false
    private let clock: any Clocking

    public init(scene: BoardScene, recording: Bool = true, clock: any Clocking = SystemClock()) {
        self.scene = scene; self.recording = recording; self.clock = clock
    }

    public var currentPage: ScenePage? { scene.pages.first { $0.index == scene.current } }

    public func retainLocal(_ stroke: InkStroke, page: Int) {
        // A fast echo may already have committed this stroke before finger-up.
        guard !scene.pages.flatMap(\.objects).contains(where: {
            if case .stroke(let s) = $0 { return s.id == stroke.id }; return false
        }) else { return }
        pendingLocal[stroke.id] = (page, stroke)
    }

    public func trackMessage(_ id: String, strokeId: String) { messageStrokes[id] = strokeId }

    public func transitionalStrokes(cachedIds: Set<String>, cachedRevision: Int? = nil) -> [InkStroke] {
        var strokes = activeRemote
        for (id, value) in pendingLocal where value.page == scene.current { strokes[id] = value.stroke }
        if cachedRevision != commitRevision {
            for object in currentPage?.objects ?? [] {
                if case .stroke(let stroke) = object, !cachedIds.contains(stroke.id) { strokes[stroke.id] = stroke }
            }
        }
        return Array(strokes.values)
    }

    public func apply(_ ev: ServerEvent) {
        switch ev {
        case .doc(let seq, let e, let author):
            if case .snapshot(let s) = e { scene = s; activeRemote = [:]; pendingLocal = [:]; messageStrokes = [:]; bump(); return }
            if recording && seq > 0 { recorded.append((clock.nowMs, e)) }
            switch e {
            case .strokeBegin(let id, let a, let tool, let color, let width, _, let start):
                activeRemote[id] = InkStroke(id: id, authorId: a, tool: tool, colorARGB: color,
                                             width: width, points: [start])
            case .strokePoints(let id, let delta, let interrupted):
                if activeRemote[id] == nil {
                    activeRemote[id] = InkStroke(id: id, authorId: author, tool: .pen,
                                                 colorARGB: "#FF111827", width: 6, points: [])
                }
                activeRemote[id]?.points.append(contentsOf: delta)
                if interrupted { activeRemote[id]?.interrupted = true }
            case .strokeEnd(let id):
                pendingLocal.removeValue(forKey: id)
                messageStrokes = messageStrokes.filter { $0.value != id }
                if var s = activeRemote.removeValue(forKey: id) {
                    s.interrupted = false
                    appendToCurrentPage(.stroke(s))
                }
                bump()
            case .erase(let oid):
                pendingLocal.removeValue(forKey: oid)
                if activeRemote.removeValue(forKey: oid) != nil { bump(); return }
                let pIdx = scene.pages.firstIndex { $0.index == scene.current } ?? 0
                guard pIdx < scene.pages.count else { return }
                scene.pages[pIdx].objects.removeAll { obj in
                    switch obj {
                    case .stroke(let s): return s.id == oid
                    case .text(let t): return t.id == oid
                    }
                }
                bump()
            case .textSet(let t):
                replaceObject(id: t.id, with: .text(t)); bump()
            case .pageOp(let op, let idx):
                switch op {
                case .add:
                    let next = (scene.pages.map(\.index).max() ?? 0) + 1
                    scene.pages.append(ScenePage(index: next, objects: []))
                case .goto:
                    if scene.pages.contains(where: { $0.index == idx }) { scene.current = idx }
                case .delete:
                    scene.pages.removeAll { $0.index == idx && scene.pages.count > 1 }
                }
                bump()
            case .undo, .snapshot:
                break // undo llega como evento inverso (erase/textSet) por el canal
            }
        case .objectUpsert(let object):
            let id: String
            switch object { case .stroke(let s): id = s.id; case .text(let t): id = t.id }
            activeRemote.removeValue(forKey: id); pendingLocal.removeValue(forKey: id)
            messageStrokes = messageStrokes.filter { $0.value != id }
            replaceObject(id: id, with: object); bump()
        case .pencil(let p, _):
            pencil = p
        case .ephemeral(let e):
            if case .cursorMove(let uid, let pt, let ts) = e { cursors[uid] = (pt, ts) }
        default: break
        }
    }

    private func appendToCurrentPage(_ obj: SceneObject) {
        if let i = scene.pages.firstIndex(where: { $0.index == scene.current }) {
            scene.pages[i].objects.append(obj)
        } else {
            scene.pages.append(ScenePage(index: scene.current, objects: [obj]))
        }
    }
    private func replaceObject(id: String, with obj: SceneObject) {
        guard let i = scene.pages.firstIndex(where: { $0.index == scene.current }) else {
            appendToCurrentPage(obj); return }
        if let j = scene.pages[i].objects.firstIndex(where: { o in
            switch o { case .stroke(let s): return s.id == id; case .text(let t): return t.id == id }
        }) { scene.pages[i].objects[j] = obj } else { scene.pages[i].objects.append(obj) }
    }
    private func bump() { commitRevision &+= 1 }

    /// Trazo rechazado por el servidor (ya no soy holder) -> borrar de active/draft
    public func rejectPreview(strokeId: String) {
        let id = messageStrokes[strokeId] ?? strokeId
        pendingLocal.removeValue(forKey: id)
        messageStrokes = messageStrokes.filter { $0.value != id }
        activeRemote.removeValue(forKey: id)
        if draft.isEmpty == false { draft = [] }
        bump()
    }

    // MARK: - Grabador → fixtures (F2: "el canvas propio alimenta los replays de F3")

    public func clearRecording() { recorded = [] }
}
