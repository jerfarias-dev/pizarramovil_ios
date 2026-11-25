import Foundation
import Domain
import CoreKit

/// Mapeo eventos nuestros ⇄ protocolo Pusher/Reverb (Laravel 13).
/// Es la firma que el backend implementa (routes/channels.php + eventos broadcast):
///   canales:  private-board.{sid} · private-ctl.{sid} · private-eph.{sid}
///   publicar (client events, formato pusher): event="client-op|client-ctl|client-presence",
///             channel=…, data=JSON-string {type, d, clientMsgId?}
///   recibir  (server events):  op · snapshot · board-ack · op-rejected · pencil-state ·
///                              session-status · session-resumed · presence · cursor · reconnecting
///   auth:      POST {api}/broadcasting/auth  {channel_name, socket_id} + Bearer token → {auth}
enum ReverbWire {

    static func channelNames(sid: String) -> (board: String, ctl: String, eph: String) {
        ("private-board.\(sid)", "private-ctl.\(sid)", "private-eph.\(sid)")
    }

    // MARK: publicar
    static func encodeDoc(_ e: DocEvent, sid: String, clientMsgId: String) -> (channel: String, event: String, data: String)? {
        guard let s = WSWire.encode(e, sid: sid, clientId: "reverb", clientMsgId: clientMsgId),
              let obj = dict(s) else { return nil }
        return (channelNames(sid: sid).board, "client-op",
                str(["type": obj["type"] as? String ?? "", "d": obj["d"] as Any,
                     "clientMsgId": clientMsgId]))
    }

    static func encodeControl(_ c: ControlEvent, sid: String) -> (channel: String, event: String, data: String)? {
        guard let s = WSWire.encodeControl(c, sid: sid, clientId: "reverb", clientMsgId: UUID().uuidString),
              let obj = dict(s) else { return nil }
        return (channelNames(sid: sid).ctl, "client-ctl",
                str(["type": obj["type"] as? String ?? "", "d": obj["d"] as Any]))
    }

    static func encodeEphemeral(_ e: EphemeralEvent, sid: String) -> (channel: String, event: String, data: String)? {
        guard let s = WSWire.encodeEphemeral(e, sid: sid, clientId: "reverb"),
              let obj = dict(s) else { return nil }
        return (channelNames(sid: sid).eph, "client-presence",
                str(["type": obj["type"] as? String ?? "", "d": obj["d"] as Any]))
    }

    // MARK: recibir — server event → ServerEvent (reutiliza WSWire como schema común)
    static func decode(event: String, dataRaw: String?) -> ServerEvent? {
        guard event.hasPrefix("client-") == false,
              event.hasPrefix("pusher") == false else { return nil }
        if event == "pusher_internal:subscription_succeeded" { return nil }
        guard let dataRaw, let obj = dict(dataRaw) else { return nil }
        switch event {
        case "snapshot":
            return WSWire.decode(["v": 1, "ch": "doc", "type": "snapshot", "d": obj,
                                  "seq": obj["sceneBaseSeq"] ?? 0, "c": "server"])
        case "op":
            return WSWire.decode(["v": 1, "ch": "doc", "type": obj["type"] ?? "",
                                  "d": obj["d"] ?? [:], "seq": obj["seq"] ?? 0,
                                  "c": obj["authorId"] ?? "server"])
        case "board-ack":
            return WSWire.decode(["v": 1, "ch": "doc", "type": "ack", "d": obj, "c": "server"])
        case "op-rejected":
            return WSWire.decode(["v": 1, "ch": "doc", "type": "op.rejected", "d": obj, "c": "server"])
        case "pencil-state":
            return WSWire.decode(["v": 1, "ch": "control", "type": "pencil.state",
                                  "d": ["pencil": obj["pencil"] ?? [:], "note": obj["note"] as Any],
                                  "c": "server"])
        case "session-status":
            return WSWire.decode(["v": 1, "ch": "control", "type": "session.status",
                                  "d": ["status": obj["status"] ?? "live"], "c": "server"])
        case "session-resumed":
            return .resumeAck(baseSeq: (obj["baseSeq"] as? Int).map(Int64.init) ?? 0)
        case "presence":
            return WSWire.decode(["v": 1, "ch": "ephemeral", "type": "presence.update", "d": obj, "c": "server"])
        case "cursor":
            return WSWire.decode(["v": 1, "ch": "ephemeral", "type": "cursor.move", "d": obj, "c": "server"])
        case "reconnecting":
            return WSWire.decode(["v": 1, "ch": "ephemeral", "type": "presence.reconnecting", "d": obj, "c": "server"])
        default:
            return nil
        }
    }

    /// diff-endpoint del backend → ServerEvent (reusa decodificación del wire "op")
    static func mapEventDict(_ e: [String: Any]) -> ServerEvent? {
        guard let data = try? JSONSerialization.data(withJSONObject: e) else { return nil }
        return decode(event: "op", dataRaw: String(data: data, encoding: .utf8))
    }

    static func dict(_ s: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
    }
    static func str(_ o: [String: Any]) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: o) else { return "{}" }
        return String(data: d, encoding: .utf8) ?? "{}"
    }
}

/// Canal F7 para el backend Laravel 13 + Reverb (protocolo Pusher, cero SDKs externos).
/// Misma interfaz `RealtimeChannel` → UI/VM sin cambios. Tres modos app: mock | ws | reverb.
public actor ReverbPusherChannel: RealtimeChannel {
    public struct Config: Sendable {
        public let wsURL: URL
        public let httpBase: URL
        public let appKey: String
        public init(wsURL: URL, httpBase: URL, appKey: String) {
            self.wsURL = wsURL; self.httpBase = httpBase; self.appKey = appKey
        }
    }

    public let sessionId: String
    public let me: User
    private let cfg: Config
    private let token: String
    private let queue: any OfflineQueue
    private let grace: GraceConfig
    private let machine: ConnectionStateMachine

    private let stream: AsyncStream<ServerEvent>
    private let out: AsyncStream<ServerEvent>.Continuation
    private var task: URLSessionWebSocketTask?
    private var readTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?
    private var linkUp = false
    private var socketId = ""
    private var subscribed: Set<String> = []
    private var wantResume = false
    private var lastAckedSeq: Int64 = 0

    public init(me: User, sessionId: String, config: Config, token: String,
                queue: any OfflineQueue, grace: GraceConfig) {
        self.me = me; self.sessionId = sessionId; self.cfg = config; self.token = token
        self.queue = queue; self.grace = grace
        self.machine = ConnectionStateMachine(grace: grace)
        var captured: AsyncStream<ServerEvent>.Continuation!
        self.stream = AsyncStream(bufferingPolicy: .unbounded) { captured = $0 }
        self.out = captured
    }

    nonisolated public func events() -> AsyncStream<ServerEvent> { stream }

    // MARK: ciclo de vida

    public func open(resuming: Bool = false) {
        task?.cancel(with: .goingAway, reason: nil)
        subscribed = []
        socketId = ""
        wantResume = resuming
        var comps = URLComponents(url: cfg.wsURL, resolvingAgainstBaseURL: false)!
        comps.queryItems = [URLQueryItem(name: "protocol", value: "7"),
                            URLQueryItem(name: "client", value: "ios-src"),
                            URLQueryItem(name: "version", value: "1.0")]
        let t = URLSession.shared.webSocketTask(with: comps.url ?? cfg.wsURL)
        task = t
        t.resume()
        linkUp = true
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
        let channel = obj["channel"] as? String
        let dataStr = obj["data"] as? String
        switch event {
        case "pusher:connection_established":
            if let d = dataStr.flatMap({ ReverbWire.dict($0) }) {
                socketId = d["socket_id"] as? String ?? ""
                let act = (d["activity_interval"] as? Int) ?? 30
                startPing(everySeconds: act)
                let names = ReverbWire.channelNames(sid: sessionId)
                for chn in [names.board, names.ctl, names.eph] { await subscribe(chn) }
                if !wantResume { await completeHandshake() }
            }
        case "pusher_internal:subscription_succeeded":
            if let channel { subscribed.insert(channel) }
            if subscribed.count >= 3 {
                if wantResume {
                    wantResume = false
                    if let trip = ReverbWire.encodeControl(.resume(lastAckedSeq: lastAckedSeq), sid: sessionId) {
                        await sendRaw(trip)
                    }
                }
                await completeHandshake()
            }
        default:
            if let ev = ReverbWire.decode(event: event, dataRaw: dataStr) { await deliver(ev) }
        }
    }

    /// subs listo → flush de cola → connected (primer connect directo; reintento por la máquina)
    private func completeHandshake() async {
        let ph = await machine.phase
        var firstConnect = true
        switch ph {
        case .reconnecting, .offlineLocal, .syncing: firstConnect = false
        default: break
        }
        if !firstConnect { await runEffects(await machine.handle(.retryResult(success: true))) }
        await flushQueue()
        if firstConnect { out.yield(.phase(.connected)) }
        else { await runEffects(await machine.handle(.syncFinished(ok: true))) }
    }

    private func subscribe(_ channel: String) async {
        guard let body = try? JSONSerialization.data(withJSONObject:
            ["channel_name": channel, "socket_id": socketId]) else { return }
        var req = URLRequest(url: cfg.httpBase.appendingPathComponent("broadcasting/auth"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.httpBody = body
        guard let r = try? await URLSession.shared.data(for: req),
              (r.1 as? HTTPURLResponse)?.statusCode == 200,
              let obj = (try? JSONSerialization.jsonObject(with: r.0)) as? [String: Any],
              let auth = obj["auth"] as? String else { return }
        let frame = ReverbWire.str(["event": "pusher:subscribe",
                                    "data": ["channel": channel, "auth": auth]])
        try? await task?.send(.string(frame))
    }

    private func startPing(everySeconds s: Int) {
        pingTask?.cancel()
        pingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(s))
                guard let self else { return }
                await self.sendPing()
            }
        }
    }
    private func sendPing() async {
        let frame = ReverbWire.str(["event": "pusher:ping", "data": [String: Any]()])
        try? await task?.send(.string(frame))
    }

    // MARK: RealtimeChannel

    public func send(doc: DocEvent, clientMsgId: String) async throws {
        if linkUp, let trip = ReverbWire.encodeDoc(doc, sid: sessionId, clientMsgId: clientMsgId) {
            await sendRaw(trip)
        } else {
            let encoded = DocEventCodec.encodeString(doc)
            try? await queue.enqueue(QueuedDoc(clientMsgId: clientMsgId,
                                                ts: Int64(Date().timeIntervalSince1970 * 1000),
                                                encoded: encoded))
            if case .strokeBegin = doc { out.yield(.doc(seq: -1, doc, authorId: me.id)) }
            else if case .strokePoints = doc { out.yield(.doc(seq: -1, doc, authorId: me.id)) }
        }
    }

    public func send(ephemeral: EphemeralEvent) async {
        guard linkUp, let trip = ReverbWire.encodeEphemeral(ephemeral, sid: sessionId) else { return }
        await sendRaw(trip)
    }

    public func send(control: ControlEvent) async throws {
        guard linkUp, let trip = ReverbWire.encodeControl(control, sid: sessionId) else {
            throw AppError(.netOffline, message: "Sin conexión Reverb")
        }
        await sendRaw(trip)
    }

    /// frame pusher real: {event:"client-*", channel, data:JSON-string}
    private func sendRaw(_ trip: (channel: String, event: String, data: String)) async {
        let frame = ReverbWire.str(["event": trip.event, "channel": trip.channel, "data": trip.data])
        try? await task?.send(.string(frame))
    }

    private func deliver(_ ev: ServerEvent) async {
        switch ev {
        case .ack(let seq, let ids):
            lastAckedSeq = max(lastAckedSeq, seq)
            await queue.purge(ids: Set(ids))
        case .opRejected(_, let t):
            await queue.purge(ids: [t])
        case .resumeAck(let base):
            lastAckedSeq = max(lastAckedSeq, base)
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
            if let trip = ReverbWire.encodeDoc(doc, sid: sessionId, clientMsgId: item.clientMsgId) {
                await sendRaw(trip)
            }
        }
    }

    private func linkDied() async {
        guard linkUp else { return }
        linkUp = false; task = nil; 
        let ph = await machine.phase
        if case .connected = ph { await runEffects(await machine.handle(.linkDown)) }
        else if case .lagged = ph { await runEffects(await machine.handle(.linkDown)) }
        else { await runEffects(await machine.handle(.retryResult(success: false))) }
    }

    public func simulateLinkDrop() async {
        guard linkUp else { return }
        task?.cancel(with: .goingAway, reason: nil); task = nil; linkUp = false
        await runEffects(await machine.handle(.linkDown))
    }

    public func simulateLinkRestore() async {
        guard !linkUp else { return }
        open(resuming: true)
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
}
