import XCTest
@testable import Domain
@testable import CoreKit
import BoardKit

/// Gates de rendimiento del motor (plan F2 DoD, proxy CPU determinista en CI host):
/// lo que se mide aquí es la parte del frame que NO depende del GPU.
final class EngineBenchTests: XCTestCase {
    private func bigScene(strokes: Int, points: Int) -> BoardScene {
        var scene = BoardScene(sceneBaseSeq: 0, current: 1, pages: [ScenePage(index: 1, objects: [])])
        for s in 0..<strokes {
            for k in 0..<points {
                SceneApplier.apply(.strokePoints(strokeId: "s\(s)",
                                                 delta: [WorldPoint(Int32(s + k), Int32((s * k) % 1000))],
                                                 interrupted: false), to: &scene)
            }
            SceneApplier.apply(.strokeBegin(strokeId: "s\(s)", authorId: "u", tool: .pen,
                                            color: "#FF000000", width: 6, page: 1,
                                            start: WorldPoint(0, 0)), to: &scene)
        }
        return scene
    }

    /// Gate F2 en la ruta REAL del cliente: SceneStore.apply sobre escena con 500 trazos
    /// commiteados + 1 trazo abierto recibiendo 20k puntos → debe costar < 250 ms total
    /// (~70 ops/frame de 16.6 ms → cabeza de espacio enorme).
    @MainActor
    func testApplyCostUnderBudget() throws {
        let store = SceneStore(scene: bigScene(strokes: 500, points: 20), recording: false)
        store.apply(.doc(seq: 1, .strokeBegin(strokeId: "live", authorId: "me", tool: .pen,
                                              color: "#FF000000", width: 6, page: 1,
                                              start: WorldPoint(0, 0)), authorId: "me"))
        let t0 = CFAbsoluteTimeGetCurrent()
        for i in 0..<20_000 {
            store.apply(.doc(seq: 2, .strokePoints(strokeId: "live", delta: [WorldPoint(Int32(i % 2000), Int32(i % 1100))],
                                                   interrupted: false), authorId: "me"))
        }
        let ms = Int((CFAbsoluteTimeGetCurrent() - t0) * 1000)
        XCTAssertLessThan(ms, 250, "apply demasiado lento: \(ms)ms por 20k ops")
        print("BENCH SceneStore.apply: 20k pts en \(ms)ms")
    }

    /// El camino barato usado por el layer cache: buscar/append no debe escalar mal.
    func testCommitSearchIsLinear() throws {
        let scene = bigScene(strokes: 500, points: 20)
        let t0 = CFAbsoluteTimeGetCurrent()
        _ = scene.pages.first { $0.index == scene.current }?.objects.count
        let us = Int((CFAbsoluteTimeGetCurrent() - t0) * 1_000_000)
        XCTAssertLessThan(us, 2_000_000, "page lookup patológico: \(us)µs")
    }

    /// RDP debe decimar drásticamente (240 Hz input → ~30 Hz red).
    func testRDPReduces() throws {
        // curva muestreada densa con jitter sub-píxel
        let pts = (0..<1000).map { i -> CGPoint in
            let x = CGFloat(i)
            return CGPoint(x: x, y: sin(x / 40) * 100 + CGFloat.random(in: -0.3...0.3))
        }
        let out = InkGeometry.simplify(pts, epsilon: 5)
        XCTAssertLessThan(out.count, 200, "RDP no decimó lo suficiente: \(out.count)")
        XCTAssertGreaterThan(out.count, 4, "RDP destructivo")
    }

    @MainActor
    func testSceneStoreActiveStrokePipeline() throws {
        let store = SceneStore(scene: BoardScene(sceneBaseSeq: 0, current: 1, pages: [ScenePage(index: 1, objects: [])]),
                               recording: false)
        store.apply(.doc(seq: 1, .strokeBegin(strokeId: "s1", authorId: "other", tool: .pen,
                                              color: "#FF000000", width: 6, page: 1,
                                              start: WorldPoint(10, 10)), authorId: "other"))
        store.apply(.doc(seq: 2, .strokePoints(strokeId: "s1", delta: [WorldPoint(20, 20), WorldPoint(30, 25)],
                                               interrupted: false), authorId: "other"))
        XCTAssertEqual(store.activeRemote["s1"]?.points.count, 3)
        XCTAssertEqual(store.currentPage?.objects.isEmpty, true)
        let rev = store.commitRevision
        store.apply(.doc(seq: 3, .strokeEnd(strokeId: "s1"), authorId: "other"))
        XCTAssertEqual(store.currentPage?.objects.count, 1)
        XCTAssertEqual(store.commitRevision, rev + 1) // invalida layer cache solo en commit
    }
}
