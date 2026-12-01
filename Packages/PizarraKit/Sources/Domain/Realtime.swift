import Foundation
import CoreKit

// MARK: - Tipos de realtime (espejo contract/asyncapi.yaml v0.3)

/// Eventos del canal `doc` (confiable, secuenciado por servidor). Codable: se persiste en cola offline.
public enum DocEvent: Codable, Equatable, Sendable {
    case strokeBegin(strokeId: String, authorId: String, tool: ToolType, color: String,
                     width: Double, page: Int, start: WorldPoint)
    case strokePoints(strokeId: String, delta: [WorldPoint], interrupted: Bool)
    case strokeEnd(strokeId: String)
    case textSet(TextObject)
    case erase(objectId: String)
    case pageOp(op: PageOpKind, index: Int)
    case undo(dir: UndoKind, targetClientMsgId: String)
    case snapshot(BoardScene)

    public enum PageOpKind: String, Codable, Sendable, Equatable { case add, delete, goto }
    public enum UndoKind: String, Codable, Sendable, Equatable { case undo, redo }
}

/// Eventos del canal `ephemeral` (best-effort, último-valor-gana).
public enum EphemeralEvent: Sendable, Equatable {
    case cursorMove(userId: String, point: WorldPoint, tMs: Int64)
    case presence(ParticipantPresence)
    case reaction(userId: String, emoji: String)
    case reconnecting(userId: String, sinceMs: Int64?)
}

/// Eventos del canal `control`.
public enum ControlEvent: Sendable, Equatable {
    case join(userId: String)
    case leave(userId: String)
    case pencilTake(userId: String)
    case pencilRelease(userId: String)
    case pencilRenew(userId: String)
    case pencilGrant(userId: String, targetUserId: String)   // maestro
    case pencilRevoke(userId: String, targetUserId: String)  // maestro
    case sessionEnd(userId: String)  // F5: maestro finaliza (contract v0.4)
    case resume(lastAckedSeq: Int64)
}

/// Lo que el "servidor" (hoy el mock, mañana el WS real) emite a los clientes.
public enum ServerEvent: Sendable, Equatable {
    case doc(seq: Int64, DocEvent, authorId: String)
    case ephemeral(EphemeralEvent)
    case pencil(PencilState, note: String?)
    case ack(ackedSeq: Int64, ackedClientMsgIds: [String])
    case opRejected(code: AppError.Kind, targetClientMsgId: String)
    case phase(ConnectionPhase)
    case sessionStatus(LiveSession.Status)
    case resumeAck(baseSeq: Int64)
    case snapshotReceived(BoardScene)
    /// Objeto canónico recibido del backend Innovación; no se publica en el contrato v0.4.
    case objectUpsert(SceneObject)
}

// MARK: - Fases de conexión (plan §5.5.4)

public enum ConnectionPhase: Equatable, Sendable {
    case idle
    case connecting
    case connected
    case lagged(p95Ms: Int64)
    case reconnecting(attempt: Int, msRemaining: Int64)
    case offlineLocal
    case syncing
    case expelled(reason: String)
    case rejoinClosed
}

// MARK: - Frontera Mock ↔ Real (R1/R2 del plan)

/// El board engine y las ViewModels SOLO conocen esta interfaz.
/// `MockRealtimeChannel` (SimulatedRoomBus) la implementa hoy;
/// `WebSocketChannel` (F7) la implementará contra el backend real.
public protocol RealtimeChannel: Sendable {
    var sessionId: String { get }
    var me: User { get }
    func events() -> AsyncStream<ServerEvent>
    func send(doc: DocEvent, clientMsgId: String) async throws
    func send(ephemeral: EphemeralEvent) async
    func send(control: ControlEvent) async throws
    /// QA/debug: simular caída/restauración de enlace (Panel QA F3)
    func simulateLinkDrop() async
    func simulateLinkRestore() async
}

// MARK: - Repositorios (R1: hoy Mock, F7 Real)

public protocol AuthRepository: Sendable {
    func login(user: String, password: String, remember: Bool) async throws -> User
    func resumeSession() async -> User?
    func logout() async
}

/// Alta pública de alumnos contra el backend Innovación. El servidor fija el rol `alumno`.
public protocol RegistrationRepository: Sendable {
    func register(name: String, username: String, email: String,
                  password: String, remember: Bool) async throws -> User
}

/// Eliminación de la cuenta desde la app (Apple 5.1.1(v) / Google Play).
/// Solo lo implementan los repositorios conectados a un backend real.
public protocol AccountDeletionRepository: Sendable {
    func deleteAccount() async throws
}

public protocol ClassRepository: Sendable {
    func classes(for user: User) async throws -> [ClassCourse]
    func session(for classId: String) async throws -> LiveSession
    func users() async throws -> [User]
    func teacherClasses(_ teacherId: String) async throws -> [ClassCourse]
}

// MARK: - Cola offline durable (plan §5.5.3)

public struct QueuedDoc: Codable, Equatable, Sendable {
    public let clientMsgId: String
    public let ts: Int64
    public let encoded: String   // DocEvent serializado (formato interno del queue, no wire)
    public init(clientMsgId: String, ts: Int64, encoded: String) {
        self.clientMsgId = clientMsgId; self.ts = ts; self.encoded = encoded
    }
}

public protocol OfflineQueue: Sendable {
    func enqueue(_ item: QueuedDoc) async throws   /// throws .queueFull
    func items() async -> [QueuedDoc]
    func purge(ids: Set<String>) async
    func count() async -> Int
}
