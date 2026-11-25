import Foundation

/// Reductor escena: aplica DocEvent y devuelve el INVERSO para undo (nil = no undoable).
/// Mutación SIEMPRE por índices (structs value-semantics: copiar y mutar no aplica).
public struct SceneApplier {
    public static func apply(_ e: DocEvent, to scene: inout BoardScene) -> DocEvent? {
        switch e {
        case .strokeBegin(let strokeId, let authorId, let tool, let color, let width, let page, let start):
            let p = ensurePage(index: page, in: &scene)
            scene.pages[p].objects.append(
                .stroke(InkStroke(id: strokeId, authorId: authorId, tool: tool,
                                  colorARGB: color, width: width, points: [start])))
            return .erase(objectId: strokeId)

        case .strokePoints(let strokeId, let delta, let interrupted):
            guard let (p, o) = strokePath(withId: strokeId, in: scene) else { return nil }
            if case .stroke(var s) = scene.pages[p].objects[o] {
                s.points.append(contentsOf: delta)
                if interrupted { s.interrupted = true }
                scene.pages[p].objects[o] = .stroke(s)
            }
            return nil // el undo opera a nivel trazo completo (begin)

        case .strokeEnd(let strokeId):
            guard let (p, o) = strokePath(withId: strokeId, in: scene) else { return nil }
            if case .stroke(var s) = scene.pages[p].objects[o] {
                s.interrupted = false
                scene.pages[p].objects[o] = .stroke(s)
            }
            return nil

        case .textSet(let t):
            let p = ensurePage(index: scene.current, in: &scene)
            if let o = scene.pages[p].objects.firstIndex(where: { objectMatches($0, id: t.id) }) {
                scene.pages[p].objects[o] = .text(t)
            } else {
                scene.pages[p].objects.append(.text(t))
            }
            return .erase(objectId: t.id)

        case .erase(let objectId):
            let p = ensurePage(index: scene.current, in: &scene)
            scene.pages[p].objects.removeAll { objectMatches($0, id: objectId) }
            return nil // F0: undo de borrado no soportado (documentado como límite del mock)

        case .pageOp(let op, let index):
            switch op {
            case .add:
                let next = (scene.pages.map(\.index).max() ?? 0) + 1
                scene.pages.append(ScenePage(index: next, objects: []))
            case .goto:
                if scene.pages.contains(where: { $0.index == index }) { scene.current = index }
            case .delete:
                if scene.pages.count > 1 { scene.pages.removeAll { $0.index == index } }
            }
            return nil

        case .undo, .snapshot:
            return nil
        }
    }

    /// índice de página, creándola si falta.
    /// Commit de un trazo ya cerrado (ruta rápida del servidor al strokeEnd).
    public static func commitStroke(_ s: InkStroke, page: Int, to scene: inout BoardScene) {
        let p = ensurePage(index: page, in: &scene)
        scene.pages[p].objects.append(.stroke(s))
    }

    private static func ensurePage(index: Int, in scene: inout BoardScene) -> Int {
        if let i = scene.pages.firstIndex(where: { $0.index == index }) { return i }
        scene.pages.append(ScenePage(index: index, objects: []))
        return scene.pages.count - 1
    }

    private static func strokePath(withId id: String, in scene: BoardScene) -> (Int, Int)? {
        for p in scene.pages.indices {
            for o in scene.pages[p].objects.indices where objectMatches(scene.pages[p].objects[o], id: id) {
                if case .stroke = scene.pages[p].objects[o] { return (p, o) }
            }
        }
        return nil
    }

    public static func objectMatches(_ o: SceneObject, id: String) -> Bool {
        switch o {
        case .stroke(let s): return s.id == id
        case .text(let t): return t.id == id
        }
    }
}
