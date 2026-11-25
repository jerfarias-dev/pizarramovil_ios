import Foundation
import Domain

/// Bot que dibuja SOLO a través del ServerCore (cliente puro vía API pública):
/// toma lápiz → garabatea (chunks) → lo suelta; cursor + mano ocasional.
/// Varios bots + el usuario humano = sala multi-cliente real sobre el mismo estado.
public actor PeerBot {
    public static let botIds = ["bot-1", "bot-2", "bot-3", "bot-4", "bot-5"]

    private let core: ServerCore
    private let bot: User
    private let isTeacher: Bool
    private var task: Task<Void, Never>?
    public let latencyMs: Int

    public init(core: ServerCore, botId: String, users: [User], isTeacher: Bool = false,
                latencyMs: Int = 0) {
        self.core = core; self.latencyMs = latencyMs
        self.bot = users.first { $0.id == botId } ?? User(
            id: botId, name: "Alumno B\(botId.suffix(1))", role: isTeacher ? .teacher : .student,
            email: "\(botId)@bot.local", avatar: "B\(botId.suffix(1))".uppercased(),
            colorARGB: "#FF0EA5E9")
        self.isTeacher = isTeacher
    }

    public func start() async {
        _ = await core.connect(userId: bot.id, isTeacher: isTeacher)
        task?.cancel()
        task = Task { [weak self] in await self?.loop() }
    }

    public func stop() { task?.cancel(); task = nil }

    private func loop() async {
        var n = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(2_200))
            guard !Task.isCancelled else { return }
            n += 1
            // garabato tipo "anotación en la esquina"
            let baseY = 200 + (n * 160) % 900
            let baseX = 300 + (n * 340) % 1400
            var pts: [WorldPoint] = []
            for i in 0..<24 {
                pts.append(WorldPoint(Int32(baseX + i * 18),
                                      Int32(baseY + Int(sin(Double(i) * 0.7) * 46))))
            }
            let sid = "\(bot.id)-\(n)"
            let color = ["#FF6D28D9", "#FF2563EB", "#FFDC2626", "#FF10B981"][n % 4]
            await emitControl(.pencilTake(userId: bot.id))
            try? await Task.sleep(for: .milliseconds(300))
            await emitDoc(.strokeBegin(strokeId: sid, authorId: bot.id, tool: .pen,
                                       color: color, width: 6, page: 1, start: pts[0]))
            var i = 1
            while i < pts.count {
                let chunk = Array(pts[i..<min(i + 6, pts.count)])
                await emitDoc(.strokePoints(strokeId: sid, delta: chunk, interrupted: false))
                // cursor sigue la punta
                await core.handleEphemeral(fromUserId: bot.id,
                    .cursorMove(userId: bot.id, point: chunk.last ?? pts[0],
                                tMs: Int64(Date().timeIntervalSince1970 * 1000)))
                try? await Task.sleep(for: .milliseconds(140))
                i += 6
            }
            await emitDoc(.strokeEnd(strokeId: sid))
            try? await Task.sleep(for: .milliseconds(200))
            await emitControl(.pencilRelease(userId: bot.id))
            if n % 3 == 0, let p = await core.presence(of: bot.id) {
                let toggled = ParticipantPresence(userId: p.userId, micOn: p.micOn, camOn: p.camOn,
                                                  handRaised: !p.handRaised, inCall: p.inCall,
                                                  reconnectingSinceMs: p.reconnectingSinceMs)
                await core.handleEphemeral(fromUserId: bot.id, .presence(toggled))
            }
        }
    }

    private func emitDoc(_ e: DocEvent) async {
        if latencyMs > 0 { try? await Task.sleep(for: .milliseconds(latencyMs)) }
        await core.handleDoc(fromUserId: bot.id, clientMsgId: UUID().uuidString, event: e)
    }
    private func emitControl(_ c: ControlEvent) async {
        if latencyMs > 0 { try? await Task.sleep(for: .milliseconds(latencyMs)) }
        await core.handleControl(fromUserId: bot.id, event: c)
    }
}
