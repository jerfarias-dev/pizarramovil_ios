import Foundation
import Domain
import CoreKit

/// Wire DTOs compartidos (el JSON del backend usa las mismas claves que los fixtures).
struct WireUser: Decodable {
    let id: String, name: String, role: String, email: String, avatar: String, colorARGB: String
    let matricula: String?
    let group: String?
    func toDomain() -> User {
        User(id: id, name: name, role: Role(rawValue: role) ?? .student,
             matricula: matricula, email: email, avatar: avatar, colorARGB: colorARGB, group: group)
    }
}

/// Repos HTTP contra el backend propio (Node, contrato v0.4).
/// Misma interface que los mocks: al existir Laravel/Reverb solo cambia la URL base
/// y la forma del login (ver contract/REVERB_MAPPING.md §7).
public actor HttpAuthRepository: AuthRepository, RegistrationRepository {
    private let base: URL
    private let store: KeyValueStore
    private static let kToken = "auth.token"
    private static let kUser = "auth.user.id"

    public init(base: URL, store: KeyValueStore) { self.base = base; self.store = store }
    public static func tokenKey() -> String { kToken }
    public static func readToken(store: KeyValueStore) async -> String? { await store.get(kToken) }

    public func login(user: String, password: String, remember: Bool) async throws -> User {
        try await authenticate("api/login", payload: ["email": user, "password": password],
                               remember: remember)
    }

    public func register(name: String, email: String, matricula: String?, password: String,
                         role: Role, remember: Bool) async throws -> User {
        var payload = ["name": name, "email": email, "password": password, "role": role.rawValue]
        payload["matricula"] = matricula
        return try await authenticate("api/register", payload: payload, remember: remember)
    }

    private func authenticate(_ path: String, payload: [String: String], remember: Bool) async throws -> User {
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw AppError(.generic, message: "sin respuesta") }
        guard (200...299).contains(http.statusCode) else {
            let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let errors = body?["errors"] as? [String: [String]]
            let firstError = ["name", "email", "matricula", "password", "role"]
                .compactMap { errors?[$0]?.first }.first
            let msg = firstError ?? body?["error"] as? String ?? "HTTP \(http.statusCode)"
            throw AppError(http.statusCode == 401 ? .unauthorized : .generic, message: msg, retryable: false)
        }
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = obj["token"] as? String,
              let uObj = obj["user"],
              let uData = try? JSONSerialization.data(withJSONObject: uObj),
              let u = try? JSONDecoder().decode(WireUser.self, from: uData)
        else { throw AppError(.generic, message: "respuesta de autenticación inválida") }
        await store.set(token, forKey: Self.kToken)
        await store.set(remember ? u.id : nil, forKey: Self.kUser)
        return u.toDomain()
    }

    public func resumeSession() async -> User? {
        guard let id = await store.get(Self.kUser), let _ = await store.get(Self.kToken) else { return nil }
        let repo = HttpClassRepository(base: base) { [store] in await store.get(Self.kToken) }
        return try? await repo.users().first { $0.id == id }
    }

    public func logout() async {
        await store.set(nil, forKey: Self.kToken)
        await store.set(nil, forKey: Self.kUser)
    }
}

public actor HttpClassRepository: ClassRepository {
    private let base: URL
    private let tokenProvider: @Sendable () async -> String?

    public init(base: URL, tokenProvider: @escaping @Sendable () async -> String? = { nil }) {
        self.base = base; self.tokenProvider = tokenProvider
    }

    private func getJSON(_ path: String) async throws -> Any {
        var req = URLRequest(url: base.appendingPathComponent(path))
        if let t = await tokenProvider() { req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw AppError(.netOffline, message: "GET /\(path) falló")
        }
        return try JSONSerialization.jsonObject(with: data)
    }

    public func users() async throws -> [User] {
        let data = try JSONSerialization.data(withJSONObject: try await getJSON("api/users"))
        return try JSONDecoder().decode([WireUser].self, from: data).map { $0.toDomain() }
    }

    public func classes(for user: User) async throws -> [ClassCourse] {
        struct WireClass: Decodable {
            let id: String, title: String, teacherId: String, semester: String
            let progressByStudent: [String: Double]
            let isLive: Bool
            let nextAt: String?
            func toDomain() -> ClassCourse {
                ClassCourse(id: id, title: title, teacherId: teacherId, semester: semester,
                            progressByStudent: progressByStudent, isLive: isLive,
                            nextAt: nextAt.flatMap {
                                let f = ISO8601DateFormatter(); f.timeZone = TimeZone(identifier: "UTC")
                                return f.date(from: $0)
                            })
            }
        }
        let data = try JSONSerialization.data(withJSONObject: try await getJSON("api/classes"))
        return try JSONDecoder().decode([WireClass].self, from: data).map { $0.toDomain() }
    }

    public func teacherClasses(_ teacherId: String) async throws -> [ClassCourse] {
        let fake = User(id: teacherId, name: "", role: .teacher, email: "", avatar: "", colorARGB: "#FF000000")
        return try await classes(for: fake)
    }

    public func session(for classId: String) async throws -> LiveSession {
        let obj = try await getJSON("api/sessions/\(classId)")
        struct WireSession: Decodable {
            struct P: Decodable { let userId: String; let micOn: Bool; let camOn: Bool; let handRaised: Bool; let inCall: Bool }
            struct Pen: Decodable { let holderId: String?; let leaseExpiresAt: Int64?; let leaseEpoch: Int }
            let id: String, classId: String, startedAt: String, code: String
            let status: String
            let pencil: Pen
            let participants: [P]
            let countConnected: Int, countLimit: Int
            let grace: GraceConfig
        }
        let data = try JSONSerialization.data(withJSONObject: obj)
        let w = try JSONDecoder().decode(WireSession.self, from: data)
        return LiveSession(
            id: w.id, classId: w.classId,
            startedAt: { let f = ISO8601DateFormatter(); f.timeZone = TimeZone(identifier: "UTC")
                return f.date(from: w.startedAt) ?? Date() }(),
            code: w.code, status: LiveSession.Status(rawValue: w.status) ?? .live,
            pencil: PencilState(holderId: w.pencil.holderId, leaseExpiresAt: w.pencil.leaseExpiresAt,
                                leaseEpoch: w.pencil.leaseEpoch),
            participants: w.participants.map {
                ParticipantPresence(userId: $0.userId, micOn: $0.micOn, camOn: $0.camOn,
                                    handRaised: $0.handRaised, inCall: $0.inCall) },
            countConnected: w.countConnected, countLimit: w.countLimit, grace: w.grace)
    }

    /// escena persistida por el backend (si existe) — el backend manda snapshot inicial igualmente;
    /// esto se usa para render inmediato optimista al entrar.
    public func persistedScene(sid: String) async -> BoardScene? {
        guard let obj = try? await getJSON("api/sessions/\(sid)/scene"),
              let ev = WSWire.decode(["v": 1, "ch": "doc", "type": "snapshot",
                                      "d": obj, "seq": 0, "c": "server"])
        else { return nil }
        if case .doc(_, .snapshot(let s), _) = ev { return s }
        return nil
    }
}
