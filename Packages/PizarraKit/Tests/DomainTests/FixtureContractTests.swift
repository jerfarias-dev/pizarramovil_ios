import XCTest
@testable import Domain
@testable import Data

/// B1 (QA 25/11): los fixtures son la única fuente de verdad multi-plataforma.
/// Si una clave obligatoria cambia de nombre sin actualizar loaders, este test rompe el CI.
final class FixtureContractTests: XCTestCase {
    func testUsersHaveColorArgbAndRoles() throws {
        let users = try Fixtures.users()
        XCTAssertGreaterThanOrEqual(users.count, 6)
        for u in users {
            XCTAssertTrue(u.colorARGB.hasPrefix("#FF"), "colorARGB inválido en \(u.id): \(u.colorARGB)")
            XCTAssertFalse(u.email.isEmpty)
        }
        XCTAssertNotNil(users.first { $0.role == .teacher })
        XCTAssertNotNil(users.first { $0.role == .student })
    }

    func testSessionAndGraceComplete() throws {
        let sessions = try Fixtures.liveSessions()
        let ses = try XCTUnwrap(sessions.first { $0.classId == "MAT-101" })
        XCTAssertEqual(ses.status, .live)
        XCTAssertEqual(ses.grace.ladderMs, [500, 1_000, 2_000, 4_000, 8_000, 8_000, 8_000])
        XCTAssertGreaterThan(ses.grace.rosterGraceMs, 0)
        XCTAssertNotNil(ses.pencil.holderId, "el fixture arranca con lápiz en el docente")
    }

    func testSceneParsesWorldPoints() throws {
        let scene = try Fixtures.loadScene()
        XCTAssertEqual(scene.current, 1)
        XCTAssertEqual(scene.pages.count, 5)
        let strokes = scene.pages[0].objects.compactMap { o -> InkStroke? in
            if case .stroke(let s) = o { return s }; return nil
        }
        XCTAssertGreaterThanOrEqual(strokes.count, 5)
        for s in strokes {
            XCTAssertTrue(s.colorARGB.hasPrefix("#FF"))
            for p in s.points {
                XCTAssertTrue((-2048...4096).contains(p.x) && (-1152...2304).contains(p.y),
                              "punto fuera de world space: \(p)")
            }
        }
    }
}
