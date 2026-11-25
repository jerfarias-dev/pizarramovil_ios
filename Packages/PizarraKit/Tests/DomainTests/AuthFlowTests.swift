import XCTest
@testable import Domain
@testable import Data
@testable import CoreKit

/// Repro del bug B5 (login congelado): completa el login con deadline de 5 s.
final class AuthFlowTests: XCTestCase {
    func testLoginCompletes() async throws {
        let store = UserDefaultsStore(suite: "pizarra.test.\(UUID().uuidString)")
        let auth = MockAuthRepository(store: store)
        let start = Date()

        let outcome: Result<User, Error> = await withTaskGroup(of: Result<User, Error>.self) { g in
            g.addTask {
                do {
                    let u = try await auth.login(user: "22003456@uveg.edu.mx",
                                                 password: "demo1234", remember: true)
                    return .success(u)
                } catch {
                    return .failure(error)
                }
            }
            g.addTask {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                return .failure(AppError(.generic, message: "TIMEOUT 5s: login colgado", retryable: false))
            }
            let first = await g.next()!
            g.cancelAll()
            return first
        }

        let elapsed = Date().timeIntervalSince(start)
        switch outcome {
        case .success(let u):
            XCTAssertEqual(u.id, "u-ana")
            XCTAssertLessThan(elapsed, 4.0, "login tardó \(elapsed)s")
        case .failure(let e):
            XCTFail("login falló/colgó tras \(String(format: "%.1f", elapsed))s: \(e.localizedDescription)")
        }
    }

    func testFixturesUsersFast() throws {
        let t0 = Date()
        let users = try Fixtures.users()
        let ms = Date().timeIntervalSince(t0) * 1000
        XCTAssertGreaterThan(users.count, 5)
        XCTAssertLessThan(ms, 500, "Fixtures.users() tardó \(ms)ms")
    }
}
