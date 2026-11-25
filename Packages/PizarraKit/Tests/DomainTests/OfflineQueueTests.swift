import XCTest
@testable import Domain
@testable import CoreKit
import Data

final class OfflineQueueTests: XCTestCase {
    private func makeQueue(items: Int = 4) throws -> JsonlOfflineQueue {
        let name = "test_\(UUID().uuidString).jsonl"
        return try JsonlOfflineQueue(fileName: name, maxItems: items, maxBytes: 10_000)
    }
    private func item(_ id: String) -> QueuedDoc {
        QueuedDoc(clientMsgId: id, ts: 1, encoded: "{}")
    }

    func testEnqueuePurgeAndPersistence() async throws {
        let q = try makeQueue()
        for i in 1...3 { try await q.enqueue(item("m\(i)")) }
        let before = await q.items().count
        XCTAssertEqual(before, 3)
        await q.purge(ids: ["m2"])
        let after = await q.items().map(\.clientMsgId)
        XCTAssertEqual(after, ["m1", "m3"], "purge solo quita ids ackeados")
    }

    func testLimitThrowsQueueFull() async throws {
        let q = try makeQueue(items: 2)
        try await q.enqueue(item("a"))
        try await q.enqueue(item("b"))
        do {
            try await q.enqueue(item("c"))
            XCTFail("debería lanzar queueFull")
        } catch let e as AppError {
            XCTAssertEqual(e.kind, AppError.Kind.queueFull)
        }
    }
}
