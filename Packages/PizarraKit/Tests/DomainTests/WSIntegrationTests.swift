import XCTest
@testable import Domain
@testable import Data
@testable import CoreKit

/// Integración REAL contra el ref-server (contract/tools/ref-server).
/// Correr: node ref-server.mjs 9001 && WS_REF=1 swift test --filter WSIntegrationTests
final class WSIntegrationTests: XCTestCase {
    nonisolated(unsafe) static var boxes: [String: Inbox] = [:]

    actor Inbox {
        var events: [ServerEvent] = []
        func add(_ e: ServerEvent) { events.append(e) }
        func first(where pred: @escaping @Sendable (ServerEvent) -> Bool, timeoutMs: Int64 = 6_000) async -> ServerEvent? {
            let end = Date().addingTimeInterval(Double(timeoutMs) / 1000)
            while Date() < end {
                if let f = events.first(where: pred) { return f }
                try? await Task.sleep(for: .milliseconds(50))
            }
            return events.first(where: pred)
        }
    }

    static let runSid = "ses-it-" + String(Int(Date().timeIntervalSince1970 * 1000))
    private func channel(_ uid: String) async throws -> (WebSocketChannel, Inbox) {
        let user = try XCTUnwrap(Fixtures.users().first { $0.id == uid })
        let session = try XCTUnwrap(Fixtures.liveSessions().first)
        let q = try JsonlOfflineQueue(fileName: "wsit_\(Self.runSid)_\(uid).jsonl", maxItems: 500, maxBytes: 4_000_000)
        let ch = WebSocketChannel(me: user, sessionId: Self.runSid,
                                  baseURL: URL(string: "ws://localhost:9001")!,
                                  queue: q, grace: session.grace)
        let box = Inbox()
        Task { for await ev in ch.events() { await box.add(ev) } }
        return (ch, box)
    }

    override func setUpWithError() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["WS_REF"] == nil,
                      "integration gated: arranca ref-server y usa WS_REF=1")
    }

    func testCarlosAndAnaOverRealWebSocket() async throws {
        let (carlos, cBox) = try await channel("u-carlos")
        let (ana, aBox) = try await channel("u-ana")
        await carlos.open(resuming: false)
        await ana.open(resuming: false)

        // snapshots
        let cSnap = await cBox.first { if case .doc(_, .snapshot, _) = $0 { true } else { false } }
        XCTAssertNotNil(cSnap, "snapshot carlos")

        // ana dibuja sin lápiz → rejected
        try await ana.send(doc: .strokeBegin(strokeId: "q1", authorId: "u-ana", tool: .pen,
                                             color: "#FF000000", width: 6, page: 1,
                                             start: WorldPoint(10, 10)), clientMsgId: "w1")
        let rej = await aBox.first { if case .opRejected(.notPencilHolder, "w1") = $0 { true } else { false } }
        XCTAssertNotNil(rej, "op sin lápiz rechazada por el servidor")

        // secuencia take tras release (eco del servidor en ambos buzones)
        try await carlos.send(control: .pencilRelease(userId: "u-carlos"))
        _ = await cBox.first { if case .pencil(let p, let n?) = $0, p.isFree, n == "liberado" { true } else { false } }
        try await ana.send(control: .pencilTake(userId: "u-ana"))
        let granted = await aBox.first { if case .pencil(let p, _) = $0, p.holderId == "u-ana" { true } else { false } }
        XCTAssertNotNil(granted, "ana tomó el lápiz")

        // ana dibuja → ack del servidor
        try await ana.send(doc: .strokeBegin(strokeId: "q2", authorId: "u-ana", tool: .pen,
                                             color: "#FF6D28D9", width: 6, page: 1,
                                             start: WorldPoint(20, 20)), clientMsgId: "w2")
        try await ana.send(doc: .strokePoints(strokeId: "q2", delta: [WorldPoint(30, 30), WorldPoint(40, 35)],
                                              interrupted: false), clientMsgId: "w3")
        try await ana.send(doc: .strokeEnd(strokeId: "q2"), clientMsgId: "w4")
        let ack = await aBox.first { if case .ack(_, let ids) = $0, ids.contains("w4") { true } else { false } }
        XCTAssertNotNil(ack, "ack por lote llegó al cliente real")

        // carlos ve el trazo de ana en vivo (diff real por socket, no mock)
        let echo = await cBox.first { if case .doc(_, .strokeEnd("q2"), _) = $0 { true } else { false } }
        XCTAssertNotNil(echo, "broadcast entre dos clientes WebSocket reales")

        // ana cae con lápiz → reclaim (timer del SERVIDOR, no del mock)
        await ana.simulateLinkDrop()
        let reclaimed = await cBox.first(timeoutMs: 25_000) {
            if case .pencil(let p, let n?) = $0, p.isFree, n == "reclaim" { true } else { false }
        }
        XCTAssertNotNil(reclaimed, "el servidor liberó el lápiz de ana desconectada")

        // carlos recupera y finaliza → ana reconectada recibe ended
        try await carlos.send(control: .pencilTake(userId: "u-carlos"))
        await ana.simulateLinkRestore()
        try await carlos.send(control: .sessionEnd(userId: "u-carlos"))
        let ended = await cBox.first { if case .sessionStatus(.ended) = $0 { true } else { false } }
        XCTAssertNotNil(ended, "session.end multicast")

        await ana.simulateLinkDrop(); await carlos.simulateLinkDrop() // cierra sockets
    }
}
