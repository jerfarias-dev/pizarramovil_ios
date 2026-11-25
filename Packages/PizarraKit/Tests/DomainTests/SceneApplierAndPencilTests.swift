import XCTest
@testable import Domain
@testable import Data

/// Recolector de eventos del stream (el patrón del host real en F7).
actor EventCollector {
    private(set) var events: [ServerEvent] = []
    private var task: Task<Void, Never>?
    func start(_ stream: AsyncStream<ServerEvent>) {
        task = Task { for await e in stream { events.append(e) } }
    }
    func wait(ms: Int) async { try? await Task.sleep(nanoseconds: UInt64(ms) * 1_000_000) }
    func reset() { events = [] }
}

final class SceneApplierTests: XCTestCase {
    func testStrokeAppendAndInverseErase() {
        var scene = BoardScene(sceneBaseSeq: 0, current: 1, pages: [ScenePage(index: 1, objects: [])])
        let inv = SceneApplier.apply(.strokeBegin(strokeId: "s1", authorId: "u1", tool: .pen,
                                                  color: "#FF000000", width: 6, page: 1,
                                                  start: WorldPoint(100, 100)), to: &scene)
        XCTAssertEqual(inv, .erase(objectId: "s1"))
        SceneApplier.apply(.strokePoints(strokeId: "s1",
                                         delta: [WorldPoint(110, 110), WorldPoint(120, 105)],
                                         interrupted: false), to: &scene)
        if case .stroke(let s) = scene.pages[0].objects.first {
            XCTAssertEqual(s.points.count, 3)
        } else { XCTFail("trazo no aplicado") }
        _ = SceneApplier.apply(.erase(objectId: "s1"), to: &scene)
        XCTAssertTrue(scene.pages[0].objects.isEmpty)
    }

    func testInterruptedFlagClearsOnEnd() {
        var scene = BoardScene(sceneBaseSeq: 0, current: 1, pages: [ScenePage(index: 1, objects: [])])
        SceneApplier.apply(.strokeBegin(strokeId: "s2", authorId: "u1", tool: .pen,
                                        color: "#FF000000", width: 6, page: 1,
                                        start: WorldPoint(0, 0)), to: &scene)
        SceneApplier.apply(.strokePoints(strokeId: "s2", delta: [WorldPoint(5, 5)],
                                         interrupted: true), to: &scene)
        SceneApplier.apply(.strokeEnd(strokeId: "s2"), to: &scene)
        if case .stroke(let s) = scene.pages[0].objects.first { XCTAssertFalse(s.interrupted) }
        else { XCTFail() }
    }
}

final class ServerCorePencilTests: XCTestCase {
    private func smallGrace() -> GraceConfig {
        GraceConfig(pingTimeoutMs: 40, reclaimPencilMs: 30, rosterGraceMs: 60,
                    rejoinWindowMs: 2_000, retentionMs: 1_000, ladderMs: [10, 20], jitter: 0)
    }
    private func session(carlosHolds: Bool) -> LiveSession {
        LiveSession(id: "ses-test", classId: "MAT-101",
                    startedAt: Date(timeIntervalSince1970: 1_732_500_000), code: "MT101",
                    status: .live,
                    pencil: PencilState(holderId: carlosHolds ? "u-carlos" : nil,
                                        leaseExpiresAt: nil, leaseEpoch: 1),
                    participants: [
                        ParticipantPresence(userId: "u-carlos", micOn: true, camOn: true, handRaised: false, inCall: true),
                        ParticipantPresence(userId: "u-ana", micOn: false, camOn: false, handRaised: false, inCall: true),
                    ],
                    countConnected: 2, countLimit: 60, grace: smallGrace())
    }
    private func users() throws -> [User] {
        [User(id: "u-carlos", name: "Carlos", role: .teacher, email: "cm@uveg.edu.mx", avatar: "CM", colorARGB: "#FF6D28D9"),
         User(id: "u-ana", name: "Ana", role: .student, email: "22003456@uveg.edu.mx", avatar: "AA", colorARGB: "#FF7C3AED")]
    }

    @MainActor
    func testStrokeDeniedWithoutPencilAndAckedWithIt() async throws {
        let core = ServerCore(session: session(carlosHolds: false), users: try users(),
                              scene: BoardScene(sceneBaseSeq: 0, current: 1, pages: [ScenePage(index: 1, objects: [])]))
        let anaStream = await core.connect(userId: "u-ana", isTeacher: false)
        let col = EventCollector(); await col.start(anaStream)

        // ana dibuja sin lápiz -> opRejected
        await core.handleDoc(fromUserId: "u-ana", clientMsgId: "c1",
                             event: .strokeBegin(strokeId: "s1", authorId: "u-ana", tool: .pen,
                                                 color: "#FF000000", width: 6, page: 1,
                                                 start: WorldPoint(10, 10)))
        await col.wait(ms: 50)
        let evs = await col.events
        XCTAssertTrue(evs.contains { if case .opRejected(.notPencilHolder, "c1") = $0 { true } else { false } },
                      "dibujar sin el lápiz debe rechazarse")

        // toma y nueva op -> aplicada + ack (5 ops = lote)
        await core.handleControl(fromUserId: "u-ana", event: .pencilTake(userId: "u-ana"))
        await col.wait(ms: 30)
        for i in 1...5 {
            await core.handleDoc(fromUserId: "u-ana", clientMsgId: "ok-\(i)",
                                 event: .textSet(TextObject(id: "t\(i)", authorId: "u-ana", content: "x",
                                                            x: 1, y: 1, color: "#FF000000", size: 20)))
        }
        await col.wait(ms: 50)
        let evs2 = await col.events
        XCTAssertTrue(evs2.contains { if case .ack(_, let ids) = $0, ids.contains("ok-5") { true } else { false } })
    }

    @MainActor
    func testReclaimFreesPencilAfterLinkLoss() async throws {
        let core = ServerCore(session: session(carlosHolds: true), users: try users(),
                              scene: BoardScene(sceneBaseSeq: 0, current: 1, pages: [ScenePage(index: 1, objects: [])]))
        let carlosStream = await core.connect(userId: "u-carlos", isTeacher: true)
        let col = EventCollector(); await col.start(carlosStream)
        // ping(40) + reclaim(30) = 70ms -> lápiz libre
        await core.serverDetectedLinkLoss(userId: "u-carlos")
        await col.wait(ms: 200)
        let state = await core.pencil
        XCTAssertNil(state.holderId, "reclaim por desconexión debe liberar el lápiz")
        await core.expel(userId: "u-carlos")
    }

    @MainActor
    func testIdempotentReflushAppliesOnce() async throws {
        let core = ServerCore(session: session(carlosHolds: false), users: try users(),
                              scene: BoardScene(sceneBaseSeq: 0, current: 1, pages: [ScenePage(index: 1, objects: [])]))
        _ = await core.connect(userId: "u-ana", isTeacher: false)
        await core.handleControl(fromUserId: "u-ana", event: .pencilTake(userId: "u-ana"))
        let ev = DocEvent.textSet(TextObject(id: "t1", authorId: "u-ana", content: "hola",
                                             x: 5, y: 5, color: "#FF000000", size: 20))
        await core.handleDoc(fromUserId: "u-ana", clientMsgId: "dup", event: ev)
        await core.handleDoc(fromUserId: "u-ana", clientMsgId: "dup", event: ev) // re-flush: NO debe duplicar
        await core.resume(userId: "u-ana", lastAckedSeq: 0)
        let objs = await core.scene.pages.flatMap(\.objects)
        XCTAssertEqual(objs.count, 1, "el reenvío idempotente de la misma op no duplica objetos")
    }
}
