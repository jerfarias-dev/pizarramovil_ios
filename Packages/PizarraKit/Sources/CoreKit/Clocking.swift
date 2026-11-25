import Foundation

/// Protocolo de reloj inyectable: producción usa SystemClock; tests usan VirtualClock
/// (obligatorio para validar escalerolas/gracias/reclaim de forma determinista, plan §5.5.7).
public protocol Clocking: Sendable {
    var nowMs: Int64 { get }
}

public struct SystemClock: Clocking {
    public init() {}
    public var nowMs: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}

/// Reloj virtual sincronizado para tests: `advance` dispara callbacks pendientes.
public final class VirtualClock: Clocking, @unchecked Sendable {
    private let lock = NSLock()
    private var _nowMs: Int64
    private var scheduled: [(atMs: Int64, id: String, action: @Sendable () -> Void)] = []

    public init(startMs: Int64 = 1_732_500_000_000) { self._nowMs = startMs }

    public var nowMs: Int64 { lock.lock(); defer { lock.unlock() }; return _nowMs }

    public func schedule(id: String, afterMs: Int64, _ action: @escaping @Sendable () -> Void) {
        lock.lock()
        scheduled.append((nowMsLocked + afterMs, id, action))
        scheduled.sort { $0.atMs < $1.atMs }
        lock.unlock()
    }

    public func cancel(id: String) {
        lock.lock(); scheduled.removeAll { $0.id == id }; lock.unlock()
    }

    /// Avanza el tiempo y dispara todo lo pendiente hasta start+ms (en orden).
    public func advance(byMs ms: Int64) {
        lock.lock()
        let target = nowMsLocked + ms
        var due: [(atMs: Int64, id: String, action: @Sendable () -> Void)] = []
        while let first = scheduled.first, first.atMs <= target {
            scheduled.removeFirst()
            due.append(first)
        }
        _nowMs = target
        lock.unlock()
        for item in due { item.action() }
    }

    private var nowMsLocked: Int64 { _nowMs }
}
