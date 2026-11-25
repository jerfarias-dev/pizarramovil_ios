import Foundation

/// Escalerola de reintentos con jitter (plan §5.5.2): 0.5/1/2/4/8/8/8 s ± 20%.
/// La usa el ConnectionStateMachine; en tests se pasa `jitterFactor` determinista.
public struct RetryLadder: Sendable, Equatable {
    public let baseMs: [Int64]
    public let jitter: Double

    public init(baseMs: [Int64], jitter: Double = 0.2) {
        precondition(!baseMs.isEmpty); precondition((0...1).contains(jitter))
        self.baseMs = baseMs; self.jitter = jitter
    }

    public var totalMs: Int64 { baseMs.reduce(0, +) }

    /// delay del intento i-ésimo (0-based). `jitterFactor` en [-1,1]: -1 => *0.8, +1 => *1.2.
    public func delayMs(attempt i: Int, jitterFactor: Double = 0) -> Int64 {
        precondition((-1...1).contains(jitterFactor))
        let base = baseMs[min(i, baseMs.count - 1)]
        return Int64(Double(base) * (1 + jitter * jitterFactor))
    }

    /// jitter aleatorio simétrico para producción
    public func randomJitterFactor() -> Double { Double.random(in: -1...1) }
}

public struct RetryPolicy: Sendable {
    public let ladder: RetryLadder
    /// retry lento post-escalerola (modo OFFLINE_LOCAL), plan §5.5.4
    public let slowRetryMs: Int64

    public init(ladder: RetryLadder, slowRetryMs: Int64 = 15_000) {
        self.ladder = ladder; self.slowRetryMs = slowRetryMs
    }
}
