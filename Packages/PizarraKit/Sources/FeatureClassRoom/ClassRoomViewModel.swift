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
    @Published public var showParticipants = false

    public let store: SceneStore
    public let camera = Camera()
    private let channel: any RealtimeChannel
    public let me: User
    public var meId: String { me.id }
    private var strokeCounter = 0
    private var openPreviewId: String?
    private var eventTask: Task<Void, Never>?

    public init(channel: any RealtimeChannel, store: SceneStore, users: [User],
                session: LiveSession) {
        self.channel = channel; self.store = store; self.me = channel.me
        self.usersById = Dictionary(uniqueKeysWithValues: users.map { ($0.id, $0) })
        self.participants = session.participants
        eventTask = Task { [weak self] in await self?.consume(channel.events()) }
    }

    deinit { eventTask?.cancel() }

    private func consume(_ stream: AsyncStream<ServerEvent>) async {
        for await ev in stream {
            store.apply(ev)
            switch ev {
            case .pencil(let p, let note):
                pencil = p
                if let note { toast = note }
            case .phase(let p):
                phase = p
            case .doc(_, let e, let author):
                if case .pageOp(.goto, let idx) = e, author != me.id {
                    toast = "El docente cambió a página \(idx)"
                }
            case .opRejected(_, let clientId):
                store.rejectPreview(strokeId: openPreviewId ?? clientId)
                toast = "Ya no tienes el lápiz"
            case .ephemeral(.presence(let p)):
                if let i = participants.firstIndex(where: { $0.userId == p.userId }) {
                    participants[i] = p
                }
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
        let live: Bool
        switch phase {
        case .connected, .lagged, .reconnecting: live = true // cola local en reconnecting (D-Offline-1)
        default: live = false
        }
        return live && pencil.holderId == me.id
    }
    public var iHold: Bool { pencil.holderId == me.id }
    public var isTeacher: Bool { me.role == .teacher }
    public var holderName: String {
        pencil.holderId.flatMap { usersById[$0]?.name ?? $0 } ?? "Libre"
    }

    public func takePencil() { Task { try? await channel.send(control: .pencilTake(userId: me.id)) } }
    public func releasePencil() { Task { try? await channel.send(control: .pencilRelease(userId: me.id)) } }
    public func grantPencil(to uid: String) { Task { try? await channel.send(control: .pencilGrant(userId: me.id, targetUserId: uid)) } }
    public func revokePencil(_ uid: String) { Task { try? await channel.send(control: .pencilRevoke(userId: me.id, targetUserId: uid)) } }

    // MARK: - Dibujo

    /// callback de InkCanvasView: convierte puntos locales en events del contrato.
    public func onCanvasStroke(_ points: [WorldPoint], tool: ToolType) {
        guard canDraw, let first = points.first else { return }
        strokeCounter += 1
        let sid = "s-\(me.id)-\(strokeCounter)"
        openPreviewId = sid
        Task {
            try? await channel.send(doc: .strokeBegin(strokeId: sid, authorId: me.id, tool: tool,
                                                      color: color, width: width,
                                                      page: store.scene.current, start: first),
                                    clientMsgId: UUID().uuidString)
            // en producción (F2) los deltas salen del muestreo coalesced a ~30Hz;
            // F0 envía por lotes de 8 para mantener la semántica:
            var i = 1
            while i < points.count {
                let chunk = Array(points[i..<min(i + 8, points.count)])
                try? await channel.send(doc: .strokePoints(strokeId: sid, delta: chunk,
                                                           interrupted: false),
                                        clientMsgId: UUID().uuidString)
                i += 8
            }
            try? await channel.send(doc: .strokeEnd(strokeId: sid), clientMsgId: UUID().uuidString)
        }
    }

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
    public func toggleMic() {
        guard let i = participants.firstIndex(where: { $0.userId == me.id }) else { return }
        var n = participants[i]; n.micOn.toggle(); participants[i] = n
        Task { await channel.send(ephemeral: .presence(n)) }
    }

    public func simulateDrop() { Task { await channel.simulateLinkDrop() } }
    public func simulateRestore() { Task { await channel.simulateLinkRestore() } }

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
}
