import XCTest
import UIKit

final class RegistrationKeyboardUITests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    @MainActor
    func testRegistersByPastingHiddenPassword() async throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: "/tmp/pizarra_register_keyboard_requested"),
                          "Ejecuta el smoke de registro con Laravel y SQLite aislado (QA E6)")
        let app = XCUIApplication()
        app.launchArguments = ["--uitest", "--api", "http://127.0.0.1:18682",
                               "--backend-reverb", "ws://127.0.0.1:6001/app/pizarra"]
        app.launch()
        let open = app.buttons["openRegistration"]
        XCTAssertTrue(open.waitForExistence(timeout: 15))
        open.tap()

        let name = app.textFields["registerName"]
        name.tap()
        name.typeText("Teclado QA")
        let email = app.textFields["registerEmail"]
        email.tap()
        let address = "hidden-\(UUID().uuidString.lowercased())@example.com"
        email.typeText(address)
        let password = app.secureTextFields["registerPassword"]
        password.tap()
        let secret = "prueba1234"
        UIPasteboard.general.setItems([["public.utf8-plain-text": secret]],
                                      options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(60)])
        password.press(forDuration: 1.2)
        let paste = app.menuItems.matching(NSPredicate(format: "label IN %@", ["Paste", "Pegar"])).firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5))
        paste.tap()
        XCTAssertTrue(password.exists)
        let submit = app.buttons["submitRegistration"]
        XCTAssertTrue(submit.isEnabled, "El campo protegido no aceptó la contraseña pegada")
        if !submit.isHittable { app.swipeUp() }
        XCTAssertTrue(submit.isHittable)
        submit.tap()
        XCTAssertFalse(app.staticTexts["registerError"].exists)
        XCTAssertTrue(app.staticTexts["¡Hola, Teclado!"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Aún no tienes clases asignadas."].waitForExistence(timeout: 15))

        // Comprueba que Laravel guardó todos los caracteres y en el orden correcto.
        var login = URLRequest(url: URL(string: "http://127.0.0.1:18682/api/login")!, timeoutInterval: 5)
        login.httpMethod = "POST"
        login.setValue("application/json", forHTTPHeaderField: "Content-Type")
        login.httpBody = try JSONSerialization.data(withJSONObject: ["email": address, "password": secret])
        let (_, response) = try await URLSession.shared.data(for: login)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
    }
}
