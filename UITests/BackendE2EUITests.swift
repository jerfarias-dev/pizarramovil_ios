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

    private func health(_ url: String) -> Bool {
        let u = URL(string: url + "/api/health")!
        for _ in 0..<6 {
            let sem = DispatchSemaphore(value: 0)
            var ok = false
            URLSession.shared.dataTask(with: u) { _, r, _ in
                ok = ((r as? HTTPURLResponse)?.statusCode == 200); sem.signal()
            }.resume()
            _ = sem.wait(timeout: .now() + 1)
            if ok { return true }
        }
        return false
    }

    /// MODO LARAVEL 13 + REVERB: api http (Sanctum) + recibir broadcasts + publicar ops por HTTP.
    func testB_LaravelReverbMode() throws {
        try XCTSkipUnless(health("http://localhost:8081"), "Laravel no corre en :8081")
        let app = XCUIApplication()
        app.launchArguments = ["--uitest",
                               "--api", "http://127.0.0.1:8081",
                               "--backend-reverb", "ws://127.0.0.1:6001/app/pizarra"]
        app.launch()
        XCTAssertTrue(app.buttons["demoStudent"].waitForExistence(timeout: 15))
        app.buttons["demoStudent"].tap()
        app.buttons["loginButton"].tap()
        let join = app.buttons["join-MAT-101"]
        XCTAssertTrue(join.waitForExistence(timeout: 25), "home no cargó desde Laravel")
        join.tap()
        let pencil = app.buttons["pencilButton"]
        XCTAssertTrue(pencil.waitForExistence(timeout: 40), "sala no abrió (canal Laravel)")
        XCTAssertTrue(pencil.label.hasPrefix("Lápiz:"),
                      "estado del lápiz debía venir del backend Laravel: \(pencil.label)")
        let chip = app.staticTexts["statusChip"]
        let deadline = Date().addingTimeInterval(25)
        var seen = "?"
        while Date() < deadline {
            if chip.exists { seen = chip.label; if seen.contains("vivo") { break } }
            usleep(200_000)
        }
        XCTAssertTrue(seen.contains("vivo"), "Reverb no llegó a ● vivo (chip visto: \(seen))")
        app.terminate()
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
