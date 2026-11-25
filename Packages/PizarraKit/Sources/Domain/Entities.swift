import Foundation

// MARK: - Entidades de dominio (espejo contract/fixtures/classes.json)

public enum Role: String, Codable, Sendable, CaseIterable, Equatable {
    case student, teacher, admin
}

public struct User: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let role: Role
    public let matricula: String?
    public let email: String
    public let avatar: String
    public let colorARGB: String
    public let group: String?

    public init(id: String, name: String, role: Role, matricula: String? = nil,
                email: String, avatar: String, colorARGB: String, group: String? = nil) {
        self.id = id; self.name = name; self.role = role; self.matricula = matricula
        self.email = email; self.avatar = avatar; self.colorARGB = colorARGB; self.group = group
    }
}

public struct ClassCourse: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let teacherId: String
    public let semester: String
    public let progressByStudent: [String: Double]
    public let isLive: Bool
    public let nextAt: Date?

    public init(id: String, title: String, teacherId: String, semester: String,
                progressByStudent: [String: Double], isLive: Bool, nextAt: Date?) {
        self.id = id; self.title = title; self.teacherId = teacherId; self.semester = semester
        self.progressByStudent = progressByStudent; self.isLive = isLive; self.nextAt = nextAt
    }
}

public struct ParticipantPresence: Codable, Equatable, Sendable {
    public let userId: String
    public var micOn: Bool
    public var camOn: Bool
    public var handRaised: Bool
    public var inCall: Bool
    /// nil = conectado; no-nil = desde cuándo está "reconnecting" (plan §5.5.4)
    public var reconnectingSinceMs: Int64?

    public init(userId: String, micOn: Bool, camOn: Bool, handRaised: Bool,
                inCall: Bool, reconnectingSinceMs: Int64? = nil) {
        self.userId = userId; self.micOn = micOn; self.camOn = camOn
        self.handRaised = handRaised; self.inCall = inCall
        self.reconnectingSinceMs = reconnectingSinceMs
    }
}

/// Parámetros de gracia offline (asyncapi session.grace).
public struct GraceConfig: Codable, Equatable, Sendable {
    public let pingTimeoutMs: Int64
    public let reclaimPencilMs: Int64
    public let rosterGraceMs: Int64
    public let rejoinWindowMs: Int64
    public let retentionMs: Int64
    public let ladderMs: [Int64]
    public let jitter: Double

    public init(pingTimeoutMs: Int64, reclaimPencilMs: Int64, rosterGraceMs: Int64,
                rejoinWindowMs: Int64, retentionMs: Int64, ladderMs: [Int64], jitter: Double) {
        self.pingTimeoutMs = pingTimeoutMs; self.reclaimPencilMs = reclaimPencilMs
        self.rosterGraceMs = rosterGraceMs; self.rejoinWindowMs = rejoinWindowMs
        self.retentionMs = retentionMs; self.ladderMs = ladderMs; self.jitter = jitter
    }

    public static let `default` = GraceConfig(
        pingTimeoutMs: 12_000, reclaimPencilMs: 15_000, rosterGraceMs: 60_000,
        rejoinWindowMs: 900_000, retentionMs: 300_000,
        ladderMs: [500, 1_000, 2_000, 4_000, 8_000, 8_000, 8_000], jitter: 0.2)
}

public struct LiveSession: Codable, Identifiable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable { case live, paused, ended }
    public let id: String
    public let classId: String
    public let startedAt: Date
    public let code: String
    public var status: Status
    public var pencil: PencilState
    public var participants: [ParticipantPresence]
    public let countConnected: Int
    public let countLimit: Int
    public let grace: GraceConfig

    public init(id: String, classId: String, startedAt: Date, code: String, status: Status,
                pencil: PencilState, participants: [ParticipantPresence],
                countConnected: Int, countLimit: Int, grace: GraceConfig) {
        self.id = id; self.classId = classId; self.startedAt = startedAt; self.code = code
        self.status = status; self.pencil = pencil; self.participants = participants
        self.countConnected = countConnected; self.countLimit = countLimit; self.grace = grace
    }
}

// MARK: - Lápiz (asyncapi PencilState)

public struct PencilState: Codable, Equatable, Sendable {
    public var holderId: String?
    public var leaseExpiresAt: Int64?
    public var leaseEpoch: Int
    /// cola de solicitudes (default OFF v0, D1)
    public var queue: [String]

    public init(holderId: String? = nil, leaseExpiresAt: Int64? = nil,
                leaseEpoch: Int = 0, queue: [String] = []) {
        self.holderId = holderId; self.leaseExpiresAt = leaseExpiresAt
        self.leaseEpoch = leaseEpoch; self.queue = queue
    }

    public var isFree: Bool { holderId == nil }
    public func heldBy(_ userId: String) -> Bool { holderId == userId }
}
