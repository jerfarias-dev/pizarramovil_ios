import Foundation
import Domain
import CoreKit

struct InnovacionStroke: Decodable {
    struct Point: Decodable { let x: Double, y: Double }
    let id: String, authorId: String, tool: String, color: String
    let width: Double
    var points: [Point]
    func domain() throws -> InkStroke {
        let mapped: ToolType
        switch tool { case "pen": mapped = .pen; case "eraser": mapped = .eraser
        case "line": mapped = .line; case "rectangle": mapped = .rect; case "ellipse": mapped = .circle
        default: throw AppError(.generic, message: "Herramienta no compatible") }
        guard width.isFinite, points.allSatisfy({ $0.x.isFinite && $0.y.isFinite && abs($0.x) < 10000 && abs($0.y) < 10000 }) else {
            throw AppError(.generic, message: "Coordenadas no válidas")
        }
        return InkStroke(id: id, authorId: authorId, tool: mapped, colorARGB: "#FF" + color.dropFirst().uppercased(),
            width: width * 1.28, points: points.map { WorldPoint(Int32(($0.x * 1.28).rounded()), Int32(($0.y * 1.28).rounded())) })
    }
}

/// Consulta experimental: no crea ACKs ni secuencias del servidor que este protocolo no proporciona.
public actor InnovacionObserverChannel: RealtimeChannel {
    public let me: User
    public let sessionId: String
    private let classroomID: String
    private let api: InnovacionAPI
    private let origin: String?
    private let stream: AsyncStream<ServerEvent>
    private let out: AsyncStream<ServerEvent>.Continuation
    private let session: URLSession
    private var task: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var strokes: [InnovacionStroke] = []
    public init(me: User, sessionId: String, classroomID: String, api: InnovacionAPI, origin: String? = nil) {
        self.me = me; self.sessionId = sessionId; self.classroomID = classroomID; self.api = api; self.origin = origin
        let pair = AsyncStream<ServerEvent>.makeStream()
        stream = pair.stream; out = pair.continuation
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        session = URLSession(configuration: config)
    }
    nonisolated public func events() -> AsyncStream<ServerEvent> { stream }
    public func open() {
        guard task == nil else { return }
        task = Task { [weak self] in await self?.receiveLoop() }
    }
    private func receiveLoop() async {
        var attempt = 0
        while !Task.isCancelled {
            do {
                out.yield(.phase(.connecting))
                let request = try await api.socketRequest(classroomID: classroomID, origin: origin)
                let ws = session.webSocketTask(with: request)
                socket = ws; ws.resume()
                while !Task.isCancelled {
                    let message = try await ws.receive()
                    let data: Data
                    switch message { case .data(let d): data = d; case .string(let s): data = Data(s.utf8); @unknown default: continue }
                    try consume(data)
                    attempt = 0
                }
            } catch {
                if Task.isCancelled { break }
                let status = (socket?.response as? HTTPURLResponse)?.statusCode
                socket?.cancel(with: .goingAway, reason: nil)
                if let status, [401, 403, 404, 409].contains(status) {
                    out.yield(.phase(.expelled(reason: "No se pudo acceder al aula (HTTP \(status)); revisa sesión, permisos y Origin")))
                    break
                }
                attempt += 1
                let delay = min(8000, 500 * (1 << min(attempt - 1, 4)))
                out.yield(.phase(.reconnecting(attempt: attempt, msRemaining: Int64(delay))))
                do { try await Task.sleep(for: .milliseconds(delay)) } catch { break }
            }
        }
    }
    func consume(_ data: Data) throws {
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any], let type = envelope["type"] as? String else { return }
        let body = envelope["data"] as? [String: Any] ?? [:]
        func stroke(_ value: Any?) throws -> InnovacionStroke {
            try JSONDecoder().decode(InnovacionStroke.self, from: JSONSerialization.data(withJSONObject: value ?? [:]))
        }
        switch type {
        case "whiteboard.state":
            strokes = try (body["strokes"] as? [Any] ?? []).map { try stroke($0) }
            out.yield(.pencil(PencilState(), note: "Integración Innovación: solo lectura; turnos y edición pendientes en el servidor"))
            out.yield(.phase(.connected))
        case "whiteboard.stroke.started", "whiteboard.stroke.restored":
            let s = try stroke(body["stroke"])
            strokes.removeAll { $0.id == s.id }; strokes.append(s)
        case "whiteboard.stroke.appended":
            guard let id = body["strokeId"] as? String, let i = strokes.firstIndex(where: { $0.id == id }) else { return }
            let points = try JSONDecoder().decode([InnovacionStroke.Point].self,
                from: JSONSerialization.data(withJSONObject: body["points"] ?? []))
            if ["line", "rectangle", "ellipse"].contains(strokes[i].tool) {
                if let first = strokes[i].points.first, let last = points.last { strokes[i].points = [first, last] }
            } else { strokes[i].points.append(contentsOf: points) }
        case "whiteboard.stroke.removed": strokes.removeAll { $0.id == body["strokeId"] as? String }
        case "whiteboard.cleared": strokes = []
        case "error": throw AppError(.generic, message: body["message"] as? String ?? "Error de integración")
        default: return
        }
        let scene = BoardScene(sceneBaseSeq: 0, current: 1,
            pages: [ScenePage(index: 1, objects: try strokes.map { .stroke(try $0.domain()) })])
        out.yield(.doc(seq: 0, .snapshot(scene), authorId: "server"))
    }
    public func send(doc: DocEvent, clientMsgId: String) async throws {
        out.yield(.opRejected(code: .generic, targetClientMsgId: clientMsgId))
        throw AppError(.generic, message: "Esta integración está en modo solo lectura")
    }
    public func send(ephemeral: EphemeralEvent) async {}
    public func send(control: ControlEvent) async throws {
        switch control {
        case .leave:
            await simulateLinkDrop()
            _ = try? await api.request("api/classrooms/\(classroomID)/leave", method: "POST")
        case .join: open()
        case .resume: break
        default: throw AppError(.generic, message: "El backend todavía no ofrece esta operación; integración en solo lectura")
        }
    }
    public func simulateLinkDrop() async {
        task?.cancel(); task = nil
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        out.yield(.phase(.offlineLocal))
    }
    public func simulateLinkRestore() async { open() }
}
