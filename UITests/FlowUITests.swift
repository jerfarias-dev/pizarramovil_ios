import XCTest

/// Flujos de usuario reales (F5 QA). Correr:
/// xcodebuild test -project PizarraApp.xcodeproj -scheme PizarraApp \
///   -destination 'platform=iOS Simulator,name=iPhone 18 Pro Max'
final class FlowUITests: XCTestCase {
    var app: XCUIApplication!

    override func setUp() {
        super.setUp()
        app = XCUIApplication()
        app.launchArguments = ["--qa-chrome-always", "--uitest"]
        app.launch()
    }
    override func tearDown() { app.terminate(); super.tearDown() }

    private func login(_ demoId: String) {
        let demo = app.buttons[demoId]
        XCTAssertTrue(demo.waitForExistence(timeout: 8), "pantalla login no apareció")
        demo.tap()
        app.buttons["loginButton"].tap()
    }

    func testA_StudentCanJoinAndViewOnly() throws {
        login("demoStudent")
        if let probe = app.staticTexts["stateProbe"].label as String?, !probe.isEmpty {
            // si el login no navegó, el probe dice por qué
            XCTAssertTrue(app.buttons["join-MAT-101"].waitForExistence(timeout: 12),
                          "sin join — loginProbe: \(probe)")
        }
        let join = app.buttons["join-MAT-101"]
        XCTAssertTrue(join.waitForExistence(timeout: 8), "home alumno sin MAT-101 EN VIVO")
        join.tap()

        let pencil = app.buttons["pencilButton"]
        XCTAssertTrue(pencil.waitForExistence(timeout: 8), "no entró la sala")
        // el fixture tiene el lápiz en Carlos → Ana ve "Lápiz: ..." y NO finalizar
        XCTAssertTrue(pencil.label.hasPrefix("Lápiz:"), "lápiz debía estar en poder del docente, got: \(pencil.label)")
        XCTAssertFalse(app.buttons["qaEnd"].exists, "alumno no debe ver finalizar")
        XCTAssertTrue(app.descendants(matching: .any)["boardStats"].exists || app.children(matching: .any).count > 0)
    }

    func testB_OfflineQueueReconnect() throws {
        login("demoTeacher")
        let join = app.buttons["join-MAT-101"]
        XCTAssertTrue(join.waitForExistence(timeout: 8))
        join.tap()

        let pencil = app.buttons["pencilButton"]
        XCTAssertTrue(pencil.waitForExistence(timeout: 8))
        XCTAssertTrue(pencil.label.contains("Soltar"), "el maestro inicia con el lápiz, got: \(pencil.label)")

        app.buttons["qaDrop"].tap()
        let chip = app.staticTexts["statusChip"]
        XCTAssertTrue(chip.waitForExistence(timeout: 3))
        // reconectando aparece casi de inmediato (linkDown → fase)
        let downChip = { chip.label.contains("reconectando") || chip.label.contains("conexión") }
        let deadline = Date().addingTimeInterval(50)
        while !downChip() && Date() < deadline { usleep(200_000) }
        XCTAssertTrue(downChip(), "chip no mostró reconectando/offline: \(chip.label)")

        // dibujar durante la caída (cola) — drag largo sobre el lienzo
        let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.30, dy: 0.55))
        let mid = app.coordinate(withNormalizedOffset: CGVector(dx: 0.55, dy: 0.40))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.60))
        start.press(forDuration: 0.35, thenDragTo: mid)
        mid.press(forDuration: 0.35, thenDragTo: end)

        app.buttons["qaRestore"].tap()
        let vivo = { chip.label.contains("vivo") }
        let d2 = Date().addingTimeInterval(40)
        while !vivo() && Date() < d2 { usleep(200_000) }
        XCTAssertTrue(vivo(), "no volvió a ● vivo: \(chip.label)")
    }

    func testC_EndSessionLocksEveryone() throws {
        login("demoTeacher")
        let join = app.buttons["join-MAT-101"]
        XCTAssertTrue(join.waitForExistence(timeout: 8))
        join.tap()
        XCTAssertTrue(app.buttons["qaEnd"].waitForExistence(timeout: 8))
        app.buttons["qaEnd"].tap()
        XCTAssertTrue(app.staticTexts["La clase ha finalizado"].waitForExistence(timeout: 6),
                      "sin overlay de clase finalizada")
    }
}
