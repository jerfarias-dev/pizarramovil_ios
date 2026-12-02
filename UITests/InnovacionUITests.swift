import XCTest

final class InnovacionUITests: XCTestCase {
    func testLoginForManualTesting() throws {
        let env = ProcessInfo.processInfo.environment
        guard let api = env["INNOVACION_UI_API"], let user = env["INNOVACION_UI_USER"],
              let password = env["INNOVACION_UI_PASSWORD"] else {
            throw XCTSkip("Requiere API y credenciales explícitas de pruebas")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--backend-innovacion", "--api", api, "--uitest"]
        app.launch()
        let username = app.textFields["Ingresa tu usuario o correo"]
        XCTAssertTrue(username.waitForExistence(timeout: 20))
        username.tap(); username.typeText(user)
        let secret = app.secureTextFields["Ingresa tu contraseña"]
        secret.tap(); secret.typeText(password)
        app.buttons["loginButton"].tap()
        let home = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "join-")).firstMatch
        XCTAssertTrue(home.waitForExistence(timeout: 40), app.debugDescription)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Sesión alumno iPad"; shot.lifetime = .keepAlways; add(shot)
    }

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
        if env["INNOVACION_UI_WEB_INTEROP"] == "1" {
            let board=app.descendants(matching:.any)["boardStats"]
            func count() -> Int { Int(board.label.split(separator:" ").first ?? "") ?? 0 }
            func until(_ message:String,_ probe:()->Bool) {
                let deadline=Date().addingTimeInterval(120)
                while !probe() && Date()<deadline { Thread.sleep(forTimeInterval:0.25) }
                XCTAssertTrue(probe(),message)
            }
            let baseline=count()
            print("WEB_MOBILE_READY baseline=\(baseline)")
            until("El iPad no recibió línea, texto y figura web") { count()==baseline+3 }
            let first=XCTAttachment(screenshot:app.screenshot());first.name="Web y móvil página 1";first.lifetime = .keepAlways;add(first)
            print("WEB_MOBILE_WEB_OBJECTS_RECEIVED")
            let page2=app.staticTexts.matching(NSPredicate(format:"label CONTAINS %@","Página 2")).firstMatch
            until("El iPad no siguió el cambio de página web") { page2.exists && count()==0 }
            print("WEB_MOBILE_PAGE_CHANGED")
            until("El iPad no recibió el trazo Android en página 2") { count()==1 }
            print("WEB_MOBILE_ANDROID_RECEIVED")
            let pencil=app.buttons["pencilButton"]
            until("Falta ceder el lápiz al alumno") { pencil.label.contains("Soltar") }
            board.coordinate(withNormalizedOffset:CGVector(dx:0.3,dy:0.6)).press(forDuration:0.2,
                thenDragTo:board.coordinate(withNormalizedOffset:CGVector(dx:0.65,dy:0.5)))
            until("El trazo del iPad no se confirmó") { count()==2 }
            print("WEB_MOBILE_IPAD_SENT")
        }
        if env["INNOVACION_UI_PENCIL_EXCLUSIVE"] == "1" {
            let pencil=app.buttons["pencilButton"],board=app.descendants(matching:.any)["boardStats"]
            func count()->Int { Int(board.label.split(separator:" ").first ?? "") ?? 0 }
            func until(_ message:String,_ probe:()->Bool) {
                let deadline=Date().addingTimeInterval(120)
                while !probe() && Date()<deadline { Thread.sleep(forTimeInterval:0.25) }
                XCTAssertTrue(probe(),message)
            }
            XCTAssertTrue(pencil.label.contains("Solicitar"),pencil.label)
            let before=count()
            pencil.tap()
            until("No se confirmó la solicitud") { pencil.label.contains("Solicitud enviada") }
            print("PENCIL_IPAD_REQUESTED")
            until("El docente no cedió el lápiz al iPad") { pencil.label.contains("Soltar") }
            board.coordinate(withNormalizedOffset:CGVector(dx:0.25,dy:0.45)).press(forDuration:0.2,
                thenDragTo:board.coordinate(withNormalizedOffset:CGVector(dx:0.65,dy:0.55)))
            until("El iPad no confirmó su trazo") { count()==before+1 }
            print("PENCIL_IPAD_DREW")
            until("El iPad no perdió el lápiz al cederlo a Samsung") { !pencil.label.contains("Soltar") }
            let after=count()
            board.coordinate(withNormalizedOffset:CGVector(dx:0.3,dy:0.6)).press(forDuration:0.2,
                thenDragTo:board.coordinate(withNormalizedOffset:CGVector(dx:0.7,dy:0.65)))
            Thread.sleep(forTimeInterval:1)
            XCTAssertEqual(count(),after,"El iPad dibujó sin tener el lápiz")
            print("PENCIL_IPAD_BLOCKED")
            until("El iPad no recibió el trazo del nuevo titular Samsung") { count()==after+1 }
            print("PENCIL_EXCLUSIVE_OK")
        }
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Innovacion iPad dibujo compartido"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
