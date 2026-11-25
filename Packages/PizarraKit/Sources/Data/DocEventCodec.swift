import Foundation
import Domain

/// Codifica/decodifica DocEvent ↔ JSON con EXACTAMENTE la forma del codec Android
/// ({"t":"begin",...}) → las grabaciones exportadas por cualquier plataforma son
/// fixtures replayables por las demás (paridad F3 DoD).
public enum DocEventCodec {

    public static func encode(_ e: DocEvent) -> [String: Any] {
        switch e {
        case .strokeBegin(let sid, let a, let tool, let color, let width, let page, let start):
            return ["t": "begin", "sid": sid, "a": a, "tool": tool.rawValue,
                    "color": color, "w": width, "page": page,
                    "x": Int(start.x), "y": Int(start.y)]
        case .strokePoints(let sid, let delta, let interrupted):
            return ["t": "points", "sid": sid, "interrupted": interrupted,
                    "delta": delta.map { [$0.x, $0.y] }]
        case .strokeEnd(let sid):
            return ["t": "end", "sid": sid]
        case .textSet(let t):
            return ["t": "text", "id": t.id, "a": t.authorId, "content": t.content,
                    "x": Int(t.x), "y": Int(t.y), "color": t.color, "size": t.size]
        case .erase(let id):
            return ["t": "erase", "id": id]
        case .pageOp(let op, let idx):
            return ["t": "page", "op": op.rawValue.uppercased(), "index": idx]
        case .undo(let dir, let target):
            return ["t": "undo", "dir": dir.rawValue.uppercased(), "target": target]
        case .snapshot:
            return ["t": "snapshot"]
        }
    }

    public static func decode(_ o: [String: Any]) -> DocEvent? {
        switch o["t"] as? String {
        case "begin":
            guard let sid = o["sid"] as? String, let a = o["a"] as? String,
                  let toolS = o["tool"] as? String, let tool = ToolType(rawValue: toolS),
                  let color = o["color"] as? String, let w = o["w"] as? Double,
                  let page = o["page"] as? Int,
                  let x = o["x"] as? Int, let y = o["y"] as? Int else { return nil }
            return .strokeBegin(strokeId: sid, authorId: a, tool: tool, color: color,
                                width: w, page: page, start: WorldPoint(Int32(x), Int32(y)))
        case "points":
            guard let sid = o["sid"] as? String, let arr = o["delta"] as? [[Int]] else { return nil }
            return .strokePoints(strokeId: sid, delta: arr.map { WorldPoint(Int32($0[0]), Int32($0[1])) },
                                 interrupted: (o["interrupted"] as? Bool) ?? false)
        case "end":
            guard let sid = o["sid"] as? String else { return nil }
            return .strokeEnd(strokeId: sid)
        case "text":
            guard let id = o["id"] as? String, let a = o["a"] as? String,
                  let content = o["content"] as? String, let x = o["x"] as? Int,
                  let y = o["y"] as? Int, let color = o["color"] as? String,
                  let size = o["size"] as? Double else { return nil }
            return .textSet(TextObject(id: id, authorId: a, content: content,
                                       x: Int32(x), y: Int32(y), color: color, size: size))
        case "erase":
            guard let id = o["id"] as? String else { return nil }
            return .erase(objectId: id)
        case "page":
            guard let opS = o["op"] as? String, let op = DocEvent.PageOpKind(rawValue: opS.lowercased()),
                  let idx = o["index"] as? Int else { return nil }
            return .pageOp(op: op, index: idx)
        case "undo":
            guard let dirS = o["dir"] as? String,
                  let dir = DocEvent.UndoKind(rawValue: dirS.lowercased()) else { return nil }
            return .undo(dir: dir, targetClientMsgId: (o["target"] as? String) ?? "")
        default:
            return nil
        }
    }

    // MARK: JSON line helpers (cola offline y export)

    public static func encodeString(_ e: DocEvent) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: encode(e), options: [.fragmentsAllowed]) else {
            return "{}"
        }
        return String(data: data, encoding: .utf8) ?? "{}"
    }

    public static func decodeString(_ s: String) -> DocEvent? {
        guard let data = s.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return decode(obj)
    }
}
