import XCTest

/// Catálogo real y capturas comparables; coordinado desde el Mac sin red en el runner.
final class HomeParityTests: XCTestCase {
    func testStudentAndTeacherHomes() throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["PIZARRA_HOME_API"] != nil, "Ejecuta qa/home_parity.py")
        let api = try XCTUnwrap(env["PIZARRA_HOME_API"].flatMap { $0.isEmpty ? nil : $0 },
                               "Se configura desde qa/home_parity.py")
        continueAfterFailure = false
        let run = try XCTUnwrap(env["PIZARRA_HOME_RUN"])
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("home-parity-" + run, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let roles = (env["PIZARRA_HOME_ROLES"] ?? "student,teacher").split(separator: ",").map(String.init)
        let themes = (env["PIZARRA_HOME_THEMES"] ?? "light,dark").split(separator: ",").map(String.init)
        XCTAssertFalse(roles.isEmpty)
        XCTAssertFalse(themes.isEmpty)
        XCTAssertTrue(roles.allSatisfy { ["student", "teacher"].contains($0) })
        XCTAssertTrue(themes.allSatisfy { ["light", "dark"].contains($0) })
        for role in roles {
            let json = try XCTUnwrap(env["PIZARRA_HOME_" + role.uppercased()])
            let courses = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
            for theme in themes {
                let app = XCUIApplication()
                app.launchArguments = ["--uitest", "--qa-" + theme, "--api", api,
                                       "--backend-reverb", try XCTUnwrap(env["PIZARRA_HOME_REVERB"])]
                app.launch()
                defer { app.terminate() }
                let demo = app.buttons[role == "student" ? "demoStudent" : "demoTeacher"]
                XCTAssertTrue(demo.waitForExistence(timeout: 15))
                demo.tap()
                app.buttons["loginButton"].tap()
                let count = app.staticTexts["homeClassCount"]
                XCTAssertTrue(count.waitForExistence(timeout: 25))
                XCTAssertEqual(count.label, "\(courses.count) \(courses.count == 1 ? "materia" : "materias")")
                XCTAssertTrue(app.staticTexts["homeRole"].label == (role == "student" ? "Estudiante" : "Docente"))
                let header = app.screenshot()
                try header.pngRepresentation.write(to: directory.appendingPathComponent("\(role)-\(theme)-top.png"))
                for course in courses {
                    let id = try XCTUnwrap(course["id"] as? String)
                    let card = app.descendants(matching: .any)["course-card-" + id]
                    for _ in 0..<4 {
                        if card.exists && card.isHittable { break }
                        app.swipeUp()
                    }
                    XCTAssertTrue(card.exists, "Falta la materia \(id) en \(role)")
                    if course["isLive"] as? Bool == false {
                        XCTAssertFalse(app.buttons["join-" + id].exists, "Una materia sin sesión no debe permitir entrar")
                    }
                }
                try app.screenshot().pngRepresentation.write(to: directory.appendingPathComponent("\(role)-\(theme)-bottom.png"))
                let attachment = XCTAttachment(screenshot: header)
                attachment.name = "Home \(role) \(theme)"
                attachment.lifetime = .keepAlways
                add(attachment)
                app.terminate()
            }
        }
    }
}
