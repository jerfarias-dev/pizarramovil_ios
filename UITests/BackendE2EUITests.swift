import XCTest

/// E2E de la app COMPLETA contra el backend Node propio (health-gate: se auto-skip si no corre).
/// Requiere backend en :8080 y APK/IPD instalados por el orquestador; el backend debe permitir
/// ANON o el test usa login real (Sanctum-style token del propio /api/login).
final class BackendE2EUITests: XCTestCase {
    private func backendHealthy() -> Bool {
        let url = URL(string: "http://localhost:8080/api/health")!
        for _ in 0..<10 {
            let sem = DispatchSemaphore(value: 0)
            var ok = false
            URLSession.shared.dataTask(with: url) { _, resp, _ in
                ok = ((resp as? HTTPURLResponse)?.statusCode == 200)
                sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 1)
            if ok { return true }
        }
        return false
    }

    func testA_RealBackendLoginPencil() throws {
        let health = backendHealthy()
        try XCTSkipUnless(health, "backend no disponible en localhost:8080 (arranca: cd backend && node server.mjs)")
        let app = XCUIApplication()
        app.launchArguments = ["--uitest", "--api", "http://localhost:8080"]
        app.launch()
        XCTAssertTrue(app.buttons["demoStudent"].waitForExistence(timeout: 15), "login no apareció")
        app.buttons["demoStudent"].tap()
        app.buttons["loginButton"].tap()

        let join = app.buttons["join-MAT-101"]
        XCTAssertTrue(join.waitForExistence(timeout: 20),
                      "home no cargó desde HTTP (probe: \(app.staticTexts["stateProbe"].label))")
        join.tap()
        let pencil = app.buttons["pencilButton"]
        XCTAssertTrue(pencil.waitForExistence(timeout: 30), "la sala no abrió contra el backend")
        if pencil.label.hasPrefix("Lápiz:") {
            // holder vivo en el servidor (docente con lease fresco): autoridad real demostrada
        } else if pencil.label.contains("Tomar") {
            // lease expirado legítimamente → tomar por WS y el servidor debe confirmar
            pencil.tap()
            let soltar = app.buttons["pencilButton"]
            let deadline = Date().addingTimeInterval(8)
            while !soltar.label.contains("Soltar") && Date() < deadline { usleep(100_000) }
            XCTAssertTrue(soltar.label.contains("Soltar"),
                          "el backend no confirmó la toma de lápiz por WS: \(soltar.label)")
        } else {
            XCTFail("estado de lápiz inesperado: \(pencil.label)")
        }
        // escena servida por el backend (páginas persistidas)
        XCTAssertTrue(app.staticTexts["1 / 5"].waitForExistence(timeout: 15), "páginas del backend")
        app.terminate()
    }
}
