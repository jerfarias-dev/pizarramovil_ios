import XCTest

final class InnovacionUITests: XCTestCase {
    func testPrepareManualClassroom() throws {
        let env = ProcessInfo.processInfo.environment
        guard let api = env["INNOVACION_UI_API"], let room = env["INNOVACION_UI_CLASSROOM"] else {
            throw XCTSkip("Requiere backend Innovación y aula de prueba explícitos")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--backend-innovacion", "--api", api,
            "--innovacion-origin", "http://localhost:3000", "--qa-chrome-always"]
        app.launch()
        let login = app.buttons["loginButton"]
        if login.waitForExistence(timeout: 5) {
            let demo = app.buttons[env["INNOVACION_UI_ROLE"] == "student" ? "demoStudent" : "demoTeacher"]
            XCTAssertTrue(demo.waitForExistence(timeout: 10))
            demo.tap()
            login.tap()
        }
        let join = app.buttons["join-" + room]
        XCTAssertTrue(join.waitForExistence(timeout: 30), app.debugDescription)
        for _ in 0..<5 { if join.isHittable { break }; app.swipeUp() }
        XCTAssertTrue(join.isHittable)
        join.tap()
        let status = app.staticTexts["statusChip"]
        XCTAssertTrue(status.waitForExistence(timeout: 20))
        let live = NSPredicate(format: "label CONTAINS[cd] %@", "vivo")
        expectation(for: live, evaluatedWith: status)
        waitForExpectations(timeout: 25)
        if env["INNOVACION_UI_DRAW"] == "1" {
            let remoteBoard = app.descendants(matching: .any)["boardStats"]
            XCTAssertTrue(remoteBoard.exists, app.debugDescription)
            let remoteBefore = Int(remoteBoard.label.split(separator: " ").first ?? "") ?? 0
            print("INNOVACION_DRAW_READY")
            let remoteDeadline = Date().addingTimeInterval(45)
            while (Int(remoteBoard.label.split(separator: " ").first ?? "") ?? 0) != remoteBefore + 3 && Date() < remoteDeadline {
                Thread.sleep(forTimeInterval:0.25)
            }
            XCTAssertEqual(Int(remoteBoard.label.split(separator: " ").first ?? ""),remoteBefore+3,"iPad no recibió los 3 trazos Android")
            print("INNOVACION_ANDROID_RECEIVED")
            let pencil = app.buttons["pencilButton"]
            expectation(for: NSPredicate(format: "label CONTAINS %@", "Soltar"), evaluatedWith: pencil)
            waitForExpectations(timeout: 45)
            let board = app.descendants(matching: .any)["boardStats"]
            XCTAssertTrue(board.exists, app.debugDescription)
            func count() -> Int { Int(board.label.split(separator: " ").first ?? "") ?? 0 }
            let before = count()
            board.coordinate(withNormalizedOffset: CGVector(dx:0.3,dy:0.55)).press(forDuration:0.2,
                thenDragTo:board.coordinate(withNormalizedOffset:CGVector(dx:0.65,dy:0.45)))
            let deadline = Date().addingTimeInterval(15)
            while count() != before + 1 && Date() < deadline { Thread.sleep(forTimeInterval:0.25) }
            XCTAssertEqual(count(),before+1,"El trazo del iPad no se confirmó")
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Innovacion iPad dibujo compartido"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
