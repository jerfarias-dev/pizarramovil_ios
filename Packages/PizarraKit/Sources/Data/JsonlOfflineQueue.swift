import Foundation
import Domain
import CoreKit

/// Cola offline DURABLE (plan §5.5.3): JSON-lines en Application Support;
/// sobrevive crash/cierre. Límites: N eventos / 2 MB -> AppError.queueFull.
/// Solo se purga por ACK del servidor (ids confirmados).
public actor JsonlOfflineQueue: OfflineQueue {
    private let url: URL
    private var queueItems: [QueuedDoc] = []
    public let maxItems: Int
    public let maxBytes: Int

    public init(fileName: String = "offline_queue.jsonl",
                maxItems: Int = 200, maxBytes: Int = 2_000_000) throws {
        let fm = FileManager.default
        let dir = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                             appropriateFor: nil, create: true)
                .appendingPathComponent("pizarra", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        url = dir.appendingPathComponent(fileName)
        self.maxItems = maxItems; self.maxBytes = maxBytes
        if let data = try? Data(contentsOf: url),
           let text = String(data: data, encoding: .utf8) {
            queueItems = text.split(separator: "\n").compactMap {
                (try? JSONDecoder().decode(QueuedDoc.self, from: Data($0.utf8)))
            }
        }
    }

    public func enqueue(_ item: QueuedDoc) throws {
        guard queueItems.count < maxItems else {
            throw AppError(.queueFull, message: "Cola llena: modo solo lectura")
        }
        let approx = item.encoded.utf8.count + 64
        guard totalBytes + approx < maxBytes else {
            throw AppError(.queueFull, message: "Cola llena (2 MB)")
        }
        queueItems.append(item)
        persist()
    }

    public func items() -> [QueuedDoc] { queueItems }
    public func count() -> Int { queueItems.count }

    public func purge(ids: Set<String>) {
        let before = queueItems.count
        queueItems.removeAll { ids.contains($0.clientMsgId) }
        if queueItems.count != before { persist() }
    }

    public func clear() { queueItems = []; persist() }

    private var totalBytes: Int { queueItems.reduce(0) { $0 + $1.encoded.utf8.count + 64 } }

    private func persist() {
        let text = queueItems
            .compactMap { try? JSONEncoder().encode($0) }
            .compactMap { String(data: $0, encoding: .utf8) }
            .joined(separator: "\n")
        try? text.data(using: .utf8)?.write(to: url, options: .atomic)
    }
}
