import Foundation
import Domain
import CoreKit

struct InnovacionStroke: Codable, Equatable {
    struct Point: Codable, Equatable { let x: Double, y: Double }
    let id: String, authorId: String, tool: String, color: String
    let width: Double
    var points: [Point]
    var text: String? = nil
    var fill: Bool? = nil
    func domain() throws -> InkStroke {
        let mapped: ToolType
        switch tool { case "pen": mapped = .pen; case "eraser": mapped = .eraser
        case "text": mapped = .text
        case "line": mapped = .line; case "rectangle": mapped = .rect; case "ellipse": mapped = .circle
        default: throw AppError(.generic, message: "Herramienta no compatible") }
        guard width.isFinite, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) < 10000 && abs($0.y) < 10000 }) else {
            throw AppError(.generic, message: "Coordenadas no válidas")
        }
        return InkStroke(id: id, authorId: authorId, tool: mapped, colorARGB: tool == "eraser" ? "#FFFFFFFF" : "#FF" + color.dropFirst().uppercased(),
            width: width * 1.28, points: points.map { WorldPoint(Int32(($0.x * 1.28).rounded()), Int32(($0.y * 1.28).rounded())) }, fill: fill)
    }
    func object() throws -> SceneObject {
        if tool == "text" {
            guard let first = points.first, let text else { throw AppError(.generic, message: "Texto inválido") }
            return .text(TextObject(id:id,authorId:authorId,content:text,
                x:Int32((first.x*1.28).rounded()),y:Int32((first.y*1.28).rounded()),
                color:"#FF"+color.dropFirst().uppercased(),size:max(12,width*2)*1.28))
        }
        return .stroke(try domain())
    }

}

/// Un socket por aula; previews por WS y trazos completos por HTTP idempotente con ACK.
public actor InnovacionChannel: RealtimeChannel {
    public let me: User
    public let sessionId: String
    private let classroomID: String
    private let api: InnovacionAPI
    private let origin: String?
    private let stream: AsyncStream<ServerEvent>
    private let out: AsyncStream<ServerEvent>.Continuation
    private let session: URLSession
    private var task: Task<Void, Never>?
    private var renew: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var connected = false
    private var strokes: [String: InnovacionStroke] = [:]
    private var completed = Set<String>()
    private var local: [String: InnovacionStroke] = [:]
    private var pencil = PencilState()
    private var boardOpen = true
    private var lastActivity = Date.distantPast
    private var users: [String: User] = [:]
    private var redo: [InnovacionStroke] = []
    private var history: [String] = []
    public private(set) var pencilRequested = false
    private var currentPageID = "p1"
    private var pageGeneration = 0
    public private(set) var activePageTitle = "Página 1"
    public private(set) var canModerateBoard = false
    public init(me: User, sessionId: String, classroomID: String, api: InnovacionAPI, origin: String? = nil) {
        self.me = me; self.sessionId = sessionId; self.classroomID = classroomID; self.api = api; self.origin = origin
        users[me.id] = me
        let pair = AsyncStream<ServerEvent>.makeStream(); stream = pair.stream; out = pair.continuation
        let config = URLSessionConfiguration.ephemeral; config.httpShouldSetCookies = false
        session = URLSession(configuration: config)
    }
    nonisolated public func events() -> AsyncStream<ServerEvent> { stream }
    public func knownUsers() -> [User] { Array(users.values) }
    public func open() {
        guard task == nil else { return }
        task = Task { [weak self] in await self?.receiveLoop() }
        renew = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(20)) } catch { break }
                await self?.renewIfActive()
            }
        }
    }
    private func renewIfActive() async {
        guard connected, pencil.holderId == me.id, Date().timeIntervalSince(lastActivity) < 30 else { return }
        _ = try? await pencilAction("renew")
    }
    private func receiveLoop() async {
        var attempt = 0
        while !Task.isCancelled {
            do {
                out.yield(.phase(.connecting))
                _ = try await api.request("api/classrooms/\(classroomID)/join", method: "POST", body: [:])
                let ws = session.webSocketTask(with: try await api.socketRequest(classroomID: classroomID, origin: origin))
                ws.maximumMessageSize = 32 * 1024 * 1024; socket = ws; ws.resume()
                while !Task.isCancelled {
                    let message = try await ws.receive()
                    let data: Data
                    switch message { case .data(let d): data = d; case .string(let s): data = Data(s.utf8); @unknown default: continue }
                    try consume(data); attempt = 0
                }
            } catch {
                connected = false
                if Task.isCancelled { break }
                let status = (socket?.response as? HTTPURLResponse)?.statusCode
                socket?.cancel(with: .goingAway, reason: nil)
                if let status, [401, 403, 404, 409].contains(status) {
                    out.yield(.phase(.expelled(reason: "No se pudo acceder al aula (HTTP \(status))"))); break
                }
                attempt += 1
                let delay = min(30000, 1000 * (1 << min(attempt - 1, 5)))
                out.yield(.phase(.reconnecting(attempt: attempt, msRemaining: Int64(delay))))
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { break }
            }
        }
    }
    private func emitPencil(note: String? = nil) { out.yield(.pencil(boardOpen || me.role == .teacher ? pencil : PencilState(), note: note)) }
    private func readPencil(_ value: [String: Any]) {
        pencil = PencilState(holderId: value["holderId"] as? String,
            leaseExpiresAt: (value["expiresAt"] as? NSNumber)?.int64Value)
        if pencil.holderId == me.id { pencilRequested = false }
        emitPencil()
    }
    private func publishCommitted(_ s: InnovacionStroke, seq: Int64 = 0) throws {
        if completed.contains(s.id), strokes[s.id] == s { return }
        strokes[s.id] = s; completed.insert(s.id)
        out.yield(.objectUpsert(try s.object()))
    }

    private func presence(_ p: [String: Any], left: Bool = false) {
        guard let id = p["id"] as? String else { return }
        if let name = p["name"] as? String {
            users[id] = User(id: id, name: name, role: p["role"] as? String == "profesor" ? .teacher : .student,
                email: "", avatar: name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined(), colorARGB: "#FF2563EB")
        }
        out.yield(.ephemeral(.presence(ParticipantPresence(userId: id, micOn: p["micOn"] as? Bool ?? false,
            camOn: p["camOn"] as? Bool ?? false, handRaised: p["handRaised"] as? Bool ?? false, inCall: !left))))
    }
    func consume(_ data: Data) throws {
        guard let e = try JSONSerialization.jsonObject(with: data) as? [String: Any], let type = e["type"] as? String else { return }
        let b = e["data"] as? [String: Any] ?? [:]
        func stroke(_ value: Any?) throws -> InnovacionStroke {
            try JSONDecoder().decode(InnovacionStroke.self, from: JSONSerialization.data(withJSONObject: value ?? [:]))
        }
        if type.hasPrefix("whiteboard.stroke.") || type == "whiteboard.cleared",
           let page = b["pageId"] as? String, page != currentPageID { return }
        switch type {
        case "whiteboard.state", "whiteboard.page.added", "whiteboard.page.switched", "whiteboard.page.removed":
            currentPageID = b["currentPageId"] as? String ?? currentPageID
            pageGeneration += 1
            let pages = b["pages"] as? [[String:Any]] ?? []
            activePageTitle = pages.first { $0["id"] as? String == currentPageID }?["title"] as? String ?? "Página 1"
            if let teacher = b["teacherId"] as? String { canModerateBoard = me.role == .admin || teacher == me.id }
            let all = try (b["strokes"] as? [Any] ?? []).map { try stroke($0) }
            strokes = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) }); completed = Set(strokes.keys); local = [:]
            history = all.filter { $0.authorId == me.id }.map(\.id); redo = []
            out.yield(.doc(seq: 0, .snapshot(BoardScene(sceneBaseSeq: 0, current: 1,
                pages: [ScenePage(index: 1, objects: try all.map { try $0.object() })])), authorId: "server"))
            if let p = b["pencil"] as? [String: Any] { readPencil(p) } else { emitPencil() }
            connected = true; out.yield(.phase(.connected))
        case "pencil.changed", "pencil.renewed": readPencil(b)
        case "pencil.queue.changed":
            pencilRequested = (b["queue"] as? [[String:Any]] ?? []).contains { $0["userId"] as? String == me.id }
            emitPencil()
        case "whiteboard.stroke.restored", "whiteboard.stroke.moved": try publishCommitted(stroke(b["stroke"]), seq: (b["seq"] as? NSNumber)?.int64Value ?? 0)
        case "whiteboard.stroke.started":
            let s = try stroke(b["stroke"]); guard !completed.contains(s.id), local[s.id] == nil else { return }
            strokes[s.id] = s
            if s.tool == "text" { out.yield(.objectUpsert(try s.object())); return }
            let d = try s.domain(); guard let first = d.points.first else { return }
            out.yield(.doc(seq: 0, .strokeBegin(strokeId: s.id, authorId: s.authorId, tool: d.tool, color: d.colorARGB, width: d.width, page: 1, start: first), authorId: s.authorId))
        case "whiteboard.stroke.appended":
            guard let id = b["strokeId"] as? String, var s = strokes[id], !completed.contains(id), local[id] == nil else { return }
            let p = try JSONDecoder().decode([InnovacionStroke.Point].self, from: JSONSerialization.data(withJSONObject: b["points"] ?? []))
            s.points.append(contentsOf: p); strokes[id] = s
            let d = try s.domain(); out.yield(.doc(seq: 0, .strokePoints(strokeId: id, delta: Array(d.points.suffix(p.count)), interrupted: false), authorId: s.authorId))
        case "whiteboard.stroke.ended":
            guard let id = b["strokeId"] as? String, let s = strokes[id], !completed.contains(id) else { return }
            try publishCommitted(s)
        case "whiteboard.stroke.removed":
            guard let id = b["strokeId"] as? String else { return }
            strokes.removeValue(forKey: id); completed.remove(id)
            out.yield(.doc(seq: 0, .erase(objectId: id), authorId: e["senderId"] as? String ?? "server"))
        case "whiteboard.cleared":
            pageGeneration += 1; history = []; redo = []
            strokes = [:]; completed = []; local = [:]
            out.yield(.doc(seq: 0, .snapshot(BoardScene(sceneBaseSeq: 0, current: 1, pages: [ScenePage(index: 1, objects: [])])), authorId: "server"))
        case "participants.snapshot": for p in b["participants"] as? [[String: Any]] ?? [] { presence(p) }
        case "participant.joined", "participant.updated": if let p = b["participant"] as? [String: Any] { presence(p) }
        case "participant.left": presence(["id": b["userId"] ?? ""], left: true)
        case "moderation.state": boardOpen = b["whiteboardOpen"] as? Bool ?? true; emitPencil()
        case "moderation.kicked" where b["userId"] as? String == me.id:
            connected = false; task?.cancel(); socket?.cancel(with: .goingAway, reason: nil)
            out.yield(.phase(.expelled(reason: "El docente te retiró de la clase")))
        case "class.closed": connected = false; task?.cancel(); socket?.cancel(with: .goingAway, reason: nil); out.yield(.sessionStatus(.ended))
        default: break
        }
    }
    private func frame(_ type: String, _ data: [String: Any]) async throws {
        guard connected, let socket else { throw AppError(.netOffline, message: "Reconecta antes de dibujar") }
        var payload = data
        if type.hasPrefix("whiteboard.") { payload["pageId"] = currentPageID }
        try await socket.send(.data(JSONSerialization.data(withJSONObject: ["type": type, "data": payload])))
    }
    private func wire(_ s: InnovacionStroke) throws -> [String: Any] {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as! [String: Any]
    }
    private func apply(_ body: [String: Any], clientMsgId: String) async throws {
        var response: Data?
        var body = body; body["pageId"] = currentPageID
        let generation = pageGeneration
        for attempt in 0..<2 {
            do { response = try await api.request("api/classrooms/\(classroomID)/whiteboard/op", method: "POST", body: body); break }
            catch let error as AppError { throw error }
            catch { if attempt == 1 { throw error }; try await Task.sleep(for: .milliseconds(250)) }
        }
        guard generation == pageGeneration else { throw AppError(.generic,message:"La página cambió; vuelve a dibujar") }
        let root = try JSONSerialization.jsonObject(with: response!) as! [String: Any]
        let ack = root["data"] as! [String: Any]
        guard ack["clientMsgId"] as? String == clientMsgId, let seq = (ack["seq"] as? NSNumber)?.int64Value else { throw AppError(.generic, message: "Confirmación inválida") }
        if let s = ack["stroke"] { try publishCommitted(JSONDecoder().decode(InnovacionStroke.self, from: JSONSerialization.data(withJSONObject: s)), seq: seq) }
        else if let id = ack["strokeId"] as? String { strokes.removeValue(forKey: id); completed.remove(id); out.yield(.doc(seq: seq, .erase(objectId: id), authorId: me.id)) }
        out.yield(.ack(ackedSeq: seq, ackedClientMsgIds: [clientMsgId]))
    }
    public func send(doc: DocEvent, clientMsgId: String) async throws {
        do {
            guard connected else { throw AppError(.netOffline, message: "Sin conexión: este modo requiere el servidor") }
            lastActivity = Date()
            switch doc {
            case .strokeBegin(let id, _, let tool, let color, let width, let page, let point):
                guard page == 1, [ToolType.pen, .line, .rect, .circle].contains(tool) else { throw AppError(.generic, message: "Herramienta no disponible en este backend") }
                let rgb = "#" + color.suffix(6).lowercased()
                let palette = ["#0f172a", "#2563eb", "#dc2626", "#16a34a", "#f59e0b"]
                let w = [2.0, 4, 8].min { abs($0 - width/1.28) < abs($1 - width/1.28) }!
                let s = InnovacionStroke(id: id, authorId: me.id, tool: tool == .rect ? "rectangle" : tool == .circle ? "ellipse" : tool.rawValue,
                    color: palette.contains(rgb) ? rgb : "#0f172a", width: w, points: [.init(x: Double(point.x)/1.28, y: Double(point.y)/1.28)])
                local[id] = s; try await frame("whiteboard.stroke.started", ["stroke": wire(s)])
            case .strokePoints(let id, let points, _):
                guard var s = local[id] else { throw AppError(.generic, message: "Trazo no iniciado") }
                let p = points.map { InnovacionStroke.Point(x: Double($0.x)/1.28, y: Double($0.y)/1.28) }
                if ["line", "rectangle", "ellipse"].contains(s.tool) { if let first = s.points.first, let last = p.last { s.points = [first,last] } }
                else { guard s.points.count + p.count <= 5000 else { throw AppError(.generic, message: "Trazo demasiado largo") }; s.points.append(contentsOf: p) }
                local[id] = s
                for start in stride(from: 0, to: p.count, by: 500) {
                    try await frame("whiteboard.stroke.appended", ["strokeId": id, "points": p[start..<min(start+500,p.count)].map { ["x": $0.x, "y": $0.y] }])
                }
            case .strokeEnd(let id):
                guard let s = local[id] else { throw AppError(.generic, message: "Trazo no iniciado") }
                try await apply(["operation":"commit", "clientMsgId":clientMsgId, "stroke":wire(s)], clientMsgId: clientMsgId)
                local.removeValue(forKey: id); history.append(id); redo = []
            case .erase(let id):
                guard let s = strokes[id], s.authorId == me.id else { throw AppError(.generic, message: "Solo puedes borrar tus trazos") }
                try await apply(["operation":"remove", "clientMsgId":clientMsgId, "strokeId":id], clientMsgId: clientMsgId)
            case .undo(let direction, _):
                if direction == .undo, let id = history.last(where: { completed.contains($0) }), let s = strokes[id] {
                    try await apply(["operation":"remove", "clientMsgId":clientMsgId, "strokeId":id], clientMsgId: clientMsgId); redo.append(s)
                } else if direction == .redo, let s = redo.last {
                    try await apply(["operation":"restore", "clientMsgId":clientMsgId, "stroke":wire(s)], clientMsgId: clientMsgId); redo.removeLast()
                }
            default: throw AppError(.generic, message: "Este backend usa un solo lienzo sin texto ni páginas")
            }
        } catch { out.yield(.opRejected(code: (error as? AppError)?.kind ?? .generic, targetClientMsgId: clientMsgId)); throw error }
    }
    public func send(ephemeral: EphemeralEvent) async {
        if case .presence(let p) = ephemeral { try? await frame("participant.update", ["handRaised":p.handRaised]) }
    }
    @discardableResult private func pencilAction(_ action: String, body: [String: Any] = [:]) async throws -> Data {
        let d = try await api.request("api/classrooms/\(classroomID)/pencil/\(action)", method: "POST", body: body)
        if let root = try JSONSerialization.jsonObject(with: d) as? [String: Any], let data = root["data"] as? [String: Any], let p = data["pencil"] as? [String: Any] { readPencil(p) }
        return d
    }
    public func send(control: ControlEvent) async throws {
        switch control {
        case .leave: await simulateLinkDrop(); _ = try? await api.request("api/classrooms/\(classroomID)/leave", method: "POST", body: [:])
        case .join: open()
        case .resume: break
        case .pencilTake:
            if me.role == .student {
                try await pencilAction("request"); pencilRequested = true
                emitPencil(note:"Solicitud de lápiz enviada al docente")
            } else { lastActivity = Date(); try await pencilAction("take") }
        case .pencilRelease: try await pencilAction("release")
        case .pencilRenew: await renewIfActive()
        case .pencilGrant(_, let id): try await pencilAction("grant", body: ["userId": id])
        case .pencilRevoke: try await pencilAction("revoke")
        case .sessionEnd:
            let raw = try await api.request("api/classrooms/\(classroomID)/info")
            let root = try JSONSerialization.jsonObject(with: raw) as! [String: Any]
            let room = (root["data"] as? [String: Any])?["classroom"] as? [String: Any]
            guard let id = (room?["liveSession"] as? [String: Any])?["classId"] as? String else { return }
            _ = try await api.request("api/classes/\(id)/close", method: "POST", body: [:])
        }
    }
    public func simulateLinkDrop() async {
        connected = false; task?.cancel(); task = nil; renew?.cancel(); renew = nil
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        out.yield(.phase(.offlineLocal))
    }
    public func simulateLinkRestore() async { open() }
}

/// Hit test sobre segmentos: RDP puede dejar solo los extremos de una línea larga.
public enum InnovacionStrokeHit {
    public static func contains(_ stroke: InkStroke, point: WorldPoint, tolerance: Double = 40) -> Bool {
        var points = stroke.points.map { (Double($0.x),Double($0.y)) }
        guard let first = points.first, let last = points.last else { return false }
        if stroke.tool == .rect {
            points = [first,(last.0,first.1),last,(first.0,last.1),first]
        } else if stroke.tool == .circle {
            let cx = (first.0+last.0)/2, cy = (first.1+last.1)/2
            let rx = abs(last.0-first.0)/2, ry = abs(last.1-first.1)/2
            points = (0...64).map { i in
                let angle = Double(i)*Double.pi/32
                return (cx+rx*cos(angle),cy+ry*sin(angle))
            }
        }
        let x = Double(point.x), y = Double(point.y), radius = tolerance+stroke.width/2
        if points.count == 1 { return hypot(x-first.0,y-first.1) <= radius }
        return zip(points,points.dropFirst()).contains { a,b in
            let dx = b.0-a.0, dy = b.1-a.1, length = dx*dx+dy*dy
            let t = length == 0 ? 0 : max(0,min(1,((x-a.0)*dx+(y-a.1)*dy)/length))
            return hypot(x-a.0-t*dx,y-a.1-t*dy) <= radius
        }
    }
}
