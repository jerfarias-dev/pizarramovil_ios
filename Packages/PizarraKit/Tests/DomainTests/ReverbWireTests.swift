import XCTest
@testable import Domain
@testable import Data

/// Mapeo Reverb/Pusher → ServerEvent (pure functions; la integración live se corre
/// el día que el equipo backend levante Reverb — estos tests congelan el formato).
final class ReverbWireTests: XCTestCase {

    func testPublishFrameShape() throws {
        let e = DocEvent.strokeBegin(strokeId: "s1", authorId: "u-ana", tool: .pen,
                                     color: "#FF6D28D9", width: 6, page: 1,
                                     start: WorldPoint(100, 200))
        let trip = try XCTUnwrap(ReverbWire.encodeDoc(e, sid: "ses-x", clientMsgId: "c1"))
        XCTAssertEqual(trip.channel, "private-board.ses-x")
        XCTAssertEqual(trip.event, "client-op")
        let d = try XCTUnwrap(ReverbWire.dict(trip.data))
        XCTAssertEqual(d["type"] as? String, "stroke.begin")
        XCTAssertEqual(d["clientMsgId"] as? String, "c1")
        let dd = try XCTUnwrap(d["d"] as? [String: Any])
        XCTAssertEqual(dd["strokeId"] as? String, "s1")
    }

    func testControlAndEphemeralChannels() throws {
        let ctl = try XCTUnwrap(ReverbWire.encodeControl(.pencilTake(userId: "u-ana"), sid: "ses-x"))
        XCTAssertEqual(ctl.channel, "private-ctl.ses-x")
        let eph = try XCTUnwrap(ReverbWire.encodeEphemeral(
            .presence(ParticipantPresence(userId: "u-ana", micOn: true, camOn: false,
                                          handRaised: false, inCall: true)), sid: "ses-x"))
        XCTAssertEqual(eph.channel, "private-eph.ses-x")
    }

    func testServerEventMappingRoundTrip() throws {
        // Laravel emite: event "op" con data {type, d, seq, authorId}
        let data = ReverbWire.str(["type": "stroke.points",
                                   "d": ["strokeId": "s1", "delta": [[1, 2], [3, 4]], "interrupted": false],
                                   "seq": 42, "authorId": "u-carlos"])
        let ev = try XCTUnwrap(ReverbWire.decode(event: "op", dataRaw: data))
        guard case .doc(let seq, let doc, let author) = ev,
              case .strokePoints(let sid, let delta, _) = doc else {
            return XCTFail("mapeo op incorrecto: \(ev)")
        }
        XCTAssertEqual(seq, 42); XCTAssertEqual(author, "u-carlos")
        XCTAssertEqual(sid, "s1"); XCTAssertEqual(delta.count, 2)

        let pen = try XCTUnwrap(ReverbWire.decode(event: "pencil-state", dataRaw:
            ReverbWire.str(["pencil": ["holderId": "u-ana", "leaseExpiresAt": 1, "leaseEpoch": 7],
                            "note": "cedido"])))
        guard case .pencil(let ps, let note) = pen else { return XCTFail() }
        XCTAssertEqual(ps.holderId, "u-ana"); XCTAssertEqual(ps.leaseEpoch, 7); XCTAssertEqual(note, "cedido")

        let st = try XCTUnwrap(ReverbWire.decode(event: "session-status",
                                                 dataRaw: ReverbWire.str(["status": "paused"])))
        guard case .sessionStatus(let s) = st else { return XCTFail() }
        XCTAssertEqual(s, .paused)

        let ra = try XCTUnwrap(ReverbWire.decode(event: "session-resumed", dataRaw: ReverbWire.str(["baseSeq": 99])))
        XCTAssertEqual(ra, .resumeAck(baseSeq: 99))
    }

    func testPusherFramesIgnorados() {
        XCTAssertNil(ReverbWire.decode(event: "pusher:pong", dataRaw: nil))
        XCTAssertNil(ReverbWire.decode(event: "pusher_internal:subscription_succeeded", dataRaw: "{}"))
    }
}
