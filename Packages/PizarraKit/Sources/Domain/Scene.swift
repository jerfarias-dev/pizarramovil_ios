import Foundation

// MARK: - Escena (world space 2048x1152 — nunca píxeles de pantalla)

public struct WorldPoint: Codable, Equatable, Sendable {
    public let x: Int32
    public let y: Int32
    public init(_ x: Int32, _ y: Int32) { self.x = x; self.y = y }
    public init(_ pair: [Int]) { self.x = Int32(pair[0]); self.y = Int32(pair[1]) }
    public var asPair: [Int] { [Int(x), Int(y)] }
}

public enum ToolType: String, Codable, Sendable, CaseIterable {
    case pen, highlighter, eraser, line, rect, circle, text
}

public struct InkStroke: Codable, Equatable, Sendable {
    public let id: String
    public let authorId: String
    public let tool: ToolType
    public let colorARGB: String
    public let width: Double
    public var points: [WorldPoint]
    /// Relleno recibido de la web; ausente mantiene el contorno de los transportes existentes.
    public var fill: Bool?
    /// true si la conexión cayó a mitad (asyncapi stroke.points{interrupted})
    public var interrupted: Bool

    public init(id: String, authorId: String, tool: ToolType, colorARGB: String,
                width: Double, points: [WorldPoint], interrupted: Bool = false, fill: Bool? = nil) {
        self.id = id; self.authorId = authorId; self.tool = tool; self.colorARGB = colorARGB
        self.width = width; self.points = points; self.interrupted = interrupted; self.fill = fill
    }
}

public struct TextObject: Codable, Equatable, Sendable {
    public let id: String
    public let authorId: String
    public let content: String
    public let x: Int32, y: Int32
    public let color: String
    public let size: Double
    public init(id: String, authorId: String, content: String, x: Int32, y: Int32,
                color: String, size: Double) {
        self.id = id; self.authorId = authorId; self.content = content; self.x = x; self.y = y
        self.color = color; self.size = size
    }
}

public enum SceneObject: Codable, Equatable, Sendable {
    case stroke(InkStroke)
    case text(TextObject)

    private enum Kind: String, Codable { case stroke, text }
    private enum CodingKeys: String, CodingKey { case kind, stroke, text }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(Kind.self, forKey: .kind) {
        case .stroke: self = .stroke(try c.decode(InkStroke.self, forKey: .stroke))
        case .text:   self = .text(try c.decode(TextObject.self, forKey: .text))
        }
    }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .stroke(let s): try c.encode(Kind.stroke, forKey: .kind); try c.encode(s, forKey: .stroke)
        case .text(let t):   try c.encode(Kind.text, forKey: .kind);   try c.encode(t, forKey: .text)
        }
    }
}

public struct ScenePage: Codable, Equatable, Sendable {
    public let index: Int
    public var objects: [SceneObject]
    public init(index: Int, objects: [SceneObject]) { self.index = index; self.objects = objects }
}

public struct BoardScene: Codable, Equatable, Sendable {
    public static let worldWidth: Int32 = 2048
    public static let worldHeight: Int32 = 1152
    public var sceneBaseSeq: Int64
    public var current: Int
    public var pages: [ScenePage]
    public init(sceneBaseSeq: Int64, current: Int, pages: [ScenePage]) {
        self.sceneBaseSeq = sceneBaseSeq; self.current = current; self.pages = pages
    }
}
