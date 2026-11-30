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
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Innovacion iPad solo lectura"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
