import XCTest
import Foundation
@testable import Data
import Domain

private actor RecoveryInbox {
    var events: [ServerEvent] = []
    func add(_ event: ServerEvent) { events.append(event) }
    func connected() -> Bool { events.contains { if case .phase(.connected) = $0 { return true }; return false } }
    func sawEnd(_ id: String) -> Bool {
        events.contains { if case .doc(_, .strokeEnd(let stroke), _) = $0 { return stroke == id }; return false }
    }
    func rejectedCount() -> Int { events.filter { if case .opRejected = $0 { return true }; return false }.count }
    func holder() -> String? {
        events.reversed().compactMap { if case .pencil(let pencil, _) = $0 { return pencil.holderId }; return nil }.first
    }
}

final class LaravelRecoveryTests: XCTestCase {
    private let base = URL(string: "http://127.0.0.1:8081")!
    private let sid = "ses-mat101-001"

    private func api(_ path: String, token: String? = nil,
                     body: [String: Any]? = nil) async throws -> [String: Any] {
        var req = URLRequest(url: base.appendingPathComponent("api/" + path), timeoutInterval: 5)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response) = try await URLSession.shared.data(for: req)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func wait(_ label: String, seconds: Double = 10,
                      _ probe: () async throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        repeat {
            if try await probe() { return }
            try await Task.sleep(for: .milliseconds(50))
        } while Date() < deadline
        XCTFail("Timeout: " + label)
        throw NSError(domain: "RecoveryTest", code: 1)
    }

    func testDurableQueueAndExpiredPencil() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["LARAVEL_RESILIENCE"] == "1",
                          "Requires Laravel/Reverb and an exclusive seeded MAT-101 session")
        let run = UUID().uuidString
        let carlos = try await api("login", body: ["email": "cmendez@uveg.edu.mx", "password": "demo1234"])
        let ana = try await api("login", body: ["email": "22003456@uveg.edu.mx", "password": "demo1234"])
        let ct = try XCTUnwrap(carlos["token"] as? String)
        let at = try XCTUnwrap(ana["token"] as? String)
        let userData = try JSONSerialization.data(withJSONObject: carlos["user"]!)
        let teacher = try JSONDecoder().decode(WireUser.self, from: userData).toDomain()
        let studentData = try JSONSerialization.data(withJSONObject: ana["user"]!)
        let student = try JSONDecoder().decode(WireUser.self, from: studentData).toDomain()
        let grace = try XCTUnwrap(Fixtures.liveSessions().first).grace
        func channel(_ user: User, _ token: String, _ queue: JsonlOfflineQueue) -> LaravelHttpReverbChannel {
            LaravelHttpReverbChannel(me: user, sessionId: sid,
                config: .init(api: base, reverbWs: URL(string: "ws://127.0.0.1:6001/app/pizarra")!, token: token),
                queue: queue, grace: grace)
        }
        func observe(_ channel: LaravelHttpReverbChannel, _ inbox: RecoveryInbox) -> Task<Void, Never> {
            Task { for await event in channel.events() { await inbox.add(event) } }
        }
        func eventsFor(_ stroke: String) async throws -> [[String: Any]] {
            let data = try await api("board/\(sid)/events", token: ct)
            return (data["events"] as? [[String: Any]] ?? []).filter {
                ($0["d"] as? [String: Any])?["strokeId"] as? String == stroke
            }
        }
        func queueStroke(_ channel: LaravelHttpReverbChannel, _ stroke: String) async throws {
            try await channel.send(doc: .strokeBegin(strokeId: stroke, authorId: teacher.id, tool: .pen,
                color: "#FF000000", width: 6, page: 1, start: WorldPoint(10, 10)),
                clientMsgId: String(stroke.prefix(55)) + "-b")
            try await channel.send(doc: .strokePoints(strokeId: stroke,
                delta: [WorldPoint(20, 20)], interrupted: true),
                clientMsgId: String(stroke.prefix(55)) + "-p")
            try await channel.send(doc: .strokeEnd(strokeId: stroke),
                clientMsgId: String(stroke.prefix(55)) + "-e")
        }

        _ = try await api("board/\(sid)/pencil", token: ct, body: ["action": "grant", "targetUserId": teacher.id])
        let observerQueue = try JsonlOfflineQueue(fileName: "recover-observer-\(run).jsonl")
        let observer = channel(student, at, observerQueue)
        let observerInbox = RecoveryInbox()
        let reader = observe(observer, observerInbox)
        defer { reader.cancel() }
        await observer.open()
        try await wait("observer connected") { await observerInbox.connected() }

        let filename = "recover-\(run).jsonl"
        let queue = try JsonlOfflineQueue(fileName: filename)
        let offline = channel(teacher, ct, queue)
        let stroke = "ios-short-\(run)"
        try await queueStroke(offline, stroke)
        let beforeRestart = await queue.count()
        XCTAssertEqual(beforeRestart, 3)
        let reloaded = try JsonlOfflineQueue(fileName: filename)
        let reloadedCount = await reloaded.count()
        XCTAssertEqual(reloadedCount, 3, "The queue must survive a new repository instance")
        let resumed = channel(teacher, ct, reloaded)
        await resumed.open()
        try await wait("queue drained and peer received stroke") {
            let empty = await reloaded.count() == 0
            let seen = await observerInbox.sawEnd(stroke)
            return empty && seen
        }
        let first = try await eventsFor(stroke)
        XCTAssertEqual(first.map { $0["type"] as? String }, ["stroke.begin", "stroke.points", "stroke.end"])
        try await queueStroke(resumed, stroke)
        let afterRetry = try await eventsFor(stroke)
        XCTAssertEqual(afterRetry.count, 3, "Retry must preserve real server idempotence")
        await resumed.simulateLinkDrop()
        let reconnectStroke = "ios-link-" + run
        try await queueStroke(resumed, reconnectStroke)
        await resumed.simulateLinkRestore()
        try await wait("reconnect publishes pending stroke") {
            let empty = await reloaded.count() == 0
            let seen = await observerInbox.sawEnd(reconnectStroke)
            return empty && seen
        }
        try await resumed.send(control: .leave(userId: teacher.id))

        // Grant uses the configured 60-second lease. Do not extend it for this scenario.
        let grant = try await api("board/\(sid)/pencil", token: ct,
                                 body: ["action": "grant", "targetUserId": teacher.id])
        let pencil = try XCTUnwrap(grant["pencil"] as? [String: Any])
        let expires = try XCTUnwrap(pencil["leaseExpiresAt"] as? Double)
        let remaining = expires / 1000 - Date().timeIntervalSince1970
        XCTAssertLessThanOrEqual(remaining, 61)
        XCTAssertGreaterThan(remaining, 50)
        let staleName = "recover-expired-\(run).jsonl"
        let staleQueue = try JsonlOfflineQueue(fileName: staleName)
        let staleOffline = channel(teacher, ct, staleQueue)
        let staleStroke = "ios-expired-\(run)"
        try await queueStroke(staleOffline, staleStroke)
        print("RECOVERY iOS waiting for the real pencil lease to expire")
        try await Task.sleep(for: .seconds(max(0, remaining) + 0.5))
        let take = try await api("board/\(sid)/pencil", token: at, body: ["action": "take"])
        XCTAssertEqual((take["pencil"] as? [String: Any])?["holderId"] as? String, student.id)

        let staleReloaded = try JsonlOfflineQueue(fileName: staleName)
        let stale = channel(teacher, ct, staleReloaded)
        let staleInbox = RecoveryInbox()
        let staleReader = observe(stale, staleInbox)
        defer { staleReader.cancel() }
        await stale.open(resuming: true)
        try await wait("stale queue rejected and cleared") {
            let empty = await staleReloaded.count() == 0
            let rejected = await staleInbox.rejectedCount()
            let connected = await staleInbox.connected()
            return empty && rejected == 3 && connected
        }
        let holder = await staleInbox.holder()
        XCTAssertEqual(holder, student.id, "Reconnect must restore the current holder")
        let staleEvents = try await eventsFor(staleStroke)
        XCTAssertTrue(staleEvents.isEmpty, "An expired holder cannot publish its offline work")
        try await stale.send(control: .leave(userId: teacher.id))
        try await observer.send(control: .leave(userId: student.id))
        print("RECOVERY iOS OK: durable replay, idempotence, real lease expiry, stale rejection")
    }
}
