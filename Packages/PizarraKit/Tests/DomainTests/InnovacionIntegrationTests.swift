import XCTest
import Foundation
@testable import Data
import Domain
import CoreKit

private actor InnovacionMemory: KeyValueStore {
    var values: [String: String] = [:]
    func set(_ value: String?, forKey key: String) { values[key] = value }
    func get(_ key: String) -> String? { values[key] }
    func setBool(_ value: Bool?, forKey key: String) {}
    func bool(_ key: String) -> Bool? { nil }
}
private final class InnovacionProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, [String: String], String))!
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, headers, body) = try Self.handler(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8)); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}
final class InnovacionIntegrationTests: XCTestCase {
    private let user = ##"{"data":{"user":{"id":"u1","name":"Ana Demo","email":"ana@example.test","role":"alumno"},"token":"test-session","expiresIn":28800}}"##
    private func api(_ store: InnovacionMemory) -> InnovacionAPI {
        let c = URLSessionConfiguration.ephemeral; c.protocolClasses = [InnovacionProtocol.self]
        c.httpShouldSetCookies = false
        return InnovacionAPI(base: URL(string: "http://innovacion.test:4000")!, store: store, session: URLSession(configuration: c))
    }
    func testMobileLoginUsesBearerForHTTPAndWebSocketWithoutPersistingUnrememberedToken() async throws {
        let store = InnovacionMemory(); let api = api(store); let auth = InnovacionAuthRepository(api: api)
        let response = user
        InnovacionProtocol.handler = { req in
            XCTAssertEqual(req.value(forHTTPHeaderField: "X-Client"), "mobile")
            XCTAssertNil(req.value(forHTTPHeaderField: "Cookie"))
            if req.url!.path.hasSuffix("login") {
                XCTAssertEqual(req.httpMethod, "POST")
                XCTAssertNil(req.value(forHTTPHeaderField: "Authorization"))
                return (200, ["Set-Cookie": "aula_session=test-session; Path=/; HttpOnly"], response)
            }
            XCTAssertEqual(req.value(forHTTPHeaderField: "Authorization"), "Bearer test-session")
            return (200, [:], response)
        }
        let u = try await auth.login(user: "ana", password: "secret", remember: false)
        XCTAssertEqual(u.role, .student)
        let resumed = await auth.resumeSession(); XCTAssertEqual(resumed?.id, "u1")
        let ws = try await api.socketRequest(classroomID: "room", origin: nil)
        XCTAssertEqual(ws.value(forHTTPHeaderField: "Authorization"), "Bearer test-session")
        XCTAssertNil(ws.value(forHTTPHeaderField: "Cookie"))
        let persisted = await store.get("innovacion.token.http://innovacion.test:4000"); XCTAssertNil(persisted)
    }
    func testExpiredSessionClearsRememberedTokenAndShowsServerMessage() async throws {
        let store = InnovacionMemory(); let api = api(store)
        let response = user
        InnovacionProtocol.handler = { _ in (200, ["Set-Cookie": "aula_session=test; Path=/"], response) }
        _ = try await InnovacionAuthRepository(api: api).login(user: "ana", password: "secret", remember: true)
        InnovacionProtocol.handler = { _ in (401, [:], ##"{"message":"Inicia sesión para continuar.","code":"unauthorized"}"##) }
        do { _ = try await api.request("api/auth/me"); XCTFail("Expected 401") }
        catch { XCTAssertEqual((error as? CoreKit.AppError)?.message, "Inicia sesión para continuar.") }
        let persisted = await store.get("innovacion.token.http://innovacion.test:4000"); XCTAssertNil(persisted)
    }
    func testEraserHitsSimplifiedLineAndShapeOutline() {
        let line = InkStroke(id:"s",authorId:"u",tool:.pen,colorARGB:"#FF000000",width:5.12,points:[WorldPoint(0,0),WorldPoint(1000,0)])
        XCTAssertTrue(InnovacionStrokeHit.contains(line,point:WorldPoint(500,10)))
        XCTAssertFalse(InnovacionStrokeHit.contains(line,point:WorldPoint(500,200)))
        let rect = InkStroke(id:"r",authorId:"u",tool:.rect,colorARGB:"#FF000000",width:5.12,points:[WorldPoint(0,0),WorldPoint(1000,1000)])
        XCTAssertTrue(InnovacionStrokeHit.contains(rect,point:WorldPoint(1000,500)))
        XCTAssertFalse(InnovacionStrokeHit.contains(rect,point:WorldPoint(500,500)))
    }
    func testWebPagesTextFillAndMovement() async throws {
        let u = User(id:"u",name:"Ana",role:.student,email:"",avatar:"",colorARGB:"#FF000000")
        let ch = InnovacionChannel(me:u,sessionId:"s",classroomID:"c",api:api(InnovacionMemory()))
        var it = ch.events().makeAsyncIterator()
        try await ch.consume(Data(##"{"type":"whiteboard.state","data":{"currentPageId":"p1","pages":[{"id":"p1","title":"Álgebra"}],"strokes":[{"id":"txt","authorId":"p","tool":"text","color":"#2563eb","width":16,"text":"Clase web","points":[{"x":100,"y":50}]}]}}"##.utf8))
        guard case .doc(_, .snapshot(let scene), _)? = await it.next(), case .text(let text) = scene.pages[0].objects[0] else { return XCTFail("Missing web text") }
        XCTAssertEqual(text.content,"Clase web");XCTAssertEqual(text.x,128)
        _ = await it.next();_ = await it.next()
        try await ch.consume(Data(##"{"type":"whiteboard.stroke.restored","data":{"pageId":"p1","stroke":{"id":"r","authorId":"p","tool":"rectangle","fill":true,"color":"#2563eb","width":12,"points":[{"x":0,"y":0},{"x":100,"y":100}]}}}"##.utf8))
        guard case .objectUpsert(.stroke(let rect))? = await it.next() else { return XCTFail("Missing filled shape") }
        XCTAssertEqual(rect.fill,true);XCTAssertEqual(rect.width,15.36,accuracy:0.001)
        try await ch.consume(Data(##"{"type":"whiteboard.page.switched","data":{"currentPageId":"p2","pages":[{"id":"p2","title":"Geometría"}],"strokes":[]}}"##.utf8))
        guard case .doc(_, .snapshot(let next), _)? = await it.next() else { return XCTFail("Missing page switch") }
        XCTAssertTrue(next.pages[0].objects.isEmpty);_ = await it.next();_ = await it.next()
        let title = await ch.activePageTitle;XCTAssertEqual(title,"Geometría")
        try await ch.consume(Data(##"{"type":"whiteboard.stroke.moved","data":{"pageId":"p2","stroke":{"id":"r","authorId":"p","tool":"rectangle","color":"#2563eb","width":4,"points":[{"x":200,"y":300},{"x":400,"y":500}]}}}"##.utf8))
        guard case .objectUpsert(.stroke(let moved))? = await it.next() else { return XCTFail("Missing moved shape") }
        XCTAssertEqual(moved.points.first,WorldPoint(256,384))
    }

    func testPencilRequestAndReadableServerError() async throws {
        let message="Solicita el lápiz; el profesor decide a quién se lo da."
        XCTAssertEqual(AppError(.generic,message:message).localizedDescription,message)
        let u=User(id:"u",name:"Ana",role:.student,email:"",avatar:"",colorARGB:"#FF000000")
        let ch=InnovacionChannel(me:u,sessionId:"s",classroomID:"c",api:api(InnovacionMemory()))
        InnovacionProtocol.handler={ request in
            XCTAssertEqual(request.httpMethod,"POST")
            XCTAssertTrue(request.url!.path.hasSuffix("/pencil/request"))
            return (200,[:],##"{"data":{"queue":[{"userId":"u"}]}}"##)
        }
        try await ch.send(control:.pencilTake(userId:u.id))
        let requested=await ch.pencilRequested;XCTAssertTrue(requested)
        var events=ch.events().makeAsyncIterator()
        guard case .pencil(_,let note)? = await events.next() else { return XCTFail("Missing request confirmation") }
        XCTAssertEqual(note,"Solicitud de lápiz enviada al docente")
        try await ch.consume(Data(##"{"type":"pencil.changed","data":{"holderId":"u","expiresAt":9999999999999}}"##.utf8))
        let pending=await ch.pencilRequested;XCTAssertFalse(pending)
    }

    func testUnknownRoleIsRejectedAndCoordinatesAreScaled() throws {
        let unknown = Data(##"{"id":"x","name":"X","email":"x@test","role":"owner"}"##.utf8)
        XCTAssertThrowsError(try JSONDecoder().decode(InnovacionUser.self, from: unknown).domain())
        let raw = Data(##"{"id":"s","authorId":"u","tool":"rectangle","color":"#2563eb","width":4,"points":[{"x":1600,"y":900}]}"##.utf8)
        let stroke = try JSONDecoder().decode(InnovacionStroke.self, from: raw).domain()
        XCTAssertEqual(stroke.points, [WorldPoint(2048, 1152)])
        XCTAssertEqual(stroke.tool, .rect); XCTAssertEqual(stroke.colorARGB, "#FF2563EB")
    }
    func testRemoteIncrementalEventsAndDuplicateCommit() async throws {
        let u = User(id: "u", name: "Ana", role: .student, email: "", avatar: "", colorARGB: "#FF000000")
        let ch = InnovacionChannel(me: u, sessionId: "s", classroomID: "c", api: api(InnovacionMemory()))
        var it = ch.events().makeAsyncIterator()
        try await ch.consume(Data(##"{"type":"whiteboard.state","data":{"strokes":[]}}"##.utf8))
        _ = await it.next(); _ = await it.next(); _ = await it.next()
        try await ch.consume(Data(##"{"type":"whiteboard.stroke.started","data":{"stroke":{"id":"s1","authorId":"p","tool":"pen","color":"#2563eb","width":4,"points":[{"x":0,"y":0}]}}}"##.utf8))
        guard case .doc(_, .strokeBegin, _)? = await it.next() else { return XCTFail("Missing begin") }
        try await ch.consume(Data(##"{"type":"whiteboard.stroke.appended","data":{"strokeId":"s1","points":[{"x":1600,"y":900}]}}"##.utf8))
        guard case .doc(_, .strokePoints(_, let points, _), _)? = await it.next() else { return XCTFail("Missing points") }
        XCTAssertEqual(points.last, WorldPoint(2048,1152))
        try await ch.consume(Data(##"{"type":"whiteboard.stroke.removed","data":{"strokeId":"s1"}}"##.utf8))
        guard case .doc(_, .erase(let id), _)? = await it.next() else { return XCTFail("Missing removal") }
        XCTAssertEqual(id,"s1")
        do { try await ch.send(doc: .strokeEnd(strokeId: "s1"), clientMsgId: "m1"); XCTFail("Unstarted stroke accepted") } catch {}
    }

}

private actor InnovacionInbox {
    var connected = false
    var scene: BoardScene?
    func receive(_ e: ServerEvent) {
        if case .phase(.connected) = e { connected = true }
        if case .objectUpsert(let object) = e {
            if scene == nil { scene = BoardScene(sceneBaseSeq:0,current:1,pages:[ScenePage(index:1,objects:[])]) }
            let id: String
            switch object { case .stroke(let s): id=s.id; case .text(let t): id=t.id }
            scene!.pages[0].objects.removeAll { o in
                switch o { case .stroke(let s): return s.id==id; case .text(let t): return t.id==id }
            }
            scene!.pages[0].objects.append(object)
        }
        if case .doc(_, let event, _) = e {
            if scene == nil { scene = BoardScene(sceneBaseSeq: 0,current: 1,pages: [ScenePage(index: 1,objects: [])]) }
            if case .snapshot(let s) = event { scene = s }
            else { _ = SceneApplier.apply(event, to: &scene!) }
        }
    }
    func reset() { connected = false; scene = nil }
    func contains(_ id: String, points: Int) -> Bool {
        scene?.pages.flatMap(\.objects).contains {
            if case .stroke(let s) = $0 { return s.id == id && s.points.count >= points }; return false
        } ?? false
    }
}
extension InnovacionIntegrationTests {
    func testRealBackendLoginAndWebSocketObservation() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let raw = env["INNOVACION_API"], let base = URL(string: raw), let room = env["INNOVACION_CLASSROOM"] else {
            throw XCTSkip("Requiere backend Innovación aislado y UUID de aula")
        }
        let api = InnovacionAPI(base: base, store: InnovacionMemory())
        let auth = InnovacionAuthRepository(api: api)
        let user = try await auth.login(user: "profesor.demo", password: "Demo1234!", remember: false)
        let classes = InnovacionClassRepository(api: api, classroomIDs: [])
        let courses = try await classes.classes(for: user)
        XCTAssertTrue(courses.contains { $0.id == room })
        let session = try await classes.session(for: room)
        let observer = InnovacionChannel(me: user, sessionId: session.id, classroomID: room, api: api)
        let inbox = InnovacionInbox()
        let consume = Task { for await event in observer.events() { await inbox.receive(event) } }
        await observer.open()
        func wait(_ probe: () async -> Bool) async throws {
            for _ in 0..<200 { if await probe() { return }; try await Task.sleep(for: .milliseconds(50)) }
            throw NSError(domain: "InnovacionTimeout", code: 1)
        }
        do {
            try await wait { await inbox.connected }
            _ = try await api.request("api/classrooms/\(room)/pencil/revoke", method: "POST", body: [:])
            let nativeID = "ack-ios-" + UUID().uuidString
            try await observer.send(doc: .strokeBegin(strokeId: nativeID, authorId: user.id, tool: .pen,
                color: "#FF2563EB", width: 5.12, page: 1, start: WorldPoint(10,20)), clientMsgId: UUID().uuidString)
            try await observer.send(doc: .strokePoints(strokeId: nativeID, delta: [WorldPoint(400,220)], interrupted: false), clientMsgId: UUID().uuidString)
            try await observer.send(doc: .strokeEnd(strokeId: nativeID), clientMsgId: UUID().uuidString)
            try await wait { await inbox.contains(nativeID, points: 2) }
            try await observer.send(doc: .erase(objectId: nativeID), clientMsgId: UUID().uuidString)
            try await wait { !(await inbox.contains(nativeID, points: 1)) }
            // Web con cookie; móvil con Bearer: ambos entran a la misma sala.
            var loginRequest = URLRequest(url:base.appendingPathComponent("api/auth/login"))
            loginRequest.httpMethod="POST";loginRequest.setValue("application/json",forHTTPHeaderField:"Content-Type")
            loginRequest.httpBody=try JSONSerialization.data(withJSONObject:["login":"profesor.demo","password":"Demo1234!"])
            let config=URLSessionConfiguration.ephemeral;config.httpShouldSetCookies=false
            let webSession=URLSession(configuration:config)
            let (_,loginResponse)=try await webSession.data(for:loginRequest)
            let response=try XCTUnwrap(loginResponse as? HTTPURLResponse)
            let cookies=HTTPCookie.cookies(withResponseHeaderFields:response.allHeaderFields as! [String:String],for:base)
            XCTAssertFalse(cookies.isEmpty)
            var webRequest=try await api.socketRequest(classroomID:room,origin:nil)
            webRequest.setValue(nil,forHTTPHeaderField:"Authorization");webRequest.setValue(nil,forHTTPHeaderField:"X-Client")
            webRequest.setValue(HTTPCookie.requestHeaderFields(with:cookies)["Cookie"],forHTTPHeaderField:"Cookie")
            let publisher = webSession.webSocketTask(with:webRequest)
            publisher.resume()
            defer { publisher.cancel(with: .goingAway, reason: nil) }
            // El hub emite participantes y luego el estado del pizarrón antes de aceptar los trazos.
            for _ in 0..<2 { _ = try await publisher.receive() }
            let id = "native-ios-" + UUID().uuidString
            func send(_ type: String, _ data: [String: Any]) async throws {
                let raw = try JSONSerialization.data(withJSONObject: ["type": type, "data": data])
                try await publisher.send(.data(raw))
            }
            try await send("whiteboard.stroke.started", ["stroke": ["id": id, "authorId": user.id,
                "tool": "pen", "color": "#2563eb", "width": 4, "points": [["x": 10, "y": 20]]]])
            try await send("whiteboard.stroke.appended", ["strokeId": id, "points": [["x": 1600, "y": 900]]])
            try await send("whiteboard.stroke.ended", ["strokeId": id])
            try await wait { await inbox.contains(id, points: 2) }
            await observer.simulateLinkDrop()
            await inbox.reset()
            await observer.simulateLinkRestore()
            try await wait { await inbox.contains(id, points: 2) }
            try await send("whiteboard.stroke.removed", ["strokeId": id])
            try await wait { !(await inbox.contains(id, points: 1)) }
            let textID="text-"+UUID().uuidString,shapeID="shape-"+UUID().uuidString
            try await send("whiteboard.stroke.restored",["stroke":["id":textID,"authorId":user.id,"tool":"text","text":"Web y móvil","color":"#2563eb","width":16,"points":[["x":100,"y":50]]]])
            try await send("whiteboard.stroke.restored",["stroke":["id":shapeID,"authorId":user.id,"tool":"rectangle","fill":true,"color":"#16a34a","width":12,"points":[["x":300,"y":100],["x":500,"y":300]]]])
            try await wait {
                let scene=await inbox.scene
                return scene?.pages.flatMap(\.objects).contains { if case .text(let t)=$0 { return t.id==textID && t.content=="Web y móvil" };return false } == true
            }
            try await wait { await inbox.contains(shapeID,points:2) }
            try await send("whiteboard.page.add",["title":"Página web QA"])
            try await wait { await observer.activePageTitle == "Página web QA" }
            let raw=try await api.request("api/classrooms/\(room)/whiteboard")
            let data=(try JSONSerialization.jsonObject(with:raw) as! [String:Any])["data"] as! [String:Any]
            let page=try XCTUnwrap(data["currentPageId"] as? String)
            let pageStroke="page-"+UUID().uuidString
            try await observer.send(doc:.strokeBegin(strokeId:pageStroke,authorId:user.id,tool:.pen,color:"#FF2563EB",width:5.12,page:1,start:WorldPoint(10,20)),clientMsgId:UUID().uuidString)
            try await observer.send(doc:.strokePoints(strokeId:pageStroke,delta:[WorldPoint(100,200)],interrupted:false),clientMsgId:UUID().uuidString)
            try await observer.send(doc:.strokeEnd(strokeId:pageStroke),clientMsgId:UUID().uuidString)
            try await wait { await inbox.contains(pageStroke,points:2) }
            try await send("whiteboard.page.remove",["pageId":page])
            try await wait {
                let scene=await inbox.scene
                return scene?.pages.flatMap(\.objects).contains { if case .text(let t)=$0 { return t.id==textID };return false } == true
            }
            try await send("whiteboard.stroke.removed",["strokeId":textID])
            try await send("whiteboard.stroke.removed",["strokeId":shapeID])
            try await wait { !(await inbox.contains(shapeID,points:1)) }

        } catch {
            consume.cancel(); await observer.simulateLinkDrop(); await auth.logout(); throw error
        }
        consume.cancel(); try await observer.send(control: .leave(userId: user.id)); await auth.logout()
    }
}
