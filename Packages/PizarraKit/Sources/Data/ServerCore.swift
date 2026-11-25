import Foundation
import Domain
import CoreKit

/// "Servidor" simulado con la SEMÁNTICA REAL del contrato v0.3:
/// lápiz validado por operación, seq total, acks por lote, retención para diffs,
/// lease/renovación/reclaim/gracia. En F7 esto desaparece y manda el backend real.
public actor ServerCore {
    private struct Conn {
        let userId: String
        let isTeacher: Bool
        let cont: AsyncStream<ServerEvent>.Continuation
        var unackedIds: [String] = []
        var lastAckedSeq: Int64 = 0
    }

    private var conns: [UUID: Conn] = [:]
    /// trazos abiertos en el servidor: append O(1) sin escanear commits (gate F2)
    private var openStrokes: [String: InkStroke] = [:]
    private var openStrokePage: [String: Int] = [:]
    public private(set) var scene: BoardScene
    private(set) var pencil: PencilState
    private(set) var participants: [String: ParticipantPresence]
    private let users: [String: User]
    private var seq: Int64
    public private(set) var status: LiveSession.Status
    private let grace: GraceConfig
    private let leaseMs: Int64
    /// log para diff en resume (retención = retentionMs; F0: últimos 400 eventos)
    private var eventLog: [(seq: Int64, ev: ServerEvent, user: String)] = []
    /// undo por usuario: pila de (op, inverso)
    private var undoStacks: [String: [(DocEvent, DocEvent?)]] = [:]
    private var appliedIds: Set<String> = []
    private var reclaimTask: Task<Void, Never>?
    private var leaseTask: Task<Void, Never>?
    private var droppedAt: [String: Int64] = [:]   // userId -> ms desconectado (para ventana reingreso)

    public init(session: LiveSession, users: [User], scene: BoardScene) {
        self.scene = scene
        self.pencil = session.pencil
        self.participants = Dictionary(uniqueKeysWithValues:
            session.participants.map { ($0.userId, $0) })
        self.users = Dictionary(uniqueKeysWithValues: users.map { ($0.id, $0) })
        self.seq = scene.sceneBaseSeq
        self.grace = session.grace
        self.status = session.status
        self.leaseMs = 60_000
        if pencil.holderId != nil { scheduleLeaseExpiry() }
    }

    // MARK: - Conexiones

    public func connect(userId: String, isTeacher: Bool) -> AsyncStream<ServerEvent> {
        var captured: AsyncStream<ServerEvent>.Continuation!
        let stream = AsyncStream<ServerEvent>(bufferingPolicy: .unbounded) { captured = $0 }
        let id = UUID()
        conns[id] = Conn(userId: userId, isTeacher: isTeacher, cont: captured)
        droppedAt[userId] = nil
        if status == .ended {
            captured.yield(.sessionStatus(.ended)); return stream
        }
        if isTeacher, status == .paused {
            status = .live; broadcastStatus() // F5: el maestro reanuda al reconectar
        }
        send(conn: id, .doc(seq: nextSeq(), .snapshot(scene), authorId: "server"))
        broadcastEphemeral(.presence(mustPresence(userId)), except: nil)
        return stream
    }

    public func dropConnection(_ connId: UUID) {
        conns[connId]?.cont.finish()
        if let c = conns.removeValue(forKey: connId) { droppedAt[c.userId] = Int64(Date().timeIntervalSince1970 * 1000) }
    }

    /// El servidor expulsa por gracia agotada (el timer del canal lo invoca al cumplirlo).
    public func expel(userId: String) {
        if let id = connId(of: userId) { dropConnection(id) }
        if pencil.holderId == userId {
            setPencil(PencilState(leaseEpoch: pencil.leaseEpoch + 1), note: "expulsado con lápiz en mano")
        }
        // F5: docente expulsado → clase PAUSADA (read-only hasta que vuelva o finalice)
        if users[userId]?.role == .teacher, status == .live {
            status = .paused; broadcastStatus()
        }
    }

    /// ¿puede volver tras expulsión? (ventana rejoinWindowMs desde drop)
    public func attemptRejoin(userId: String) -> Bool {
        if status == .ended { return false }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        guard let d = droppedAt[userId] else { return true }
        return now - d <= grace.rejoinWindowMs
    }

    /// El lado servidor detecta el corte (ping timeout) -> presencia reconnecting + reclaim + grace.
    public func serverDetectedLinkLoss(userId: String) {
        guard var p = participants[userId] else { return }
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        p.reconnectingSinceMs = now
        participants[userId] = p
        broadcastEphemeral(.reconnecting(userId: userId, sinceMs: now), except: nil)
        if pencil.holderId == userId {
            reclaimTask?.cancel()
            reclaimTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(userId.reclaimDelayMs(from: grace)))
                guard !Task.isCancelled else { return }
                await self?.reclaimPencilIfStillGone(userId)
            }
        }
    }
    private func reclaimPencilIfStillGone(_ userId: String) {
        guard pencil.holderId == userId,
              participants[userId]?.reconnectingSinceMs != nil else { return }
        setPencil(PencilState(leaseEpoch: pencil.leaseEpoch + 1), note: "reclaim por desconexión")
    }

    // MARK: - DOC (valida lápiz, asigna seq, aplica, ack por lote)

    public func presence(of userId: String) -> ParticipantPresence? { participants[userId] }

    public func handleDoc(fromUserId: String, clientMsgId: String, event: DocEvent) {
        guard let connId = connId(of: fromUserId) else { return }
        if case .undo = event { handleUndo(fromUserId: fromUserId, clientMsgId: clientMsgId); return }
        // idempotencia (plan §5.5.3): una op ya aplicada jamás se duplica en un re-flush
        if appliedIds.contains(clientMsgId) {
            send(conn: connId, .ack(ackedSeq: seq, ackedClientMsgIds: [clientMsgId]))
            return
        }
        if requiresPencil(event), pencil.holderId != fromUserId {
            send(conn: connId, .opRejected(code: .notPencilHolder, targetClientMsgId: clientMsgId))
            return
        }
        appliedIds.insert(clientMsgId)
        if appliedIds.count > 4000 { appliedIds = Set(appliedIds.suffix(3000)) }
        let inverse = applyToScene(event)
        if let inverse { undoStacks[fromUserId, default: []].append((event, inverse)) }
        let s = nextSeq()
        let ev = ServerEvent.doc(seq: s, event, authorId: fromUserId)
        broadcastDoc(ev, user: fromUserId)
        conns[connId]?.unackedIds.append(clientMsgId)
        conns[connId]?.lastAckedSeq = s
        if (conns[connId]?.unackedIds.count ?? 0) >= 5 || event.isStrokeEnd {
            let ids = conns[connId]?.unackedIds ?? []
            conns[connId]?.unackedIds = []
            send(conn: connId, .ack(ackedSeq: s, ackedClientMsgIds: ids))
        }
        // renovar lease silenciosamente al emitir trazos (lease renovable por actividad)
        if pencil.holderId == fromUserId { scheduleLeaseExpiry() }
    }

    private func requiresPencil(_ e: DocEvent) -> Bool {
        switch e {
        case .strokeBegin, .strokePoints, .strokeEnd, .textSet, .erase: return true
        case .pageOp, .undo, .snapshot: return false
        }
    }

    public func handleUndo(fromUserId: String, clientMsgId: String) {
        guard let connId = connId(of: fromUserId),
              var stack = undoStacks[fromUserId], !stack.isEmpty else {
            if let c = connId(of: fromUserId) {
                send(conn: c, .opRejected(code: .generic, targetClientMsgId: clientMsgId))
            }
            return
        }
        let (_, inverse) = stack.removeLast()
        undoStacks[fromUserId] = stack
        guard let inv = inverse else { return }
        let s = nextSeq()
        broadcastDoc(.doc(seq: s, inv, authorId: fromUserId), user: fromUserId)
        _ = applyToScene(inv)
        let ids = conns[connId]?.unackedIds ?? []
        send(conn: connId, .ack(ackedSeq: s, ackedClientMsgIds: ids + [clientMsgId]))
    }

    // MARK: - Control (lápiz / páginas maestro)

    public func handleControl(fromUserId: String, event: ControlEvent) {
        let connId = connId(of: fromUserId)
        switch event {
        case .pencilTake(let u):
            guard pencil.isFree else {
                if let c = connId { send(conn: c, .pencil(pencil, note: "denied: ocupado")) }
                return
            }
            setPencil(PencilState(holderId: u, leaseExpiresAt: now() + leaseMs,
                                  leaseEpoch: pencil.leaseEpoch + 1), note: nil)
            scheduleLeaseExpiry()
        case .pencilRelease(let u):
            guard pencil.holderId == u else { return }
            setPencil(PencilState(leaseEpoch: pencil.leaseEpoch + 1), note: "liberado")
        case .pencilRenew(let u):
            guard pencil.holderId == u else { return }
            scheduleLeaseExpiry()
        case .pencilGrant(_, let target), .pencilRevoke(_, let target):
            guard isTeacher(fromUserId) else { return }
            if event.isRevoke, pencil.holderId == target {
                setPencil(PencilState(leaseEpoch: pencil.leaseEpoch + 1), note: "retirado por docente")
            } else if event.isGrant {
                setPencil(PencilState(holderId: target, leaseExpiresAt: now() + leaseMs,
                                      leaseEpoch: pencil.leaseEpoch + 1), note: "cedido por docente")
                scheduleLeaseExpiry()
            }
        case .sessionEnd(let u):
            guard isTeacher(u), status != .ended else { return }
            status = .ended
            setPencil(PencilState(leaseEpoch: pencil.leaseEpoch + 1), note: "clase finalizada")
            broadcastStatus()
        case .join, .leave, .resume:
            break // el flujo de sesión lo manejan connect/resume
        }
    }

    public func handleEphemeral(fromUserId: String, _ e: EphemeralEvent) {
        switch e {
        case .presence(let p): var n = p; n.reconnectingSinceMs = nil; participants[p.userId] = n
        case .cursorMove, .reaction, .reconnecting: break
        }
        broadcastEphemeral(e, except: nil)
    }

    // MARK: - Resume / diff

    /// Reingreso tras RESUME: devolver eventos perdidos desde lastAckedSeq.
    public func resume(userId: String, lastAckedSeq: Int64) {
        guard let connId = connId(of: userId), let c = conns[connId] else { return }
        let missed = eventLog.filter { $0.seq > lastAckedSeq }
        for entry in missed { send(conn: connId, entry.ev) } // F0: log corto = siempre dentro de retención
        if c.lastAckedSeq > lastAckedSeq {
            send(conn: connId, .ack(ackedSeq: c.lastAckedSeq, ackedClientMsgIds: c.unackedIds))
            conns[connId]?.unackedIds = []
        }
    }

    /// Flujo de cola offline del cliente (flush al reconectar): cada op se valida igual.
    public func flushQueuedDoc(fromUserId: String, items: [(clientMsgId: String, event: DocEvent)]) {
        for item in items { handleDoc(fromUserId: fromUserId, clientMsgId: item.clientMsgId, event: item.event) }
    }

    // MARK: - Internos

    private func scheduleLeaseExpiry() {
        leaseTask?.cancel()
        let epoch = pencil.leaseEpoch
        leaseTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(60_000))
            guard !Task.isCancelled, let self else { return }
            await self.leaseExpired(epoch)
        }
    }
    private func leaseExpired(_ epoch: Int) {
        guard pencil.leaseEpoch == epoch, pencil.holderId != nil else { return }
        setPencil(PencilState(leaseEpoch: epoch + 1), note: "lease expirado")
    }

    private func broadcastStatus() {
        for c in conns.values { c.cont.yield(.sessionStatus(status)) }
    }

    private func setPencil(_ p: PencilState, note: String?) {
        pencil = p
        for c in conns.values { c.cont.yield(.pencil(p, note: note)) }
    }

    private func applyToScene(_ e: DocEvent) -> DocEvent? {
        // ruta rápida: trazos abiertos viven en openStrokes (O(1) append) —
        // el scene de commits solo toca al strokeEnd. Mismo resultado observable.
        switch e {
        case .strokeBegin(let id, let a, let t, let c, let w, let p, let start):
            openStrokes[id] = InkStroke(id: id, authorId: a, tool: t, colorARGB: c, width: w, points: [start])
            openStrokePage[id] = p
            return .erase(objectId: id)
        case .strokePoints(let id, let delta, let interrupted):
            openStrokes[id]?.points.append(contentsOf: delta)
            if interrupted { openStrokes[id]?.interrupted = true }
            return nil
        case .strokeEnd(let id):
            if var s = openStrokes.removeValue(forKey: id) {
                s.interrupted = false
                SceneApplier.commitStroke(s, page: openStrokePage.removeValue(forKey: id) ?? scene.current,
                                          to: &scene)
            }
            return nil
        case .erase(let oid):
            if openStrokes.removeValue(forKey: oid) != nil { return nil } // discard de trazo abierto
            return SceneApplier.apply(e, to: &scene)
        default:
            return SceneApplier.apply(e, to: &scene)
        }
    }

    private func broadcastDoc(_ ev: ServerEvent, user: String) {
        eventLog.append((seq: ev.seqValue ?? 0, ev: ev, user: user))
        if eventLog.count > 400 { eventLog.removeFirst(eventLog.count - 400) }
        for c in conns.values { c.cont.yield(ev) }
    }
    private func broadcastEphemeral(_ e: EphemeralEvent, except: UUID?) {
        for (id, c) in conns where id != except { c.cont.yield(.ephemeral(e)) }
    }
    private func send(conn id: UUID, _ ev: ServerEvent) { conns[id]?.cont.yield(ev) }
    private func connId(of userId: String) -> UUID? { conns.first { $0.value.userId == userId }?.key }
    private func isTeacher(_ userId: String) -> Bool { users[userId]?.role == .teacher }
    private func mustPresence(_ userId: String) -> ParticipantPresence {
        participants[userId] ?? ParticipantPresence(userId: userId, micOn: false, camOn: false,
                                                    handRaised: false, inCall: true)
    }
    private func nextSeq() -> Int64 { seq += 1; return seq }
    private func now() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}

private extension ServerEvent { var seqValue: Int64? { if case .doc(let s, _, _) = self { return s }; return nil } }
private extension ControlEvent {
    var isGrant: Bool { if case .pencilGrant = self { return true }; return false }
    var isRevoke: Bool { if case .pencilRevoke = self { return true }; return false }
}
private extension DocEvent {
    var isStrokeEnd: Bool { if case .strokeEnd = self { return true }; return false }
}
private extension String {
    /// pingTimeout + reclaim (el servidor tarda pingTimeout en notarlo)
    func reclaimDelayMs(from g: GraceConfig) -> Int64 { g.pingTimeoutMs + g.reclaimPencilMs }
}
