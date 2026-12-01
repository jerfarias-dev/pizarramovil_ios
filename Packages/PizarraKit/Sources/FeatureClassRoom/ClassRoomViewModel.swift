import SwiftUI
import Combine
import Domain
import CoreKit
import Data
import DesignSystem
import BoardKit

@MainActor
public final class ClassRoomViewModel: ObservableObject {
    @Published public var phase: ConnectionPhase = .idle
    @Published public var pencil = PencilState()
    @Published public var participants: [ParticipantPresence] = []
    @Published public var usersById: [String: User] = [:]
    @Published public var tool: ToolType = .pen
    @Published public var color = "#FF111827"
    @Published public var width: Double = 6
    @Published public var toast: String?
    @Published public var sessionStatus: LiveSession.Status = .live
    @Published public var showParticipants = false

    public let store: SceneStore
    public let camera = Camera()
    private let channel: any RealtimeChannel
    public let me: User
    public var meId: String { me.id }
    private var strokeCounter = 0
    private var openPreviewId: String?
    private var eventTask: Task<Void, Never>?

    public init(channel: any RealtimeChannel, core: ServerCore?, store: SceneStore, users: [User],
                session: LiveSession) {
        self.channel = channel; self.core = core; self.store = store; self.me = channel.me
        self.usersById = Dictionary(uniqueKeysWithValues: users.map { ($0.id, $0) })
        self.participants = session.participants
        if channel is InnovacionChannel { color = "#FF0F172A"; width = 5.12 }
        self.pencil = session.pencil   // B6: estado inicial del lápiz visible desde el primer frame
        self.callEngine = MockCallEngine(meId: channel.me.id, channel: channel,
                                         participants: session.participants, allUsers: users)
        eventTask = Task { [weak self] in await self?.consume(channel.events()) }
    }

    // MARK: F3 — SimulatedRoomBus: bots que comparten lápiz con el humano

    private let core: ServerCore?
    @Published public private(set) var activeWebPage = "Página 1"
    @Published public private(set) var pencilRequestPending = false
    public var requestsPencil: Bool { isInnovacion && me.role == .student }
    public var isInnovacion: Bool { channel is InnovacionChannel }
    public var isLiveBackend: Bool { core == nil }
    private var bots: [PeerBot] = []
    public var botCount: Int { bots.count }
    public static let botUsers: [User] = PeerBot.botIds.enumerated().map { (i, id) in
        User(id: id, name: ["Lucía Bot", "Mateo Bot", "Sofía Bot", "Diego Bot", "Valen Bot"][i],
             role: .student, email: "\(id)@bot.local", avatar: "B\(i + 1)",
             colorARGB: ["#FF0EA5E9", "#FFF59E0B", "#FFEC4899", "#FF10B981", "#FF8B5CF6"][i])
    }

    public func setBots(count: Int) async {
        for b in bots { await b.stop() }
        bots = []
        guard let core else { return }   // con backend real los bots no aplican
        for id in Self.botUsers.prefix(count).map(\.id) {
            let bot = PeerBot(core: core, botId: id, users: Self.botUsers, isTeacher: false)
            await bot.start()
            bots.append(bot)
        }
    }

    deinit { eventTask?.cancel(); batchTimer?.cancel() }

    private func consume(_ stream: AsyncStream<ServerEvent>) async {
        for await ev in stream {
            if let channel = channel as? InnovacionChannel {
                pencilRequestPending = await channel.pencilRequested
                activeWebPage = await channel.activePageTitle
                for user in await channel.knownUsers() { usersById[user.id] = user }
            }
            store.apply(ev)
            switch ev {
            case .pencil(let p, let note):
                pencil = p
                if let note { toast = note }
            case .phase(let p):
                phase = p
            case .sessionStatus(let s):
                sessionStatus = s
                toast = s == .paused ? "Clase pausada: el docente se desconectó"
                        : (s == .ended ? "La clase ha finalizado" : "Clase reanudada")
            case .doc(_, let e, let author):
                if BoardLatency.enabled, author != meId, case .strokePoints(let id, _, _) = e {
                    BoardLatency.record("receive", id)
                }
                if case .pageOp(.goto, let idx) = e, author != me.id {
                    toast = "El docente cambió a página \(idx)"
                }
            case .opRejected(_, let clientId):
                store.rejectPreview(strokeId: isLiveBackend ? clientId : (openPreviewId ?? clientId))
                toast = "Ya no tienes el lápiz"
            case .ephemeral(.presence(let p)):
                if let i = participants.firstIndex(where: { $0.userId == p.userId }) {
                    participants[i] = p
                } else {
                    participants.append(p)
                }
                Task { await callEngine.applyPresence(p) }
            case .ephemeral(.reconnecting(let uid, let since)):
                if let i = participants.firstIndex(where: { $0.userId == uid }) {
                    var n = participants[i]; n.reconnectingSinceMs = since; participants[i] = n
                }
            default: break
            }
        }
    }

    // MARK: - Lápiz (plan §2.2)

    public var canDraw: Bool {
        guard sessionStatus == .live else { return false } // F5: pausa/fin bloquean edición
        let live: Bool
        switch phase {
        case .connected, .lagged, .reconnecting: live = true // cola local en reconnecting (D-Offline-1)
        default: live = false
        }
        if isInnovacion, phase != .connected { return false }
        if isInnovacion, let expires = pencil.leaseExpiresAt, expires <= Int64(Date().timeIntervalSince1970 * 1000) { return false }
        return live && pencil.holderId == me.id
    }

    public func endSession() {
        Task { try? await channel.send(control: .sessionEnd(userId: me.id)) }
    }
    public var iHold: Bool { pencil.holderId == me.id }
    public var isTeacher: Bool { me.role == .teacher }
    public var holderName: String {
        pencil.holderId.flatMap { usersById[$0]?.name ?? $0 } ?? "Libre"
    }

    public func closeObserver() {
        guard isInnovacion else { return }
        Task { try? await channel.send(control: .leave(userId: me.id)) }
    }

    public func takePencil() { Task { do { try await channel.send(control: .pencilTake(userId: me.id)) } catch { toast = error.localizedDescription } } }
    public func releasePencil() { Task { do { try await channel.send(control: .pencilRelease(userId: me.id)) } catch { toast = error.localizedDescription } } }
    public func grantPencil(to uid: String) { Task { do { try await channel.send(control: .pencilGrant(userId: me.id, targetUserId: uid)) } catch { toast = error.localizedDescription } } }
    public func revokePencil(_ uid: String) { Task { do { try await channel.send(control: .pencilRevoke(userId: me.id, targetUserId: uid)) } catch { toast = error.localizedDescription } } }

    // MARK: - Dibujo (motor F2: sampler coalesced → draft + RDP + chunks)

    public var viewSize: CGSize = CGSize(width: 1200, height: 800) { didSet { camera.updateFit(viewSize) } }
    private var netBuffer: [WorldPoint] = []
    private let strokeRunId = UUID().uuidString
    private var openStrokeId: String?
    private var actualDraft: [WorldPoint] = []
    private var sentFirstSegment = false
    private var batchTimer: Task<Void, Never>?
    private var strokeSendTail: Task<Void, Never>?

    /// 0.25% del ancho del world (5.1 unidades) — mismo epsilon que web/Android.
    public static let rdpEpsilonWorld: CGFloat = 5.1

    public func samplerBegin(_ viewPt: CGPoint) {
        guard canDraw else { return }
        let w = camera.screenToWorld(viewPt, in: viewSize)
        strokeCounter += 1
        let sid = isInnovacion ? "s-\(UUID().uuidString)" : BoardLatency.enabled ? "s-\(me.id)-\(strokeCounter)"
            : "s-\(me.id)-\(strokeRunId)-\(strokeCounter)"
        if BoardLatency.enabled { BoardLatency.record("start", sid) }
        openStrokeId = sid
        openPreviewId = sid
        store.draft = [w]
        netBuffer = [w]
        if isLiveBackend {
            actualDraft = [w]
            sentFirstSegment = false
            sendStroke(.strokeBegin(strokeId: sid, authorId: me.id, tool: tool, color: color,
                                    width: width, page: store.scene.current, start: w))
        } else {
            Task { try? await channel.send(
                doc: .strokeBegin(strokeId: sid, authorId: me.id, tool: tool, color: color,
                                  width: width, page: store.scene.current, start: w),
                clientMsgId: UUID().uuidString) }
        }
    }

    public func samplerChange(coalesced: [CGPoint], predicted: [CGPoint]) {
        guard canDraw, openStrokeId != nil else { return }
        if isLiveBackend {
            changeLiveStroke(coalesced: coalesced, predicted: predicted)
            return
        }
        let ws = (coalesced + predicted).map { camera.screenToWorld($0, in: viewSize) }
        var draft = store.draft
        for w in ws {
            let last = draft.last
            if last == nil || abs(w.x - (last?.x ?? 0)) + abs(w.y - (last?.y ?? 0)) >= 2 {
                draft.append(w); netBuffer.append(w)
            }
        }
        store.draft = draft
        // flush de red cada 8 puntos (≈ cadencia 30Hz con sampling 120Hz): RDP primero
        while netBuffer.count >= 8 {
            let chunkPts = netBuffer
            netBuffer = []
            let reduced = InkGeometry.simplify(chunkPts.map { CGPoint(x: Double($0.x), y: Double($0.y)) },
                                               epsilon: Self.rdpEpsilonWorld)
                .map { WorldPoint(Int32($0.x), Int32($0.y)) }
            let sid = openStrokeId!
            let interrupted = !isLiveNow
            Task { try? await channel.send(doc: .strokePoints(strokeId: sid, delta: reduced,
                                                              interrupted: interrupted),
                                           clientMsgId: UUID().uuidString) }
        }
    }

    public func samplerEnd(_ viewPt: CGPoint) {
        guard openStrokeId != nil else { return }
        if isLiveBackend {
            let end = camera.screenToWorld(viewPt, in: viewSize)
            if actualDraft.last != end { actualDraft.append(end); netBuffer.append(end) }
            flushLivePoints()
            let sid = openStrokeId!
            openStrokeId = nil
            store.retainLocal(InkStroke(id: sid, authorId: me.id, tool: tool, colorARGB: color,
                                       width: width, points: actualDraft), page: store.scene.current)
            actualDraft = []
            store.draft = []
            sendStroke(.strokeEnd(strokeId: sid))
            return
        }
        let sid = openStrokeId!
        openStrokeId = nil
        store.draft = []
        let reduced = InkGeometry.simplify(netBuffer.map { CGPoint(x: Double($0.x), y: Double($0.y)) },
                                           epsilon: Self.rdpEpsilonWorld)
            .map { WorldPoint(Int32($0.x), Int32($0.y)) }
        if !reduced.isEmpty {
            Task { try? await channel.send(doc: .strokePoints(strokeId: sid, delta: reduced,
                                                               interrupted: !isLiveNow),
                                           clientMsgId: UUID().uuidString) }
        }
        netBuffer = []
        Task { try? await channel.send(doc: .strokeEnd(strokeId: sid), clientMsgId: UUID().uuidString) }
    }

    private func sendStroke(_ event: DocEvent) {
        let previous = strokeSendTail
        let channel = channel
        let message = UUID().uuidString
        switch event {
        case .strokeBegin(let id, _, _, _, _, _, _), .strokePoints(let id, _, _), .strokeEnd(let id):
            store.trackMessage(message, strokeId: id)
        default: break
        }
        strokeSendTail = Task {
            await previous?.value
            try? await channel.send(doc: event, clientMsgId: message)
        }
    }

    private func changeLiveStroke(coalesced: [CGPoint], predicted: [CGPoint]) {
        for point in coalesced.map({ camera.screenToWorld($0, in: viewSize) }) {
            if let last = actualDraft.last,
               abs(point.x - last.x) + abs(point.y - last.y) < 2 {
                continue
            }
            actualDraft.append(point)
            netBuffer.append(point)
        }
        // Predictions are replaced each callback and never enter the network buffer.
        store.draft = actualDraft + predicted.map { camera.screenToWorld($0, in: viewSize) }
        if (!sentFirstSegment && actualDraft.count >= 2) || netBuffer.count >= 8 {
            flushLivePoints()
        } else if actualDraft.count >= 2 && !netBuffer.isEmpty && batchTimer == nil {
            batchTimer = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                self?.batchTimer = nil
                self?.flushLivePoints()
            }
        }
    }

    private func flushLivePoints() {
        batchTimer?.cancel()
        batchTimer = nil
        guard let sid = openStrokeId, !netBuffer.isEmpty else { return }
        let points = netBuffer
        netBuffer = []
        let reduced = InkGeometry.simplify(points.map { CGPoint(x: Double($0.x), y: Double($0.y)) },
                                           epsilon: Self.rdpEpsilonWorld)
            .map { WorldPoint(Int32($0.x), Int32($0.y)) }
        sentFirstSegment = true
        if BoardLatency.enabled { BoardLatency.record("flush", sid) }
        sendStroke(.strokePoints(strokeId: sid, delta: reduced, interrupted: !isLiveNow))
    }

    private var isLiveNow: Bool {
        switch phase { case .connected, .lagged, .reconnecting: return true; default: return false }
    }

    /// Herramienta texto (mockup "Tt"): commit world-space directo.
    public func commitText(_ content: String, at viewPt: CGPoint? = nil) {
        guard canDraw, !content.isEmpty else { return }
        let w = camera.screenToWorld(viewPt ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2), in: viewSize)
        strokeCounter += 1
        Task { try? await channel.send(
            doc: .textSet(TextObject(id: "t-\(me.id)-\(strokeCounter)", authorId: me.id, content: content,
                                     x: w.x, y: w.y, color: color, size: 64)),
            clientMsgId: UUID().uuidString) }
    }

    /// Borrado por tap sobre objeto (goma del mockup).
    public func eraseAt(_ viewPt: CGPoint) {
        guard canDraw else { return }
        let w = camera.screenToWorld(viewPt, in: viewSize)
        let tol: Int32 = 40
        outer: for page in store.currentPage.map({ [$0] }) ?? [] {
            for obj in page.objects {
                if case .stroke(let s) = obj, (!isInnovacion || s.authorId == me.id), (isInnovacion ? InnovacionStrokeHit.contains(s, point: w) : s.points.contains(where: {
                    abs($0.x - w.x) <= tol && abs($0.y - w.y) <= tol })) {
                    Task { try? await channel.send(doc: .erase(objectId: s.id), clientMsgId: UUID().uuidString) }
                    break outer
                }
                if case .text(let t) = obj, abs(t.x - w.x) <= 120, abs(t.y - w.y) <= 60 {
                    Task { try? await channel.send(doc: .erase(objectId: t.id), clientMsgId: UUID().uuidString) }
                    break outer
                }
            }
        }
    }

    public var draftColor: String { color }

    /// F2 DoD: el canvas propio genera los fixtures de replay de F3 (formato idéntico Android).
    public func exportRecording() -> URL? {
        let evs = store.recordedEvents.map { (ts, e) in
            #"{"ts":\#(ts),"ev":\#(DocEventCodec.encodeString(e))}"#
        }.joined(separator: ",")
        let json = #"{"sessionId":"\#(channel.sessionId)","exportedAt":\#(Int(Date().timeIntervalSince1970 * 1000)),"events":[\#(evs)]}"#
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("strokes_\(channel.sessionId)_\(Int(Date().timeIntervalSinceNow)).json")
        do { try json.data(using: .utf8)?.write(to: url); return url } catch { return nil }
    }

    /// callback legado (drag simple) → redirige al sampler
    public func onCanvasStroke(_ points: [WorldPoint], tool: ToolType) {}

    public func undo() { Task { try? await channel.send(doc: .undo(dir: .undo, targetClientMsgId: ""),
                                                        clientMsgId: UUID().uuidString) } }

    // MARK: - Páginas / presencia / QA

    public func gotoPage(_ idx: Int) {
        Task { try? await channel.send(doc: .pageOp(op: .goto, index: idx), clientMsgId: UUID().uuidString) }
    }
    public func addPage() { Task { try? await channel.send(doc: .pageOp(op: .add, index: 0), clientMsgId: UUID().uuidString) } }
    public func toggleHand() {
        guard let i = participants.firstIndex(where: { $0.userId == me.id }) else { return }
        var n = participants[i]; n.handRaised.toggle(); participants[i] = n
        Task { await channel.send(ephemeral: .presence(n)) }
    }


    public func simulateDrop() { Task { await channel.simulateLinkDrop() } }
    public func simulateRestore() { Task { await channel.simulateLinkRestore() } }

    /// Perfiles QA (plan §5.5.7): flaky = cortes de 3–8 s repetidos; túnel = 30 s; muerto = manual.
    public var flakyTask: Task<Void, Never>?
    public func dropProfile(_ kind: DropProfile) {
        flakyTask?.cancel()
        switch kind {
        case .muerto:
            Task { await channel.simulateLinkDrop() }
        case .tunel:
            Task {
                await channel.simulateLinkDrop()
                try? await Task.sleep(for: .milliseconds(30_000))
                await channel.simulateLinkRestore()
            }
        case .flaky:
            flakyTask = Task {
                for _ in 0..<6 {
                    await channel.simulateLinkDrop()
                    let ms = Int.random(in: 3_000...8_000)
                    try? await Task.sleep(for: .milliseconds(ms))
                    await channel.simulateLinkRestore()
                    try? await Task.sleep(for: .milliseconds(2_500))
                }
            }
        }
    }
    public enum DropProfile: String, CaseIterable { case flaky = "Flaky", tunel = "Túnel 30s", muerto = "Muerto" }

    public var phaseChip: (label: String, color: String) {
        switch phase {
        case .connected: return ("● vivo", "#FF10B981")
        case .lagged: return ("● lag", "#FFF59E0B")
        case .reconnecting(let a, let ms): return ("🔄 reconectando \(a) · quedan \(max(0, ms / 1000))s", "#FFF59E0B")
        case .offlineLocal: return ("🟠 sin conexión — guardando tus trazos", "#FFF59E0B")
        case .syncing: return ("⏳ sincronizando…", "#FF2563EB")
        case .expelled(let r): return ("🔴 \(r)", "#FFEF4444")
        case .rejoinClosed: return ("🔴 sesión cerrada", "#FFEF4444")
        default: return ("○", "#FF6B7280")
        }
    }

    /// ventana de dibujo hábil durante el corte: solo hasta el reclaim (ping+reclaim ms)
    public var dropWindowDrawing: Bool {
        if case .reconnecting = phase { return true }
        return false
    }

    public var teacherVideoName: String { usersById[pencil.holderId ?? "u-carlos"]?.name ?? "Profesor" }

    public var cursorsVisible: [String] { store.cursors.keys.map { $0 } }
    public func nameFor(_ uid: String) -> String { usersById[uid]?.name ?? uid }

    // MARK: F4 — llamada (MockCallEngine; F7 swap por LiveKit sin cambiar la UI)

    @Published public var callTiles: [CallTile] = []
    @Published public var micOn = false
    @Published public var camOn = false
    private let callEngine: MockCallEngine

    public var teacherWriting: String? {
        guard let h = pencil.holderId, h != me.id, usersById[h]?.role == .teacher else { return nil }
        return "\(usersById[h]!.name) está escribiendo…"
    }

    public func startCall() {
        callTilesTask.forEach { $0.cancel() }
        callTilesTask = []
        Task {
            for await tiles in callEngine.tilesPublisher { callTiles = tiles }
        }
        Task { await callEngine.join() }
    }
    private var callTilesTask: [Task<Void, Never>] = []

    func toggleMic() { Task { await callEngine.setMic(!micOn); micOn.toggle() } }
    func toggleCam() { Task { await callEngine.setCam(!camOn); camOn.toggle() } }
}
