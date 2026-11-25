import Foundation
import CoreKit

/// Máquina PASIVA de fases del cliente (plan §5.5). No duerme ni hace timers propia:
/// emite `ConnEffect` que el host (RealtimeChannel) ejecuta y notifica con eventos.
/// Así es 100% determinista bajo VirtualClock en tests.
public actor ConnectionStateMachine {
    public struct State: Sendable, Equatable {
        public var phase: ConnectionPhase = .idle
        public var attempt: Int = 0
        public var downSinceMs: Int64? = nil
        public var networkUnavailable: Bool = false
    }

    public enum Event: Sendable, Equatable {
        case linkDown
        case networkUnavailable
        case networkAvailable
        case retryResult(success: Bool)
        case syncFinished(ok: Bool)
        case serverExpelled(reason: String)
        case rejoinAccepted          // expulsión previa + reingreso dentro de ventana
        case manualRetry
        case leave
    }

    public enum Effect: Sendable, Equatable {
        case scheduleRetry(delayMs: Int64, attempt: Int)
        case slowRetry(delayMs: Int64)
        case phaseChanged(ConnectionPhase)
        case stopAll
    }

    public private(set) var state = State()
    private let grace: GraceConfig
    private let clock: any Clocking
    private let jitterFactor: Double

    public init(grace: GraceConfig = .default, clock: any Clocking = SystemClock(),
                jitterFactor: Double = 0) {
        self.grace = grace; self.clock = clock; self.jitterFactor = jitterFactor
    }

    public var phase: ConnectionPhase { state.phase }

    @discardableResult
    public func handle(_ event: Event) -> [Effect] {
        var effects: [Effect] = []
        switch event {
        case .linkDown:
            guard !isTerminal, state.phase != .offlineLocal,
                  !isReconnecting else { break }
            state.downSinceMs = clock.nowMs
            state.attempt = 0
            effects += beginReconnecting(&effects)

        case .networkUnavailable:
            state.networkUnavailable = true
            if isDownish {
                set(.offlineLocal, &effects)
                // sin ruta: NO martillar; esperar networkAvailable (plan §5.5)
            }

        case .networkAvailable:
            state.networkUnavailable = false
            if isDownish {
                effects += beginReconnecting(&effects) // retry inmediato al recuperar ruta
            }

        case .retryResult(let ok):
            guard isReconnectingOrSlow else { break }
            if ok {
                set(.syncing, &effects)
            } else {
                state.attempt += 1
                if state.attempt < grace.ladderMs.count {
                    effects.append(.scheduleRetry(
                        delayMs: ladderDelay(state.attempt), attempt: state.attempt))
                } else {
                    set(.offlineLocal, &effects)
                    effects.append(.slowRetry(delayMs: 15_000)) // reintentos lentos
                }
            }

        case .manualRetry:
            guard state.phase == .offlineLocal else { break }
            effects += beginReconnecting(&effects)

        case .rejoinAccepted:
            state = State()
            set(.connected, &effects)

        case .syncFinished(let ok):
            guard state.phase == .syncing else { break }
            if ok {
                state = State() // reset ladder
                set(.connected, &effects)
            } else {
                effects += beginReconnecting(&effects)
            }

        case .serverExpelled(let reason):
            state.attempt = 0
            set(.expelled(reason: reason), &effects)
            effects.append(.stopAll) // el reingreso es acción de usuario, no socket

        case .leave:
            state = State()
            set(.idle, &effects)
        }
        return effects
    }

    // MARK: - helpers

    private var isTerminal: Bool {
        if case .expelled = state.phase { return true }
        if case .rejoinClosed = state.phase { return true }
        return false
    }
    private var isReconnecting: Bool {
        if case .reconnecting = state.phase { return true }
        return false
    }

    private var isDownish: Bool {
        switch state.phase {
        case .reconnecting, .offlineLocal, .syncing: return true
        default: return false
        }
    }
    private var isReconnectingOrSlow: Bool {
        if case .reconnecting = state.phase { return true }
        return state.phase == .offlineLocal
    }

    private func beginReconnecting(_ effects: inout [Effect]) -> [Effect] {
        set(.reconnecting(attempt: state.attempt,
                          msRemaining: remainingLadderMs), &effects)
        return [.scheduleRetry(delayMs: ladderDelay(state.attempt), attempt: state.attempt)]
    }

    private var remainingLadderMs: Int64 {
        grace.ladderMs.dropFirst(state.attempt).reduce(0, +)
    }

    private func ladderDelay(_ i: Int) -> Int64 {
        let base = grace.ladderMs[min(i, grace.ladderMs.count - 1)]
        return Int64(Double(base) * (1 + grace.jitter * jitterFactor))
    }

    private func set(_ p: ConnectionPhase, _ effects: inout [Effect]) {
        guard p != state.phase else { return }
        state.phase = p
        effects.append(.phaseChanged(p))
    }
}
