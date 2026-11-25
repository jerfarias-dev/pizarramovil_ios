import Foundation
import Domain
import CoreKit

/// Canal REAL sobre WebSocket (misma interfaz `RealtimeChannel` que el mock → UI/VM idénticos).
/// URLSessionWebSocketTask nativo. Ciclo: open → (espera snapshot) → [si hay estado pendiente:
/// session.resume → session.resumed → flush de cola] → connected. Caída = machine.linkDown +
/// escalerola; cada intento es un open completo (el servidor manda snapshot/diff él mismo).
public actor WebSocketChannel: RealtimeChannel {
    public let sessionId: String
    public let me: User

    private let url: URL
    private let queue: any OfflineQueue
    private let grace: GraceConfig
    private let clientId: String
    private let machine: ConnectionStateMachine

    private let stream: AsyncStream<ServerEvent>
    private let out: AsyncStream<ServerEvent>.Continuation
    private var task: URLSessionWebSocketTask?
    private var readTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var linkUp = false
    private var lastAckedSeq: Int64 = 0
    private var resumeContinuations: [CheckedContinuation<Bool, Never>] = []
    private var snapshotArrived = false

    public init(me: User, sessionId: String, baseURL: URL, queue: any OfflineQueue,
                grace: GraceConfig, token: String? = nil) {
        self.me = me; self.sessionId = sessionId
        var comps = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        comps.path = "/v1/ws/sessions/\(sessionId)"
        var q = [URLQueryItem(name: "u", value: me.id)]
        if let token { q.append(URLQueryItem(name: "token", value: token)) }
        comps.queryItems = q
        self.url = comps.url ?? baseURL
        self.queue = queue; self.grace = grace
        self.clientId = "\(me.id)-\(UUID().uuidString.prefix(4))"
        self.machine = ConnectionStateMachine(grace: grace)
        var captured: AsyncStream<ServerEvent>.Continuation!
        self.stream = AsyncStream(bufferingPolicy: .unbounded) { captured = $0 }
        self.out = captured
    }

    nonisolated public func events() -> AsyncStream<ServerEvent> { stream }

    // MARK: - abrir (primer join o reintento)

    public func open(resuming: Bool) async {
        task?.cancel(with: .goingAway, reason: nil)
        snapshotArrived = false
        let t = URLSession.shared.webSocketTask(with: url)
        task = t
        t.resume()
        linkUp = true
        startRead(t)

        // 1) esperamos el snapshot (primer frame) con deadline
        let gotSnapshot = await Self.waitUntil(timeoutMs: 3_000) { await self.snapshotArrived }
        if !gotSnapshot {
            t.cancel(with: .goingAway, reason: nil)
            linkUp = false
            await runEffects(await self.machine.handle(.retryResult(success: false)))
            return
        }

        // 2) resume si hay estado pendiente
        let pending = await queue.items().isEmpty == false || lastAckedSeq > 0
        if resuming, pending {
            let cid = UUID().uuidString
            if let s = WSWire.encodeControl(.resume(lastAckedSeq: lastAckedSeq), sid: sessionId,
                                            clientId: clientId, clientMsgId: cid) {
                try? await t.send(.string(s))
            }
            _ = await Self.waitUntil(timeoutMs: 3_000) { await self.resumeAckArrived }
            // con o sin ack el flush es idempotente (clientMsgId)
            await self.flushQueue()
        }
        await runEffects(await machine.handle(.retryResult(success: true)))  // -> syncing
        await runEffects(await machine.handle(.syncFinished(ok: true)))     // -> connected
    }

    private var resumeAckArrived = false

    private func startRead(_ t: URLSessionWebSocketTask) {
        readTask?.cancel()
        readTask = Task { [weak self] in
            while !Task.isCancelled {
                do {
                    let msg = try await t.receive()
                    if case .string(let s) = msg,
                       let obj = try? JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any],
                       let ev = WSWire.decode(obj) {
                        await self?.handleIncoming(ev)
                    }
                } catch {
                    await self?.linkDied()
                    return
                }
            }
        }
    }

    private func flushQueue() async {
        guard let t = task else { return }
        for item in await queue.items() {
            guard let doc = DocEventCodec.decodeString(item.encoded) else {
                await queue.purge(ids: [item.clientMsgId]); continue
            }
            if let s = WSWire.encode(doc, sid: sessionId, clientId: clientId, clientMsgId: item.clientMsgId) {
                try? await t.send(.string(s))
            }
        }
    }

    private func handleIncoming(_ ev: ServerEvent) async {
        switch ev {
        case .doc(let seq, let e, _):
            if case .snapshot = e { snapshotArrived = true; if seq > lastAckedSeq { lastAckedSeq = seq } }
        case .ack(let ackedSeq, let ids):
            lastAckedSeq = max(lastAckedSeq, ackedSeq)
            await queue.purge(ids: Set(ids))
        case .opRejected(_, let target):
            await queue.purge(ids: [target])
        case .resumeAck(let base):
            resumeAckArrived = true
            lastAckedSeq = max(lastAckedSeq, base)
            drainResumeWaiters(result: true)
        case .sessionStatus(let st):
            if st == .ended {
                await runEffects(await machine.handle(.serverExpelled(reason: "La clase ha finalizado")))
            }
        default: break
        }
        out.yield(ev)
    }

    private func drainResumeWaiters(result: Bool) {
        let waiters = resumeContinuations; resumeContinuations = []
        for c in waiters { c.resume(returning: result) }
    }

    private func linkDied() async {
        guard linkUp else { return }
        linkUp = false; task = nil
        let ph = await machine.phase
        if case .connected = ph { await runEffects(await machine.handle(.linkDown)) }
        else if case .lagged = ph { await runEffects(await machine.handle(.linkDown)) }
        else { await runEffects(await machine.handle(.retryResult(success: false))) }
    }

    // MARK: - envío

    public func send(doc: DocEvent, clientMsgId: String) async throws {
        if linkUp, let t = task,
           let s = WSWire.encode(doc, sid: sessionId, clientId: clientId, clientMsgId: clientMsgId) {
            do { try await t.send(.string(s)) } catch { try? await enqueueAndPreview(doc, clientMsgId) }
        } else {
            try await enqueueAndPreview(doc, clientMsgId)
        }
    }

    private func enqueueAndPreview(_ doc: DocEvent, _ clientMsgId: String) async throws {
        let encoded = DocEventCodec.encodeString(doc)
        try? await queue.enqueue(QueuedDoc(clientMsgId: clientMsgId,
                                            ts: Int64(Date().timeIntervalSince1970 * 1000), encoded: encoded))
        if case .strokeBegin = doc { out.yield(.doc(seq: -1, doc, authorId: me.id)) }
        else if case .strokePoints = doc { out.yield(.doc(seq: -1, doc, authorId: me.id)) }
    }

    public func send(ephemeral: EphemeralEvent) async {
        guard linkUp, let t = task,
              let s = WSWire.encodeEphemeral(ephemeral, sid: sessionId, clientId: clientId) else { return }
        try? await t.send(.string(s))
    }

    public func send(control: ControlEvent) async throws {
        guard linkUp, let t = task,
              let s = WSWire.encodeControl(control, sid: sessionId, clientId: clientId,
                                           clientMsgId: UUID().uuidString) else {
            throw AppError(.netOffline, message: "Sin conexión: operación no encolable")
        }
        try await t.send(.string(s))
    }

    // MARK: - QA

    public func simulateLinkDrop() async {
        guard linkUp else { return }
        task?.cancel(with: .goingAway, reason: nil)
        task = nil; linkUp = false
        await runEffects(await machine.handle(.linkDown))
    }

    public func simulateLinkRestore() async {
        guard !linkUp else { return }
        await open(resuming: true)
    }

    // MARK: - efectos

    private func runEffects(_ effects: [ConnectionStateMachine.Effect]) async {
        for e in effects {
            switch e {
            case .phaseChanged(let p): out.yield(.phase(p))
            case .scheduleRetry(let d, _), .slowRetry(let d):
                retryTask?.cancel()
                retryTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(d))
                    guard let self, !Task.isCancelled else { return }
                    await self.open(resuming: true)
                }
            case .stopAll: retryTask?.cancel()
            }
        }
    }
}

private extension WebSocketChannel {
    /// espera polling con deadline para señales que produce el read loop
    static func waitUntil(timeoutMs: Int64, _ condition: @Sendable () async -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(Double(timeoutMs) / 1000)
        while Date() < end {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(60))
        }
        return await condition()
    }
}
