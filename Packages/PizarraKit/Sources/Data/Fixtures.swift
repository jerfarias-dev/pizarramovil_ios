import Foundation
import Domain
import CoreKit
public enum Fixtures {
    struct Root: Decodable {
        let users: [UserDTO]
        let classes: [ClassDTO]
        let sessions: [SessionDTO]
        let grace: GraceConfig
    }
    struct UserDTO: Decodable {
        let id: String, name: String, role: Role, email: String, avatar: String, color: String
        let matricula: String?, group: String?
        enum CodingKeys: String, CodingKey {
            case id, name, role, email, avatar, matricula, group
            case color = "colorARGB"
        }
        func toDomain() -> User {
            User(id: id, name: name, role: role, matricula: matricula, email: email,
                 avatar: avatar, colorARGB: color, group: group)
        }
    }
    struct ClassDTO: Decodable {
        let id: String, title: String, teacherId: String, semester: String
        let progressByStudent: [String: Double]
        let isLive: Bool
        let nextAt: Date?
    }
    struct SessionDTO: Decodable {
        struct PencilDTO: Decodable { let holderId: String?; let leaseExpiresAt: Int64?; let leaseEpoch: Int }
        struct PartDTO: Decodable {
            let userId: String, micOn: Bool, camOn: Bool, handRaised: Bool, inCall: Bool
        }
        let id: String, classId: String, startedAt: Date, code: String
        let status: LiveSession.Status
        let pencil: PencilDTO
        let participants: [PartDTO]
        let countConnected: Int, countLimit: Int
    }

    static func loadClasses() throws -> Root {
        let data = try resourceData("classes", ext: "json", subdir: "fixtures")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(Root.self, from: data)
    }

    public static func users() throws -> [User] { try loadClasses().users.map { $0.toDomain() } }
    public static func classes() throws -> [ClassCourse] {
        try loadClasses().classes.map {
            ClassCourse(id: $0.id, title: $0.title, teacherId: $0.teacherId,
                        semester: $0.semester, progressByStudent: $0.progressByStudent,
                        isLive: $0.isLive, nextAt: $0.nextAt)
        }
    }
    public static func liveSessions() throws -> [LiveSession] {
        let root = try loadClasses()
        return root.sessions.map { s in
            LiveSession(id: s.id, classId: s.classId, startedAt: s.startedAt, code: s.code,
                        status: s.status,
                        pencil: PencilState(holderId: s.pencil.holderId,
                                            leaseExpiresAt: s.pencil.leaseExpiresAt,
                                            leaseEpoch: s.pencil.leaseEpoch),
                        participants: s.participants.map {
                            ParticipantPresence(userId: $0.userId, micOn: $0.micOn,
                                                camOn: $0.camOn, handRaised: $0.handRaised,
                                                inCall: $0.inCall)
                        },
                        countConnected: s.countConnected, countLimit: s.countLimit,
                        grace: root.grace)
        }
    }

    // MARK: - Escena (strokes_mat101.json)

    struct SceneRoot: Decodable {
        let sceneBaseSeq: Int64
        let current: Int
        let pages: [PageDTO]
    }
    struct PageDTO: Decodable { let index: Int; let objects: [ObjDTO] }
    struct ObjDTO: Decodable {
        let type: String
        let id: String, authorId: String
        // stroke
        let tool: String?, color: String?, width: Double?
        let points: [[Int]]?
        // text
        let content: String?, x: Int?, y: Int?, size: Double?
    }

    public static func loadScene() throws -> BoardScene {
        let data = try resourceData("strokes_mat101", ext: "json", subdir: "fixtures")
        let root = try JSONDecoder().decode(SceneRoot.self, from: data)
        let pages = root.pages.map { p in
            ScenePage(index: p.index, objects: p.objects.compactMap(mapObject))
        }
        return BoardScene(sceneBaseSeq: root.sceneBaseSeq, current: root.current, pages: pages)
    }

    private static func mapObject(_ o: ObjDTO) -> SceneObject? {
        switch o.type {
        case "stroke":
            guard let toolRaw = o.tool, let tool = ToolType(rawValue: toolRaw),
                  let color = o.color, let width = o.width, let pts = o.points else { return nil }
            return .stroke(InkStroke(id: o.id, authorId: o.authorId, tool: tool,
                                     colorARGB: color, width: width,
                                     points: pts.map { WorldPoint($0) }))
        case "text":
            guard let content = o.content, let x = o.x, let y = o.y,
                  let color = o.color, let size = o.size else { return nil }
            return .text(TextObject(id: o.id, authorId: o.authorId, content: content,
                                    x: Int32(x), y: Int32(y), color: color, size: size))
        default:
            return nil
        }
    }

    private static func resourceData(_ name: String, ext: String, subdir: String) throws -> Data {
        // SPM .process puede aplanar la jerarquía (fixtures/xxx.json → raíz del bundle);
        // probamos subdirectory y raíz como fallback.
        if let u = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: subdir)
            ?? Bundle.module.url(forResource: name, withExtension: ext) {
            return try Data(contentsOf: u)
        }
        throw AppError(.notFound, message: "fixture \(name).\(ext) no encontrado en Bundle.module", retryable: false)
    }
}
