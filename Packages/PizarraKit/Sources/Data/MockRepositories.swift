import Foundation
import Domain
import CoreKit

/// Login demo: coincide con fixtures (email/matrícula + pass "demo123" o cualquier ≥4 chars).
/// En F7 esto se reemplaza por POST /v1/auth/login + refresh (misma interface).
public actor MockAuthRepository: AuthRepository {
    private let store: KeyValueStore
    private static let keyUser = "auth.user.id"

    public init(store: KeyValueStore) { self.store = store }

    public func login(user: String, password: String, remember: Bool) async throws -> User {
        try await Task.sleep(for: .milliseconds(450)) // latencia simulada
        let needle = user.trimmingCharacters(in: .whitespaces).lowercased()
        guard let found = try Fixtures.users().first(where: {
            $0.email.lowercased() == needle || $0.matricula?.lowercased() == needle
        }) else {
            throw AppError(.unauthorized, message: "Usuario o correo institucional no reconocido")
        }
        guard found.role != .admin else {
            throw AppError(.unauthorized, message: "El administrador usa la plataforma web", retryable: false)
        }
        guard password.count >= 4 else {
            throw AppError(.unauthorized, message: "Contraseña demasiado corta")
        }
        if remember { await store.set(found.id, forKey: Self.keyUser) }
        else { await store.set(nil, forKey: Self.keyUser) }
        return found
    }

    public func resumeSession() async -> User? {
        guard let id = await store.get(Self.keyUser) else { return nil }
        return try? Fixtures.users().first { $0.id == id }
    }

    public func logout() async { await store.set(nil, forKey: Self.keyUser) }
}

public actor MockClassRepository: ClassRepository {
    public init() {}

    public func users() async throws -> [User] { try Fixtures.users() }

    public func classes(for user: User) async throws -> [ClassCourse] {
        try await Task.sleep(for: .milliseconds(300))
        let all = try Fixtures.classes()
        switch user.role {
        case .student: return all   // demo: el alumno ve las 4 del mockup
        case .teacher: return all.filter { $0.teacherId == user.id }
        case .admin: return []
        }
    }

    public func teacherClasses(_ teacherId: String) async throws -> [ClassCourse] {
        try Fixtures.classes().filter { $0.teacherId == teacherId }
    }

    public func session(for classId: String) async throws -> LiveSession {
        try await Task.sleep(for: .milliseconds(300))
        guard let s = try Fixtures.liveSessions().first(where: { $0.classId == classId }) else {
            throw AppError(.notFound, message: "No hay sesión en vivo para \(classId)")
        }
        return s
    }
}
