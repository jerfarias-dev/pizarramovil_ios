import XCTest
import Domain
import Data
import BoardKit
@testable import FeatureClassRoom

private actor DrawingChannel: RealtimeChannel {
    nonisolated let sessionId: String
    nonisolated let me: User
    private var sent: [DocEvent] = []
    init(user: User, sessionId: String) { me = user; self.sessionId = sessionId }
    nonisolated func events() -> AsyncStream<ServerEvent> { AsyncStream { $0.finish() } }
    func send(doc: DocEvent, clientMsgId: String) async throws {
        try await Task.sleep(for: .milliseconds(5))
        sent.append(doc)
    }
    func documents() -> [DocEvent] { sent }
    func send(ephemeral: EphemeralEvent) async {}
    func send(control: ControlEvent) async throws {}
    func simulateLinkDrop() async {}
    func simulateLinkRestore() async {}
}

final class StrokeBatchingTests: XCTestCase {
    @MainActor
    func testSlowStrokeFlushesByDeadlineAndEndStaysLast() async throws {
        let session = try XCTUnwrap(Fixtures.liveSessions().first)
        let user = try XCTUnwrap(Fixtures.users().first { $0.id == session.pencil.holderId })
        let channel = DrawingChannel(user: user, sessionId: session.id)
        let store = SceneStore(scene: try Fixtures.loadScene())
        let vm = ClassRoomViewModel(channel: channel, core: nil, store: store,
                                    users: [user], session: session)
        vm.phase = .connected
        vm.samplerBegin(CGPoint(x: 100, y: 100))
        vm.samplerChange(coalesced: [CGPoint(x: 120, y: 120)], predicted: [])
        try await Task.sleep(for: .milliseconds(60))
        var sent = await channel.documents()
        XCTAssertEqual(sent.count, 2, "First segment must leave before eight points")
        vm.samplerChange(coalesced: [CGPoint(x: 130, y: 135)], predicted: [])
        try await Task.sleep(for: .milliseconds(70))
        sent = await channel.documents()
        XCTAssertEqual(sent.count, 3, "A sub-threshold batch must leave on its deadline")
        vm.samplerChange(coalesced: [CGPoint(x: 140, y: 145)], predicted: [])
        vm.samplerEnd(CGPoint(x: 150, y: 150))
        XCTAssertTrue(store.draft.isEmpty)
        XCTAssertEqual(store.pendingLocal.count, 1, "Finger-up must retain ink while HTTP/echo are pending")
        try await Task.sleep(for: .milliseconds(100))
        sent = await channel.documents()
        guard case .strokeBegin = sent.first, case .strokeEnd = sent.last else {
            return XCTFail("Stroke begin/end order changed")
        }
        XCTAssertEqual(sent.count, 5, "Cancelled timer must not emit after the end")
    }

    @MainActor
    func testPredictedPointsAreReplacedAndNeverPublished() async throws {
        let session = try XCTUnwrap(Fixtures.liveSessions().first)
        let user = try XCTUnwrap(Fixtures.users().first { $0.id == session.pencil.holderId })
        let channel = DrawingChannel(user: user, sessionId: session.id)
        let store = SceneStore(scene: try Fixtures.loadScene())
        let vm = ClassRoomViewModel(channel: channel, core: nil, store: store,
                                    users: [user], session: session)
        vm.phase = .connected
        let prediction = CGPoint(x: 999, y: 999)
        let predictedWorld = vm.camera.screenToWorld(prediction, in: vm.viewSize)
        vm.samplerBegin(CGPoint(x: 10, y: 10))
        vm.samplerChange(coalesced: [], predicted: [prediction])
        try await Task.sleep(for: .milliseconds(60))
        let predictionOnly = await channel.documents()
        XCTAssertEqual(predictionOnly.count, 1, "Prediction alone must not publish a segment")
        vm.samplerChange(coalesced: [CGPoint(x: 20, y: 20)], predicted: [prediction])
        XCTAssertEqual(store.draft.last, predictedWorld)
        vm.samplerChange(coalesced: [CGPoint(x: 30, y: 30)], predicted: [])
        XCTAssertFalse(store.draft.contains(predictedWorld))
        vm.samplerEnd(CGPoint(x: 40, y: 40))
        try await Task.sleep(for: .milliseconds(100))
        for event in await channel.documents() {
            if case .strokePoints(_, let points, _) = event {
                XCTAssertFalse(points.contains(predictedWorld))
            }
        }
    }
}
