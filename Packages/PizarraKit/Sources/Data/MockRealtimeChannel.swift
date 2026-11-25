import Foundation
import Domain
import CoreKit

/// CANAL cliente-mock (frontera R1/R2 del plan): escalerola, cola offline durable,
/// preview local, RESUME+revalidación, expulsión/reingreso. En F7 lo reemplaza
/// WebSocketChannel contra el backend real — la interface NO cambia.
public actor MockRealtimeChannel: RealtimeChannel {
    public let sessionId: String
    public let me: User

    private let core: ServerCore
    private let queue: any OfflineQueue
    private let machine: ConnectionStateMachine
    private let grace: GraceConfig
    private let latencyMs: Int64
    private let autoRestoreAfterMs: Int64?   // perfil QA "flaky"

    private let stream: AsyncStream<ServerEvent>
    private let out: AsyncStream<ServerEvent>.Continuation
    private var linkUp = true
    private var setupTask: Task<Void, Never>?
    private var retryTask: Task<Void, Never>?
    private var expelledTask: Task<Void, Never>?
    private var detectTask: Task<Void, Never>?
    private var lastAckedSeq: Int64 = 0

    public init(me: User, sessionId: String, core: ServerCore, queue: any OfflineQueue,
                grace: GraceConfig, latencyMs: Int64 = 0, autoRestoreAfterMs: Int64? = nil) {
        self.me = me; self.sessionId = sessionId; self.core = core
        self.queue = queue; self.grace = grace; self.latencyMs = latencyMs
        self.autoRestoreAfterMs = autoRestoreAfterMs
        self.machine = ConnectionStateMachine(grace: grace)
        var capturedOut: AsyncStream<ServerEvent>.Continuation!
        self.stream = AsyncStream(bufferingPolicy: .unbounded) { capturedOut = $0 }
        self.out = capturedOut
        setupTask = Task { [weak self] in await self?.setup() }
    }

    nonisolated public func events() -> AsyncStream<ServerEvent> { stream }

    private func setup() async {
        let isTeacher = me.role == .teacher
        let coreStream = await core.connect(userId: me.id, isTeacher: isTeacher)
        Task { [weak self] in await self?.forward(coreStream) }
        await emitPhase(.connected)
    }

    private func forward(_ coreStream: AsyncStream<ServerEvent>) async {
        for await ev in coreStream {
            if latencyMs > 0 { try? await Task.sleep(for: .milliseconds(latencyMs)) }
            switch ev {
            case .ack(let ackedSeq, let ids):
                lastAckedSeq = max(lastAckedSeq, ackedSeq)
                await queue.purge(ids: Set(ids))
            case .opRejected(_, let targetId):
                await queue.purge(ids: [targetId]) // rechazado: jamás reintentar
            default:
                break
            }
            out.yield(ev)
        }
    }

    // MARK: - Envío

    public func send(doc: DocEvent, clientMsgId: String) async throws {
        if linkUp {
            await core.handleDoc(fromUserId: me.id, clientMsgId: clientMsgId, event: doc)
        } else {
            let encoded = String(data: (try? JSONEncoder().encode(doc)) ?? Data(),
                                 encoding: .utf8) ?? "{}"
            try? await queue.enqueue(QueuedDoc(clientMsgId: clientMsgId,
                                                ts: Int64(Date().timeIntervalSince1970 * 1000),
                                                encoded: encoded))
            if case .strokeBegin = doc {
                out.yield(.doc(seq: -1, doc, authorId: me.id)) // preview local
            }
        }
    }

    public func send(ephemeral: EphemeralEvent) async {
        guard linkUp else { return }
        await core.handleEphemeral(fromUserId: me.id, ephemeral)
    }

    public func send(control: ControlEvent) async throws {
        guard linkUp else { throw AppError(.netOffline, message: "Sin conexión: operación no encolable") }
        await core.handleControl(fromUserId: me.id, event: control)
    }

    // MARK: - QA: simulación de red

    public func simulateLinkDrop() async {
        guard linkUp else { return }
        linkUp = false
        await runEffects(await machine.handle(.linkDown))
        detectTask?.cancel()
        detectTask = Task { [weak self] in
            guard let self else { return }
            let p = self.grace.pingTimeoutMs
            try? await Task.sleep(for: .milliseconds(p))
            guard !Task.isCancelled else { return }
            await self.core.serverDetectedLinkLoss(userId: self.me.id)
        }
        expelledTask?.cancel()
        expelledTask = Task { [weak self] in
            guard let self else { return }
            let total = self.grace.pingTimeoutMs + self.grace.rosterGraceMs
            try? await Task.sleep(for: .milliseconds(total))
            guard !Task.isCancelled else { return }
            if await self.linkUp { return }
            await self.core.expel(userId: self.me.id) // el servidor lo confirma: cierra conn y marca drop
            await self.runEffects(await self.machine.handle(
                .serverExpelled(reason: "Demasiado tiempo sin conexión")))
        }
        if let autoMs = autoRestoreAfterMs {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(autoMs))
                await self?.simulateLinkRestore()
            }
        }
    }

    public func simulateLinkRestore() async {
        guard !linkUp else { return }
        linkUp = true
        detectTask?.cancel(); expelledTask?.cancel(); retryTask?.cancel()
        let phase = await machine.phase
        if case .expelled = phase {
            if await core.attemptRejoin(userId: me.id) {
                await setup() // nueva conn con snapshot; el diff llega por resume
                await flushQueue()
                await runEffects(await machine.handle(.rejoinAccepted))
            } else {
                out.yield(.phase(.rejoinClosed))
            }
            return
        }
        await runEffects(await machine.handle(.retryResult(success: true))) // -> syncing
        await flushQueue()
        await runEffects(await machine.handle(.syncFinished(ok: true)))     // -> connected
    }

    private func flushQueue() async {
        let items = await queue.items()
        for item in items {
            guard let doc = try? JSONDecoder().decode(DocEvent.self, from: Data(item.encoded.utf8)) else {
                await queue.purge(ids: [item.clientMsgId])
                continue
            }
            await core.handleDoc(fromUserId: me.id, clientMsgId: item.clientMsgId, event: doc)
        }
        await core.resume(userId: me.id, lastAckedSeq: lastAckedSeq)
    }

    // MARK: - Efectos de la máquina

    private func runEffects(_ effects: [ConnectionStateMachine.Effect]) async {
        for e in effects {
            switch e {
            case .phaseChanged(let p):
                await emitPhase(p)
            case .scheduleRetry(let delayMs, _), .slowRetry(let delayMs):
                retryTask?.cancel()
                retryTask = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(delayMs))
                    guard let self, !Task.isCancelled else { return }
                    let up = await self.linkUp
                    await self.runEffects(await self.machine.handle(.retryResult(success: up)))
                    if up { await self.resumeAfterSuccessfulRetry() }
                }
            case .stopAll:
                retryTask?.cancel()
            }
        }
    }

    /// retry en segundo plano tuvo éxito: completar syncing -> flush -> connected
    private func resumeAfterSuccessfulRetry() async {
        let phase = await machine.phase
        guard phase == .syncing else { return }
        await flushQueue()
        await runEffects(await machine.handle(.syncFinished(ok: true)))
    }

    private func emitPhase(_ p: ConnectionPhase) async {
        out.yield(.phase(p))
        switch p {
        case .connected, .lagged: detectTask?.cancel(); expelledTask?.cancel()
        default: break
        }
    }
}
