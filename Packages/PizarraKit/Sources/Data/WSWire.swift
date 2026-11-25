import Foundation
import Domain
import CoreKit

/// Wire protocol v0.4 (espejo exacto del ref-server y spec asyncapi):
/// doc: stroke.begin/points/end · text.set · erase · page.add/goto/delete · undo
/// control: session.resume/resumed/end/status · pencil.take/release/grant/revoke/granted/denied/released/expired/state
/// ephemeral: cursor.move · presence.update · presence.reconnecting · reaction.add
enum WSWire {

    // MARK: cliente → servidor
    static func encode(_ e: DocEvent, sid: String, clientId: String, clientMsgId: String) -> String? {
        let d: [String: Any]
        let type: String
        switch e {
        case .strokeBegin(let sid2, _, let tool, let color, let w, let page, let start):
            type = "stroke.begin"
            d = ["strokeId": sid2, "tool": tool.rawValue, "color": color, "width": w,
                 "page": page, "start": [start.x, start.y]]
        case .strokePoints(let sid2, let delta, let interrupted):
            type = "stroke.points"
            d = ["strokeId": sid2, "delta": delta.map { [$0.x, $0.y] }, "interrupted": interrupted]
        case .strokeEnd(let sid2):
            type = "stroke.end"; d = ["strokeId": sid2]
        case .textSet(let t):
            type = "text.set"
            d = ["text": ["id": t.id, "authorId": "", "content": t.content, "x": t.x, "y": t.y,
                          "color": t.color, "size": t.size]]
        case .erase(let id): type = "erase"; d = ["objectId": id]
        case .pageOp(let op, let idx):
            type = "page." + (op == .add ? "add" : op == .goto ? "goto" : "delete"); d = ["index": idx]
        case .undo: type = "undo"; d = ["dir": "undo"]
        case .snapshot: return nil
        }
        return json(["v": 1, "ch": "doc", "type": type, "sid": sid, "ts": ms(),
                     "c": clientId, "clientMsgId": clientMsgId, "d": d])
    }

    static func encodeControl(_ c: ControlEvent, sid: String, clientId: String,
                              clientMsgId: String) -> String? {
        var type = "", d: [String: Any] = [:]
        switch c {
        case .pencilTake(let u): type = "pencil.take"; d = ["userId": u]
        case .pencilRelease(let u): type = "pencil.release"; d = ["userId": u]
        case .pencilRenew(let u): type = "pencil.renew"; d = ["userId": u]
        case .pencilGrant(_, let t): type = "pencil.grant"; d = ["targetUserId": t]
        case .pencilRevoke(_, let t): type = "pencil.revoke"; d = ["targetUserId": t]
        case .sessionEnd(let u): type = "session.end"; d = ["userId": u]
        case .join, .leave: return nil
        case .resume(let last): type = "session.resume"; d = ["lastAckedSeq": last]
        }
        return json(["v": 1, "ch": "control", "type": type, "sid": sid, "ts": ms(),
                     "c": clientId, "clientMsgId": clientMsgId, "d": d])
    }

    static func encodeEphemeral(_ e: EphemeralEvent, sid: String, clientId: String) -> String? {
        switch e {
        case .presence(let p):
            return json(["v": 1, "ch": "ephemeral", "type": "presence.update", "sid": sid,
                         "ts": ms(), "c": clientId,
                         "d": ["userId": p.userId, "micOn": p.micOn, "camOn": p.camOn,
                               "handRaised": p.handRaised, "inCall": p.inCall]])
        case .cursorMove(let u, let pt, let t):
            return json(["v": 1, "ch": "ephemeral", "type": "cursor.move", "sid": sid,
                         "ts": ms(), "c": clientId, "d": ["userId": u, "point": [pt.x, pt.y], "t": t]])
        case .reaction(let u, let emoji):
            return json(["v": 1, "ch": "ephemeral", "type": "reaction.add", "sid": sid,
                         "ts": ms(), "c": clientId, "d": ["userId": u, "emoji": emoji]])
        case .reconnecting: return nil
        }
    }

    // MARK: servidor → cliente
    static func decode(_ obj: [String: Any]) -> ServerEvent? {
        guard let type = obj["type"] as? String, let ch = obj["ch"] as? String else { return nil }
        let d = obj["d"] as? [String: Any] ?? [:]
        let author = obj["c"] as? String ?? "server"
        let seq = (obj["seq"] as? Int).map(Int64.init) ?? (obj["seq"] as? Double).map { Int64($0) } ?? 0

        switch (ch, type) {
        case ("doc", "snapshot"):
            guard let pagesRaw = d["pages"] as? [[String: Any]] else { return nil }
            let pages = pagesRaw.compactMap { pd -> ScenePage? in
                guard let idx = pd["index"] as? Int else { return nil }
                let objs = (pd["objects"] as? [[String: Any]] ?? []).compactMap(mapObject)
                return ScenePage(index: idx, objects: objs)
            }
            return .doc(seq: seq, .snapshot(BoardScene(sceneBaseSeq: (d["sceneBaseSeq"] as? Int).map(Int64.init) ?? seq,
                                                       current: d["current"] as? Int ?? 1, pages: pages)),
                        authorId: "server")
        case ("doc", "stroke.begin"):
            guard let sid = d["strokeId"] as? String, let toolS = d["tool"] as? String,
                  let tool = ToolType(rawValue: toolS), let color = d["color"] as? String,
                  let w = d["width"] as? Double, let start = d["start"] as? [Int] else { return nil }
            return .doc(seq: seq, .strokeBegin(strokeId: sid, authorId: author, tool: tool, color: color,
                                               width: w, page: d["page"] as? Int ?? 1,
                                               start: WorldPoint(Int32(start[0]), Int32(start[1]))), authorId: author)
        case ("doc", "stroke.points"):
            guard let sid = d["strokeId"] as? String, let arr = d["delta"] as? [[Int]] else { return nil }
            return .doc(seq: seq, .strokePoints(strokeId: sid,
                                                delta: arr.map { WorldPoint(Int32($0[0]), Int32($0[1])) },
                                                interrupted: d["interrupted"] as? Bool ?? false), authorId: author)
        case ("doc", "stroke.end"):
            guard let sid = d["strokeId"] as? String else { return nil }
            return .doc(seq: seq, .strokeEnd(strokeId: sid), authorId: author)
        case ("doc", "text.set"):
            guard let t = d["text"] as? [String: Any], let id = t["id"] as? String,
                  let content = t["content"] as? String, let x = t["x"] as? Int,
                  let y = t["y"] as? Int, let color = t["color"] as? String,
                  let size = t["size"] as? Double else { return nil }
            return .doc(seq: seq, .textSet(TextObject(id: id, authorId: author, content: content,
                                                      x: Int32(x), y: Int32(y), color: color, size: size)),
                        authorId: author)
        case ("doc", "erase"):
            guard let oid = d["objectId"] as? String else { return nil }
            return .doc(seq: seq, .erase(objectId: oid), authorId: author)
        case ("doc", "ack"):
            guard let acked = d["ackedSeq"] as? Int else { return nil }
            return .ack(ackedSeq: Int64(acked), ackedClientMsgIds: d["ackedClientMsgIds"] as? [String] ?? [])
        case ("doc", "op.rejected"):
            let code = (d["code"] as? String) == "NOT_PENCIL_HOLDER" ? AppError.Kind.notPencilHolder : .generic
            return .opRejected(code: code, targetClientMsgId: d["targetClientMsgId"] as? String ?? "")
        case ("doc", _): break // page.*/undo: eco opcional; la escena llega vía snapshot/ops
        case ("control", let t) where t.hasPrefix("pencil."):
            if let p = d["pencil"] as? [String: Any] {
                return .pencil(PencilState(holderId: p["holderId"] as? String,
                                           leaseExpiresAt: (p["leaseExpiresAt"] as? Int).map(Int64.init),
                                           leaseEpoch: p["leaseEpoch"] as? Int ?? 0),
                               note: d["note"] as? String ?? (t == "pencil.denied" ? "ocupado" : nil))
            }
            return nil
        case ("control", "session.resumed"):
            return .resumeAck(baseSeq: (d["baseSeq"] as? Int).map(Int64.init) ?? seq)
        case ("control", "session.status"):
            let s = d["status"] as? String ?? "live"
            return .sessionStatus(s == "ended" ? .ended : (s == "paused" ? .paused : .live))
        case ("ephemeral", "presence.update"):
            guard let uid = d["userId"] as? String else { return nil }
            return .ephemeral(.presence(ParticipantPresence(userId: uid, micOn: d["micOn"] as? Bool ?? false,
                                                            camOn: d["camOn"] as? Bool ?? false,
                                                            handRaised: d["handRaised"] as? Bool ?? false,
                                                            inCall: d["inCall"] as? Bool ?? true)))
        case ("ephemeral", "presence.reconnecting"):
            return .ephemeral(.reconnecting(userId: d["userId"] as? String ?? "",
                                            sinceMs: (d["sinceMs"] as? Int).map(Int64.init)))
        case ("ephemeral", "cursor.move"):
            guard let uid = d["userId"] as? String, let pt = d["point"] as? [Int] else { return nil }
            return .ephemeral(.cursorMove(userId: uid, point: WorldPoint(Int32(pt[0]), Int32(pt[1])),
                                          tMs: (d["t"] as? Int).map(Int64.init) ?? ms()))
        default: return nil
        }
        return nil
    }

    private static func mapObject(_ o: [String: Any]) -> SceneObject? {
        switch o["type"] as? String {
        case "stroke":
            guard let id = o["id"] as? String, let toolS = o["tool"] as? String,
                  let tool = ToolType(rawValue: toolS), let color = o["color"] as? String,
                  let w = o["width"] as? Double, let pts = o["points"] as? [[Int]] else { return nil }
            return .stroke(InkStroke(id: id, authorId: o["authorId"] as? String ?? "", tool: tool,
                                     colorARGB: color, width: w,
                                     points: pts.map { WorldPoint(Int32($0[0]), Int32($0[1])) }))
        case "text":
            guard let id = o["id"] as? String, let content = o["content"] as? String,
                  let x = o["x"] as? Int, let y = o["y"] as? Int,
                  let color = o["color"] as? String, let size = o["size"] as? Double else { return nil }
            return .text(TextObject(id: id, authorId: o["authorId"] as? String ?? "", content: content,
                                    x: Int32(x), y: Int32(y), color: color, size: size))
        default: return nil
        }
    }

    private static func ms() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
    private static func json(_ o: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: o) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
