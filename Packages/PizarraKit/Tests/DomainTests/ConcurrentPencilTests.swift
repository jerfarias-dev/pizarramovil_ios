import XCTest
@testable import Domain
@testable import Data

/// F3: varios bots + humano comparten un ServerCore; el lápiz es un recurso EXCLUSIVO
/// (la regla de negocio central del proyecto). Este test la garantiza.
final class ConcurrentPencilTests: XCTestCase {
    private func grace() -> GraceConfig {
        GraceConfig(pingTimeoutMs: 40, reclaimPencilMs: 30, rosterGraceMs: 60,
                    rejoinWindowMs: 2_000, retentionMs: 1_000, ladderMs: [10, 20], jitter: 0)
    }
    private func users() -> [User] {
        [User(id: "u-carlos", name: "C", role: .teacher, email: "c@u.mx", avatar: "CM", colorARGB: "#FF6D28D9"),
         User(id: "u-ana", name: "A", role: .student, email: "a@u.mx", avatar: "AA", colorARGB: "#FF2563EB"),
         User(id: "u-bob", name: "B", role: .student, email: "b@u.mx", avatar: "BB", colorARGB: "#FF10B981")]
    }
    private func core() -> ServerCore {
        let s = LiveSession(id: "ses", classId: "MAT", startedAt: Date(), code: "M", status: .live,
                            pencil: PencilState(holderId: nil, leaseExpiresAt: nil, leaseEpoch: 0),
                            participants: users().map { ParticipantPresence(userId: $0.id, micOn: false,
                                camOn: false, handRaised: false, inCall: true) },
                            countConnected: 3, countLimit: 60, grace: grace())
        return ServerCore(session: s, users: users(),
                          scene: BoardScene(sceneBaseSeq: 0, current: 1, pages: [ScenePage(index: 1, objects: [])]))
    }

    @MainActor
    func testPencilIsExclusiveUnderContention() async throws {
        let c = core()
        _ = await c.connect(userId: "u-ana", isTeacher: false)
        _ = await c.connect(userId: "u-bob", isTeacher: false)
        // los dos toman a la vez: solo el primero gana
        await c.handleControl(fromUserId: "u-ana", event: .pencilTake(userId: "u-ana"))
        await c.handleControl(fromUserId: "u-bob", event: .pencilTake(userId: "u-bob"))
        let holder = await c.pencil.holderId
        XCTAssertEqual(holder, "u-ana", "segunda toma debe ser denegada")

        // bob intenta dibujar sin lápiz -> rechazado, sin alterar escena
        await c.handleDoc(fromUserId: "u-bob", clientMsgId: "x",
                          event: .strokeBegin(strokeId: "bad", authorId: "u-bob", tool: .pen,
                                              color: "#FF000000", width: 6, page: 1, start: WorldPoint(1, 1)))
        let objs = await c.scene.pages[0].objects
        XCTAssertTrue(objs.isEmpty)

        // ana sí puede; bob toma tras liberar
        await c.handleControl(fromUserId: "u-ana", event: .pencilRelease(userId: "u-ana"))
        await c.handleControl(fromUserId: "u-bob", event: .pencilTake(userId: "u-bob"))
        let holder2 = await c.pencil.holderId
        XCTAssertEqual(holder2, "u-bob", "tras liberar, otro puede tomar")
    }

    @MainActor
    func testBotStyleReclaimAfterDisconnect() async throws {
        let c = core()
        _ = await c.connect(userId: "u-ana", isTeacher: false)
        await c.handleControl(fromUserId: "u-ana", event: .pencilTake(userId: "u-ana"))
        let heldBefore = await c.pencil.holderId
        XCTAssertNotNil(heldBefore)
        await c.serverDetectedLinkLoss(userId: "u-ana")
        try await Task.sleep(for: .milliseconds(200))
        let after = await c.pencil.holderId
        XCTAssertNil(after, "lápiz liberado por reclaim (el tablero nunca queda bloqueado)")
    }
}
