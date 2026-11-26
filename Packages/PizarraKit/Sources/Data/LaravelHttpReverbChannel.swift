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
    private var handshakeTask: Task<Void, Never>?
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
        handshakeTask?.cancel()
        handshakeTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
            await self?.handshakeTimedOut(source: t)
        }
        readTask?.cancel()
        readTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let msg = try await t.receive()
                    if case .string(let s) = msg { await self?.handleFrame(s, source: t) }
                } catch {
                    await self?.linkDied(source: t)
                    return
                }
            }
        }
    }

    private func handshakeTimedOut(source: URLSessionWebSocketTask) async {
        guard task === source, !handshakeDone else { return }
        await linkDied(source: source)
        source.cancel(with: .goingAway, reason: nil)
    }

    private func handleFrame(_ raw: String, source: URLSessionWebSocketTask) async {
        guard task === source else { return }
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
        do {
            let session = try await getJSON("api/sessions/\(sessionId)")
            if let event = ReverbWire.decode(event: "pencil-state",
                                             dataRaw: ReverbWire.str(session)) { await deliver(event) }
            if let event = ReverbWire.decode(event: "session-status",
                                             dataRaw: ReverbWire.str(session)) { await deliver(event) }
            if resumingPending {
                resumingPending = false
                try await catchUp()
            }
            try await flushQueue()
            guard linkUp, handshakeDone else { return }
            handshakeTask?.cancel()
            if case .expelled = await machine.phase { return }
            if firstConnect { await runEffects(await machine.handle(.rejoinAccepted)) }
            else { await runEffects(await machine.handle(.syncFinished(ok: true))) }
        } catch {
            if let source = task {
                await linkDied(source: source)
                source.cancel(with: .goingAway, reason: nil)
            }
        }
    }

    private func subscribe(_ channelName: String) async {
        var req = URLRequest(url: cfg.api.appendingPathComponent("api/broadcasting/auth"))
        req.timeoutInterval = 10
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
                do { try await Task.sleep(for: .seconds(s)) } catch { return }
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
                _ = try await publish(doc, clientMsgId: clientMsgId, body: body)
            } catch {
                try await enqueueAndPreview(doc, clientMsgId)
                if let source = task {
                    await linkDied(source: source)
                    source.cancel(with: .goingAway, reason: nil)
                }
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
        try await queue.enqueue(QueuedDoc(clientMsgId: clientMsgId,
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
        case .leave:
            linkUp = false
            handshakeDone = false
            retryTask?.cancel()
            handshakeTask?.cancel()
            pingTask?.cancel()
            readTask?.cancel()
            task?.cancel(with: .goingAway, reason: nil)
            task = nil
            out.finish()
            return
        case .join: return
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

    private func linkDied(source: URLSessionWebSocketTask) async {
        guard task === source, linkUp else { return }
        linkUp = false; task = nil; handshakeDone = false
        let ph = await machine.phase
        if case .idle = ph { await runEffects(await machine.handle(.linkDown)) }
        else if case .connected = ph { await runEffects(await machine.handle(.linkDown)) }
        else if case .lagged = ph { await runEffects(await machine.handle(.linkDown)) }
        else { await runEffects(await machine.handle(.retryResult(success: false))) } // avanza escalerola
    }

    // MARK: recibir

    private func deliver(_ ev: ServerEvent) async {
        switch ev {
        case .doc(let seq, _, _):
            if seq > 0 {
                guard seq > lastSeq else { return }
                lastSeq = seq
            }
        case .ack(_, let ids):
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

    /// HTTP acknowledgements purge local messages. The resume cursor follows received document events.
    private func publish(_ doc: DocEvent, clientMsgId: String,
                         body: [String: Any]? = nil) async throws -> Bool {
        trace("post", doc)
        let obj = try await postJSON("api/board/\(sessionId)/op",
                                     body ?? docPayload(doc, clientMsgId: clientMsgId))
        if obj["seq"] is Int {
            trace("ack", doc)
            await queue.purge(ids: [clientMsgId])
            return false
        }
        guard let reason = obj["rejected"] as? String else { throw HttpFail.status(0) }
        await queue.purge(ids: [clientMsgId])
        let code: AppError.Kind = reason == "NOT_PENCIL_HOLDER" ? .notPencilHolder
            : (reason == "SESSION_EXPIRED" ? .sessionExpired : .generic)
        out.yield(.opRejected(code: code, targetClientMsgId: clientMsgId))
        return true
    }

    private func catchUp() async throws {
        while true {
            let obj = try await getJSON("api/board/\(sessionId)/events?after=\(lastSeq)")
            guard let events = obj["events"] as? [[String: Any]] else { throw HttpFail.status(0) }
            let previous = lastSeq
            for event in events {
                if let decoded = ReverbWire.mapEventDict(event) { await deliver(decoded) }
            }
            if events.count < 500 { return }
            guard lastSeq > previous else { throw HttpFail.status(0) }
        }
    }

    private func flushQueue() async throws {
        var rejected = false
        for item in await queue.items() {
            guard let doc = DocEventCodec.decodeString(item.encoded) else {
                await queue.purge(ids: [item.clientMsgId]); continue
            }
            let denied = try await publish(doc, clientMsgId: item.clientMsgId)
            rejected = rejected || denied
        }
        if rejected {
            // Replace any offline preview with the authoritative scene after a terminal rejection.
            let scene = try await getJSON("api/sessions/\(sessionId)/scene")
            if let snapshot = ReverbWire.decode(event: "snapshot", dataRaw: ReverbWire.str(scene)) {
                lastSeq = (scene["sceneBaseSeq"] as? Int).map(Int64.init) ?? 0
                out.yield(snapshot)
                try await catchUp()
            }
        }
    }

    private func runEffects(_ effects: [ConnectionStateMachine.Effect]) async {
        for e in effects {
            switch e {
            case .phaseChanged(let p): out.yield(.phase(p))
            case .scheduleRetry(let d, _), .slowRetry(let d):
                retryTask?.cancel()
                retryTask = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(d)) } catch { return }
                    await self?.open(resuming: true)
                }
            case .stopAll: retryTask?.cancel()
            }
        }
    }

    // MARK: HTTP

    private enum HttpFail: Error { case status(Int) }

    private func postJSON(_ path: String, _ payload: [String: Any]) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: path, relativeTo: cfg.api.appendingPathComponent("/"))!)
        req.timeoutInterval = 10
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(cfg.token)", forHTTPHeaderField: "Authorization")
        req.httpBody = try? JSONSerialization.data(withJSONObject: payload)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw HttpFail.status(0) }
        let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if http.statusCode >= 500 { throw HttpFail.status(http.statusCode) } // red/5xx → reintento por máquina
        if http.statusCode == 408 || http.statusCode == 429 { throw HttpFail.status(http.statusCode) }
        if http.statusCode >= 400 && obj["rejected"] == nil {
            throw HttpFail.status(http.statusCode)
        }
        return obj
    }

    private func getJSON(_ path: String) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: path, relativeTo: cfg.api.appendingPathComponent("/"))!)
        req.setValue("Bearer \(cfg.token)", forHTTPHeaderField: "Authorization")
        req.timeoutInterval = 10
        let (data, response) = try await URLSession.shared.data(for: req)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw HttpFail.status(0) }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}
