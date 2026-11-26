import XCTest

final class CrossDeviceTests: XCTestCase {
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    private func marker(_ name: String) throws {
        try Data(name.utf8).write(to: URL(fileURLWithPath: "/tmp/\(name)"), options: .atomic)
    }

    private func waitFor(_ message: String, timeout: TimeInterval = 30,
                         _ condition: () -> Bool) {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        repeat {
            if condition() { return }
            Thread.sleep(forTimeInterval: 0.3)
        } while ProcessInfo.processInfo.systemUptime < deadline
        XCTFail(message)
    }

    private func waitMarker(_ name: String) {
        waitFor("Falta el marcador \(name)", timeout: 60) {
            FileManager.default.fileExists(atPath: "/tmp/\(name)")
        }
    }

    func testCrossDeviceLiveDrawing() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: "/tmp/cross_requested"),
                          "Ejecuta qa/cross_device_demo.py para coordinar Android e iOS")
        let app = XCUIApplication()
        app.launchArguments = ["--uitest", "--qa-chrome-always", "--api", "http://127.0.0.1:8081",
                               "--backend-reverb", "ws://127.0.0.1:6001/app/pizarra"]
        let measureLatency = FileManager.default.fileExists(atPath: "/tmp/cross_measure_latency")
        if measureLatency { app.launchArguments.append("--qa-latency") }
        let sampleCount = Int((try? String(contentsOfFile: "/tmp/cross_latency_samples")) ?? "")
        let androidCount = sampleCount ?? 3
        let iosCount = sampleCount ?? 1
        app.launch()
        let student = app.buttons["demoStudent"]
        XCTAssertTrue(student.waitForExistence(timeout: 15))
        student.tap()
        app.buttons["loginButton"].tap()
        let join = app.buttons["join-MAT-101"]
        XCTAssertTrue(join.waitForExistence(timeout: 25), "Home de Ana")
        join.tap()
        let pencil = app.buttons["pencilButton"]
        XCTAssertTrue(pencil.waitForExistence(timeout: 30), "Sala de Ana")
        let status = app.staticTexts["statusChip"]
        waitFor("Ana sin Reverb") { status.exists && status.label.contains("vivo") }

        let stats = app.descendants(matching: .any)["boardStats"]
        func count() -> Int {
            guard stats.exists else { return 0 }
            return Int(stats.label.split(separator: " ").first ?? "") ?? 0
        }
        waitFor("Falta la escena inicial en iOS") { count() > 0 }
        let baseline = count()
        try marker("ios_ready")

        waitMarker("android_drew")
        waitFor("Ana no recibió los tres trazos de Carlos por Reverb (base \(baseline))") {
            status.label.contains("vivo") && count() == baseline + androidCount
        }
        print("boardStats iOS: \(baseline) → \(count())")
        try marker("ios_saw_android_strokes")

        waitFor("Ana no vio que Carlos soltó el lápiz") { pencil.label.contains("Tomar") }
        pencil.tap()
        waitFor("Ana no tomó el lápiz") { pencil.label.contains("Soltar") }
        try marker("ios_pencil_taken")

        for index in 0..<iosCount {
            let start = stats.coordinate(withNormalizedOffset: CGVector(dx: 0.33, dy: 0.55))
            let end = stats.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.45))
            if sampleCount != nil {
                let profile = min(2, index * 3 / iosCount)
                let speed = [120.0, 1200.0, 500.0][profile]
                start.press(forDuration: 0.01, thenDragTo: end,
                            withVelocity: XCUIGestureVelocity(rawValue: speed), thenHoldForDuration: 0)
            } else {
                start.press(forDuration: measureLatency ? 0.01 : 0.4, thenDragTo: end)
            }
            if sampleCount == nil || index * 3 / iosCount < 2 {
                waitFor("El trazo local de Ana no apareció") {
                    count() == baseline + androidCount + index + 1
                }
            }
        }
        waitFor("Los trazos de Ana no terminaron") {
            count() == baseline + androidCount + iosCount
        }
        try marker("ios_sent_stroke")
        waitMarker("cross_captured")
    }
}
