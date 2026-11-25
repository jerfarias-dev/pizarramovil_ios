import XCTest
@testable import Domain
import CoreKit

final class ConnectionStateMachineTests: XCTestCase {
    private func machine(clock: VirtualClock) -> ConnectionStateMachine {
        ConnectionStateMachine(grace: .default, clock: clock, jitterFactor: 0)
    }

    func testLadderScheduleExact() async {
        let clock = VirtualClock()
        let m = machine(clock: clock)
        let first = await m.handle(.linkDown)
        // fase reconnecting + primer retry a 500ms (ladder[0])
        XCTAssertTrue(hasAnyReconnecting(in: first))
        guard let d0 = first.retryDelay else { return XCTFail("sin retry") }
        XCTAssertEqual(d0, 500)

        var attempt = 1
        for expectMs in [1000, 2000, 4000, 8000, 8000, 8000] {
            let e = await m.handle(.retryResult(success: false))
            XCTAssertEqual(e.retryDelay, Int64(expectMs), "intento \(attempt)")
            attempt += 1
        }
        // agotada -> offlineLocal + slowRetry
        let last = await m.handle(.retryResult(success: false))
        XCTAssertTrue(last.contains { if case .phaseChanged(.offlineLocal) = $0 { true } else { false } })
        XCTAssertTrue(last.contains { if case .slowRetry(15_000) = $0 { true } else { false } })
    }

    func testSuccessMidLadderGoesSyncingThenConnected() async {
        let m = machine(clock: VirtualClock())
        _ = await m.handle(.linkDown)
        let e = await m.handle(.retryResult(success: true))
        XCTAssertTrue(e.contains { if case .phaseChanged(.syncing) = $0 { true } else { false } })
        let done = await m.handle(.syncFinished(ok: true))
        XCTAssertTrue(done.contains { if case .phaseChanged(.connected) = $0 { true } else { false } })
    }

    func testNetworkUnavailableStopsThenAvailableRestarts() async {
        let m = machine(clock: VirtualClock())
        _ = await m.handle(.linkDown)
        _ = await m.handle(.networkUnavailable)
        let back = await m.handle(.networkAvailable)
        XCTAssertEqual(back.retryDelay, 500) // retry inmediato desde inicio de escalerola
    }

    func testExpelledIsTerminalAndStopsRetries() async {
        let m = machine(clock: VirtualClock())
        _ = await m.handle(.linkDown)
        let e = await m.handle(.serverExpelled(reason: "gracia agotada"))
        XCTAssertTrue(e.contains { if case .phaseChanged(.expelled) = $0 { true } else { false } })
        XCTAssertTrue(e.contains { if case .stopAll = $0 { true } else { false } })
        // un retry tardío NO revive la sesión:
        let late = await m.handle(.retryResult(success: true))
        XCTAssertTrue(late.isEmpty || !late.contains { if case .phaseChanged(.syncing) = $0 { true } else { false } })
        let rejoin = await m.handle(.rejoinAccepted)
        XCTAssertTrue(rejoin.contains { if case .phaseChanged(.connected) = $0 { true } else { false } })
    }

    // helpers
    private func hasPhase(_ p: ConnectionPhase, in effects: [ConnectionStateMachine.Effect]) -> Bool {
        effects.contains { if case .phaseChanged(let x) = $0, x == p { true } else { false } }
    }
    private func hasAnyReconnecting(in effects: [ConnectionStateMachine.Effect]) -> Bool {
        effects.contains { if case .phaseChanged(.reconnecting) = $0 { true } else { false } }
    }
}

private extension [ConnectionStateMachine.Effect] {
    var retryDelay: Int64? {
        for e in self { if case .scheduleRetry(let d, _) = e { return d } }
        return nil
    }
}
