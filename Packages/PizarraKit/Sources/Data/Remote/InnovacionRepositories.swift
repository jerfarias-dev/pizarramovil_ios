import Foundation
import Domain
import CoreKit

/// Adaptador experimental del backend Fastify. Bearer móvil aislado de Sanctum y de URLSession.shared.
private final class InnovacionNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
public actor InnovacionAPI {
    private let base: URL
    private let store: KeyValueStore
    private let session: URLSession
    private let key: String
    private var token: String?
    private var loaded = false
    public init(base: URL, store: KeyValueStore, session: URLSession? = nil) {
        self.base = base; self.store = store
        key = "innovacion.token." + base.absoluteString
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        self.session = session ?? URLSession(configuration: config, delegate: InnovacionNoRedirect(), delegateQueue: nil)
    }
    public func request(_ path: String, method: String = "GET", body: [String: Any]? = nil,
                        remember: Bool? = nil) async throws -> Data {
        if !loaded { token = await store.get(key); loaded = true }
        var req = URLRequest(url: base.appendingPathComponent(path), timeoutInterval: 15)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("mobile", forHTTPHeaderField: "X-Client")
        if let token { req.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse else { throw AppError(.netOffline, message: "Sin respuesta del servidor") }
        guard (200...299).contains(http.statusCode) else {
            if http.statusCode == 401 { await clear() }
            let error = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let detail = error?["error"] as? [String: Any]
            throw AppError(http.statusCode == 401 ? .unauthorized : .generic,
                           message: error?["message"] as? String ?? detail?["message"] as? String ?? "HTTP \(http.statusCode)", retryable: false)
        }
        if let remember {
            struct Login: Decodable { struct Body: Decodable { let token: String }; let data: Body }
            let value = try JSONDecoder().decode(Login.self, from: data).data.token
            guard !value.isEmpty else { throw AppError(.unauthorized, message: "El servidor no entregó un token móvil") }
            token = value
            await store.set(remember ? token : nil, forKey: key)
        }
        return data
    }
    public func socketRequest(classroomID: String, origin: String?) async throws -> URLRequest {
        if !loaded { token = await store.get(key); loaded = true }
        guard let token else { throw AppError(.unauthorized, message: "Inicia sesión antes de entrar al aula") }
        var parts = URLComponents(url: base.appendingPathComponent("api/classrooms/\(classroomID)/ws"), resolvingAgainstBaseURL: false)!
        parts.scheme = base.scheme == "https" ? "wss" : "ws"
        var request = URLRequest(url: parts.url!, timeoutInterval: 15)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("mobile", forHTTPHeaderField: "X-Client")
        if let origin { request.setValue(origin, forHTTPHeaderField: "Origin") }
        return request
    }
    public func clear() async { token = nil; loaded = true; await store.set(nil, forKey: key) }
}

struct InnovacionUser: Decodable {
    let id: String, name: String, email: String, role: String
    func domain() throws -> User {
        let mapped: Role
        switch role { case "alumno": mapped = .student; case "profesor": mapped = .teacher
        case "admin": mapped = .admin
        default: throw AppError(.generic, message: "Rol no compatible: \(role)") }
        return User(id: id, name: name, role: mapped, email: email,
                    avatar: name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined(), colorARGB: "#FF2563EB")
    }
}
private struct InnovacionUserResponse: Decodable {
    struct Body: Decodable { let user: InnovacionUser }
    let data: Body
}
public actor InnovacionAuthRepository: AuthRepository, RegistrationRepository, AccountDeletionRepository {
    private let api: InnovacionAPI
    public init(api: InnovacionAPI) { self.api = api }

    /// Alta de alumno. El backend valida usuario/correo únicos y devuelve el token móvil.
    public func register(name: String, username: String, email: String,
                         password: String, remember: Bool) async throws -> User {
        let data = try await api.request("api/auth/register", method: "POST",
                                         body: ["name": name, "username": username,
                                                "email": email, "password": password],
                                         remember: remember)
        return try JSONDecoder().decode(InnovacionUserResponse.self, from: data).data.user.domain()
    }

    /// Borra la cuenta en el servidor y descarta el token local. El servidor responde 409
    /// si la cuenta administra grupos/clases y debe pasar por soporte.
    public func deleteAccount() async throws {
        do {
            _ = try await api.request("api/profile/me", method: "DELETE")
        } catch {
            if let appError = error as? AppError, appError.kind == .unauthorized { await api.clear() }
            throw error
        }
        await api.clear()
    }
    public func login(user: String, password: String, remember: Bool) async throws -> User {
        let data = try await api.request("api/auth/login", method: "POST",
                                       body: ["login": user, "password": password, "remember": remember], remember: remember)
        return try JSONDecoder().decode(InnovacionUserResponse.self, from: data).data.user.domain()
    }
    public func resumeSession() async -> User? {
        guard let data = try? await api.request("api/auth/me") else { return nil }
        return try? JSONDecoder().decode(InnovacionUserResponse.self, from: data).data.user.domain()
    }
    public func logout() async { _ = try? await api.request("api/auth/logout", method: "POST"); await api.clear() }
}

struct InnovacionSession: Decodable {
    struct Teacher: Decodable { let id: String, name: String }
    let id: String, classroomId: String, subjectCode: String, subjectName: String, startedAt: String
    let teacher: Teacher
    let studentCapacity: Int, connectedStudents: Int
    var course: ClassCourse { ClassCourse(id: classroomId, title: subjectName, teacherId: teacher.id,
        semester: subjectCode, progressByStudent: [:], isLive: true, nextAt: nil) }
    private var date: Date {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: startedAt) ?? ISO8601DateFormatter().date(from: startedAt) ?? Date()
    }
    var domain: LiveSession { LiveSession(id: id, classId: classroomId,
        startedAt: date, code: subjectCode, status: .live,
        pencil: PencilState(), participants: [], countConnected: connectedStudents,
        countLimit: studentCapacity, grace: .default) }
}
private struct InnovacionSessionResponse: Decodable {
    struct Body: Decodable { let session: InnovacionSession }
    let data: Body
}
public actor InnovacionClassRepository: ClassRepository {
    private let api: InnovacionAPI
    private let classroomIDs: [String]
    private var knownUsers: [User] = []
    public init(api: InnovacionAPI, classroomIDs: [String]) { self.api = api; self.classroomIDs = classroomIDs }
    private func fetch(_ id: String) async throws -> InnovacionSession {
        guard UUID(uuidString: id) != nil else { throw AppError(.generic, message: "Se requiere el UUID real del aula") }
        let data = try await api.request("api/classrooms/\(id)/session")
        return try JSONDecoder().decode(InnovacionSessionResponse.self, from: data).data.session
    }
    public func classes(for user: User) async throws -> [ClassCourse] {
        knownUsers = [user]
        let ids: [String]
        if classroomIDs.isEmpty {
            struct Catalog: Decodable {
                struct Body: Decodable { let classrooms: [Room] }
                struct Room: Decodable { let id: String; let liveSession: Live? }
                struct Live: Decodable { let id: String }
                let data: Body
            }
            let response = try await api.request("api/classrooms")
            ids = try JSONDecoder().decode(Catalog.self, from: response).data.classrooms
                .filter { $0.liveSession != nil }.map(\.id)
        } else { ids = classroomIDs }
        var result: [ClassCourse] = []
        for id in ids {
            let s = try await fetch(id)
            if !knownUsers.contains(where: { $0.id == s.teacher.id }) {
                knownUsers.append(User(id: s.teacher.id, name: s.teacher.name, role: .teacher, email: "", avatar: "", colorARGB: "#FF2563EB"))
            }
            result.append(s.course)
        }
        return result
    }
    public func session(for classId: String) async throws -> LiveSession { try await fetch(classId).domain }
    public func users() async throws -> [User] { knownUsers }
    public func teacherClasses(_ teacherId: String) async throws -> [ClassCourse] {
        let data = try await api.request("api/auth/me")
        let user = try JSONDecoder().decode(InnovacionUserResponse.self, from: data).data.user.domain()
        return try await classes(for: user).filter { $0.teacherId == teacherId }
    }
}
