import XCTest
import Domain
import Data
import BoardKit

final class ContinuousInkTests: XCTestCase {
    @MainActor func testRemoteObjectUpdateKeepsLocalDraftAndPendingInk() {
        let store=SceneStore(scene:BoardScene(sceneBaseSeq:0,current:1,pages:[ScenePage(index:1,objects:[])]))
        let local=InkStroke(id:"local",authorId:"me",tool:.pen,colorARGB:"#FF000000",width:6,points:[WorldPoint(0,0),WorldPoint(10,10)])
        store.retainLocal(local,page:1);store.draft=[WorldPoint(30,30),WorldPoint(40,40)]
        let remote=TextObject(id:"web",authorId:"teacher",content:"Clase",x:100,y:100,color:"#FF000000",size:32)
        store.apply(.objectUpsert(.text(remote)))
        store.apply(.objectUpsert(.text(remote)))
        XCTAssertEqual(store.currentPage?.objects.count,1)
        XCTAssertEqual(store.pendingLocal.count,1);XCTAssertEqual(store.draft.count,2)
        store.apply(.objectUpsert(.stroke(local)))
        XCTAssertTrue(store.pendingLocal.isEmpty);XCTAssertEqual(store.currentPage?.objects.count,2)
    }

    @MainActor func testPendingEchoAndRasterHandoffNeverLoseOrDuplicateStroke() throws {
        let store = SceneStore(scene: try Fixtures.loadScene())
        let stroke = InkStroke(id: "continuous", authorId: "a", tool: .pen, colorARGB: "#FF000000",
                               width: 6, points: [WorldPoint(10, 10), WorldPoint(100, 100)])
        let cached = Set(store.transitionalStrokes(cachedIds: []).map(\.id))
        store.retainLocal(stroke, page: store.scene.current)
        store.draft = []
        func visible() -> [InkStroke] { store.transitionalStrokes(cachedIds: cached).filter { $0.id == stroke.id } }
        XCTAssertEqual(visible().count, 1)
        store.apply(.doc(seq: 1001, .strokeBegin(strokeId: stroke.id, authorId: "a", tool: .pen,
            color: "#FF000000", width: 6, page: store.scene.current, start: WorldPoint(10, 10)), authorId: "a"))
        XCTAssertEqual(visible().first?.points.count, 2, "Partial echo must not replace the full local stroke")
        store.apply(.doc(seq: 1002, .strokePoints(strokeId: stroke.id, delta: [WorldPoint(100, 100)], interrupted: false), authorId: "a"))
        store.apply(.doc(seq: 1003, .strokeEnd(strokeId: stroke.id), authorId: "a"))
        XCTAssertTrue(store.pendingLocal.isEmpty)
        XCTAssertEqual(visible().count, 1, "Confirmed stroke remains vector-visible before the bitmap is ready")
        XCTAssertFalse(store.transitionalStrokes(cachedIds: cached.union([stroke.id])).contains { $0.id == stroke.id })
        store.retainLocal(stroke, page: store.scene.current)
        XCTAssertTrue(store.pendingLocal.isEmpty, "An echo before finger-up must not leave a stale preview")
    }

    @MainActor func testRejectedPendingStrokeIsRemovedByMessageId() throws {
        let store = SceneStore(scene: try Fixtures.loadScene())
        store.retainLocal(InkStroke(id: "rejected", authorId: "a", tool: .pen, colorARGB: "#FF000000",
                                   width: 6, points: [WorldPoint(1, 1), WorldPoint(2, 2)]), page: store.scene.current)
        store.trackMessage("http-message", strokeId: "rejected")
        store.rejectPreview(strokeId: "http-message")
        XCTAssertTrue(store.pendingLocal.isEmpty)
    }
    @MainActor func testMultiplePendingStrokesSurviveNextGesture() throws {
        let store = SceneStore(scene: try Fixtures.loadScene())
        for id in ["first", "second"] {
            store.retainLocal(InkStroke(id: id, authorId: "a", tool: .pen, colorARGB: "#FF000000",
                                       width: 6, points: [WorldPoint(1, 1), WorldPoint(2, 2)]), page: store.scene.current)
        }
        store.draft = [WorldPoint(3, 3)]
        XCTAssertEqual(store.pendingLocal.count, 2)
        XCTAssertEqual(Set(store.transitionalStrokes(cachedIds: []).map(\.id)).intersection(["first", "second"]).count, 2)
    }
}
