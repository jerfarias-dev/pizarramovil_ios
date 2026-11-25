import Foundation
import SwiftUI
import Combine
import Domain

/// Store observable de la escena (lado VIEW del motor de render). Recibe ServerEvents
/// y mantiene el BoardScene; F2 lo sustituye por el motor 3 capas sin tocar las Views.
@MainActor
public final class SceneStore: ObservableObject {
    @Published public private(set) var scene: BoardScene
    @Published public private(set) var pencil = PencilState()
    private var openStroke: (id: String, page: Int)?

    public init(scene: BoardScene) { self.scene = scene }

    public var currentPage: ScenePage? { scene.pages.first { $0.index == scene.current } }

    public func apply(_ ev: ServerEvent) {
        switch ev {
        case .doc(_, let e, _):
            if case .snapshot(let s) = e { scene = s; return }
            _ = SceneApplier.apply(e, to: &scene)
            switch e {
            case .strokeBegin(let id, _, _, _, _, let page, _):
                openStroke = (id, page)
            case .strokeEnd:
                openStroke = nil
            default: break
            }
        case .pencil(let p, _):
            pencil = p
        default:
            break
        }
    }

    /// Trazo rechazado por el servidor (no holder) -> borrar preview local (plan §2.2)
    public func rejectPreview(strokeId: String) {
        for p in scene.pages.indices {
            scene.pages[p].objects.removeAll { obj in
                if case .stroke(let s) = obj { return s.id == strokeId }
                return false
            }
        }
        openStroke = nil
    }
}
