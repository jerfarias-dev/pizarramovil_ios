import Foundation
import Domain
import CoreKit
import OSLog

/// Transporte MODO LARAVEL 13 (+Reverb). Misma interfaz `RealtimeChannel` que mock/ws → UI intacta.
///  • RECIBE: Reverb por WS (pusher protocol) — server events `op/pencil-state/session-status/…`
///            vía `ReverbWire.decode` (compartido con modo reverb puro).
///  • PUBLICA ops: HTTP `POST /api/board/{sid}/op` con Bearer Sanctum — el servidor VALIDA lápiz,
///            asigna seq, responde ack (purga cola) y broadcastea por cola (cero bloqueo HTTP).
///  • EPHEMERAL: client events por el WS `private-eph.{sid}` (relay Reverb, sin PHP por medio).
///  • RESUME: HTTP diff `GET /api/board/{sid}/events?after=` (más robusto que pusher resume).
public actor LaravelHttpReverbChannel: RealtimeChannel {
    public struct Config: Sendable {
        public let api: URL       // http(s)://host[:port]   (rutas /api/…)
        public let reverbWs: URL  // ws://host:6001/app/KEY
        public let token: String
        public init(api: URL, reverbWs: URL, token: String) {
            self.api = api; self.reverbWs = reverbWs; self.token = token
        }
    }

    public let sessionId: String
    public let me: User
    private let cfg: Config
    private let queue: any OfflineQueue
    private let grace: GraceConfig
    private let machine: ConnectionStateMachine

    private let stream: AsyncStream<ServerEvent>
    private let out: AsyncStream<ServerEvent>.Continuation
    private var task: URLSessionWebSocketTask?
    private var readTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var linkUp = false
    private var socketId = ""
    private var subscribedCount = 0
    private var handshakeDone = false
    private var resumingPending = false
    private var lastSeq: Int64 = 0
    private let clientId: String

    public init(me: User, sessionId: String, config: Config,
                queue: any OfflineQueue, grace: GraceConfig) {
        self.me = me; self.sessionId = sessionId; self.cfg = config
        self.queue = queue; self.grace = grace
        self.clientId = "\(me.id)-lv"
        self.machine = ConnectionStateMachine(grace: grace)
        var captured: AsyncStream<ServerEvent>.Continuation!
        self.stream = AsyncStream(bufferingPolicy: .unbounded) { captured = $0 }
        self.out = captured
    }

    nonisolated public func events() -> AsyncStream<ServerEvent> { stream }

    // MARK: ciclo de vida

    public func open(resuming: Bool = false) {
        task?.cancel(with: .goingAway, reason: nil)
        subscribedCount = 0; socketId = ""; handshakeDone = false
        resumingPending = resuming
        var comps = URLComponents(url: cfg.reverbWs, resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "protocol", value: "7"),
                            URLQueryItem(name: "client", value: "ios-laravel"),
                            URLQueryItem(name: "version", value: "1.0")]
        let t = URLSession.shared.webSocketTask(with: comps.url ?? cfg.reverbWs)
        task = t; t.resume(); linkUp = true
        readTask?.cancel()
        readTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let msg = try await t.receive()
                    if case .string(let s) = msg { await self?.handleFrame(s) }
                } catch {
                    await self?.linkDied()
                    return
                }
            }
        }
    }

    private func handleFrame(_ raw: String) async {
        guard let obj = ReverbWire.dict(raw), let event = obj["event"] as? String else { return }
        let dataStr = obj["data"] as? String
        switch event {
        case "pusher:connection_established":
            guard let d = dataStr.flatMap({ ReverbWire.dict($0) }) else { return }
            socketId = d["socket_id"] as? String ?? ""
            startPing(everySeconds: (d["activity_interval"] as? Int) ?? 30)
            let names = ReverbWire.channelNames(sid: sessionId)
            for chn in [names.board, names.ctl, names.eph] { await subscribe(chn) }
        case "pusher_internal:subscription_succeeded":
            subscribedCount += 1
            if subscribedCount >= 3 { await completeHandshake() }
        default:
            if let ev = ReverbWire.decode(event: event, dataRaw: dataStr) { await deliver(ev) }
        }
    }

    private func completeHandshake() async {
        guard !handshakeDone, subscribedCount >= 3, !socketId.isEmpty else { return }
        handshakeDone = true
        let ph = await machine.phase
        let firstConnect: Bool
        switch ph {
        case .reconnecting, .offlineLocal, .syncing: firstConnect = false
        default: firstConnect = true
        }
        if !firstConnect { await runEffects(await machine.handle(.retryResult(success: true))) }
        if resumingPending {
            resumingPending = false
            if let obj = try? await getJSON("api/board/\(sessionId)/events?after=\(lastSeq)"),
               let arr = obj["events"] as? [[String: Any]] {
                for e in arr {
                    if let ev = ReverbWire.mapEventDict(e) { await deliver(ev) }
                }
            }
        }
        await flushQueue()
        if firstConnect { out.yield(.phase(.connected)) }
        else { await runEffects(await machine.handle(.syncFinished(ok: true))) }
    }

    private func subscribe(_ channelName: String) async {
        var req = URLRequest(url: cfg.api.appendingPathComponent("api/broadcasting/auth"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(cfg.token)", forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject:
            ["channel_name": channelName, "socket_id": socketId])
        guard let r = try? await URLSession.shared.data(for: req),
              (r.1 as? HTTPURLResponse)?.statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: r.0)) as? [String: Any],
              let auth = obj["auth"] as? String else { return }
        let frame = ReverbWire.str(["event": "pusher:subscribe",
                                    "data": ["channel": channelName, "auth": auth]])
        try? await task?.send(.string(frame))
    }

    private func startPing(everySeconds s: Int) {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(s))
                guard let self else { return }
                let frame = ReverbWire.str(["event": "pusher:ping", "data": "{}"])
                try? await self.task?.send(.string(frame))
            }
        }
    }

    private let latencyLog = Logger(subsystem: "mx.uveg.pizarra.qa", category: "latency")
    private let measureLatency = ProcessInfo.processInfo.arguments.contains("--qa-latency")

    private func trace(_ stage: String, _ event: DocEvent) {
        guard measureLatency, case .strokePoints(let sid, _, _) = event else { return }
        let ms = Int64(Date().timeIntervalSince1970 * 1000)
        latencyLog.notice("PIZARRA_LATENCY \(stage, privacy: .public) \(sid, privacy: .public) \(ms, privacy: .public)")
    }

    // MARK: publicar

    public func send(doc: DocEvent, clientMsgId: String) async throws {
        let body = docPayload(doc, clientMsgId: clientMsgId)
        if linkUp {
            do {
                trace("post", doc)
                let obj = try await postJSON("api/board/\(sessionId)/op", body)
                if let seq = obj["seq"] as? Int {
                    trace("ack", doc)
                    lastSeq = max(lastSeq, Int64(seq))
                    await queue.purge(ids: [clientMsgId])
                }
                if obj["rejected"] != nil {
                    await queue.purge(ids: [clientMsgId])
                    let code = (obj["rejected"] as? String) == "NOT_PENCIL_HOLDER"
                        ? AppError.Kind.notPencilHolder : AppError.Kind.generic
                    out.yield(.opRejected(code: code, targetClientMsgId: clientMsgId))
                }
            } catch {
                try? await enqueueAndPreview(doc, clientMsgId)
            }
        } else {
            try await enqueueAndPreview(doc, clientMsgId)
        }
    }

    private func docPayload(_ e: DocEvent, clientMsgId: String) -> [String: Any] {
        guard let trip = ReverbWire.encodeDoc(e, sid: sessionId, clientMsgId: clientMsgId),
              let d = ReverbWire.dict(trip.data) else { return ["clientMsgId": clientMsgId] }
        return d
    }

    private func enqueueAndPreview(_ doc: DocEvent, _ clientMsgId: String) async throws {
        let encoded = DocEventCodec.encodeString(doc)
        try? await queue.enqueue(QueuedDoc(clientMsgId: clientMsgId,
                                            ts: Int64(Date().timeIntervalSince1970 * 1000), encoded: encoded))
        if case .strokeBegin = doc { out.yield(.doc(seq: -1, doc, authorId: me.id)) }
        else if case .strokePoints = doc { out.yield(.doc(seq: -1, doc, authorId: me.id)) }
    }

    public func send(ephemeral: EphemeralEvent) async {
        guard linkUp, let trip = ReverbWire.encodeEphemeral(ephemeral, sid: sessionId) else { return }
        let frame = ReverbWire.str(["event": trip.event, "channel": trip.channel, "data": trip.data])
        try? await task?.send(.string(frame))
    }

    public func send(control: ControlEvent) async throws {
        let path: String; let body: [String: Any]
        switch control {
        case .pencilTake: (path, body) = ("api/board/\(sessionId)/pencil", ["action": "take"])
        case .pencilRelease: (path, body) = ("api/board/\(sessionId)/pencil", ["action": "release"])
        case .pencilRenew: return
        case .pencilGrant(_, let t): (path, body) = ("api/board/\(sessionId)/pencil", ["action": "grant", "targetUserId": t])
        case .pencilRevoke(_, let t): (path, body) = ("api/board/\(sessionId)/pencil", ["action": "revoke", "targetUserId": t])
        case .sessionEnd: (path, body) = ("api/sessions/\(sessionId)/end", [:])
        case .join, .leave: return
        case .resume(let s):
            lastSeq = max(lastSeq, s); return
        }
        _ = try? await postJSON(path, body)
    }

    // MARK: red

    public func simulateLinkDrop() async {
        guard linkUp else { return }
        task?.cancel(with: .goingAway, reason: nil); task = nil; linkUp = false; handshakeDone = false
        await runEffects(await machine.handle(.linkDown))
    }

    public func simulateLinkRestore() async {
        guard !linkUp else { return }
        open(resuming: true)
    }

    private func linkDied() async {
        guard linkUp else { return }
        linkUp = false; task = nil; handshakeDone = false
        let ph = await machine.phase
        if case .connected = ph { await runEffects(await machine.handle(.linkDown)) }
        else if case .lagged = ph { await runEffects(await machine.handle(.linkDown)) }
        else { await runEffects(await machine.handle(.retryResult(success: false))) } // avanza escalerola
    }

    // MARK: recibir

    private func deliver(_ ev: ServerEvent) async {
        switch ev {
        case .doc(let seq, _, _): if seq > 0 { lastSeq = max(lastSeq, seq) }
        case .ack(let seq, let ids):
            lastSeq = max(lastSeq, seq)
            await queue.purge(ids: Set(ids))
        case .opRejected(_, let t): await queue.purge(ids: [t])
        case .sessionStatus(let st):
            if st == .ended {
                await runEffects(await machine.handle(.serverExpelled(reason: "La clase ha finalizado")))
            }
        default: break
        }
        out.yield(ev)
    }

    private func flushQueue() async {
        for item in await queue.items() {
            guard let doc = DocEventCodec.decodeString(item.encoded) else {
                await queue.purge(ids: [item.clientMsgId]); continue
            }
            do {
                let obj = try await postJSON("api/board/\(sessionId)/op",
                                             docPayload(doc, clientMsgId: item.clientMsgId))
                if obj["rejected"] == nil { await queue.purge(ids: [item.clientMsgId]) }
                if let seq = obj["seq"] as? Int { lastSeq = max(lastSeq, Int64(seq)) }
            } catch { break }
        }
    }

    private func runEffects(_ effects: [ConnectionStateMachine.Effect]) async {
        for e in effects {
            switch e {
            case .phaseChanged(let p): out.yield(.phase(p))
            case .scheduleRetry(let d, _), .slowRetry(let d):
                retryTask?.cancel()
                retryTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(d))
                    await self?.open(resuming: true)
                }
            case .stopAll: retryTask?.cancel()
            }
        }
    }

    // MARK: HTTP

    private enum HttpFail: Error { case status(Int) }

    private func postJSON(_ path: String, _ payload: [String: Any]) async throws -> [String: Any] {
        var req = URLRequest(url: cfg.api.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(cfg.token)", forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw HttpFail.status(0) }
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if http.statusCode >= 500 { throw HttpFail.status(http.statusCode) } // red/5xx → reintento por máquina
        return obj // 4xx es respuesta de negocio (rejected/validation): NO reintentar
    }

    private func getJSON(_ path: String) async throws -> [String: Any] {
        var req = URLRequest(url: cfg.api.appendingPathComponent(path))
        req.setValue("Bearer \(cfg.token)", forHTTPHeaderField: "Authorization")
        let (data, _) = try await URLSession.shared.data(for: req)
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}
