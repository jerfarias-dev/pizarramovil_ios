import Foundation
import Domain
import CoreKit

/// Estado de llamada con MockCallEngine (F4): tiles = avatar + estado mic/cam;
/// controles viajan por el canal `ephemeral` del contrato (presence.update).
/// En F7, si el grupo elige LiveKit, CallEngine real reemplaza a MockCallEngine
/// manteniendo esta API (join/setMic/setCam/publisher).
public struct CallTile: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let avatar: String
    public let micOn: Bool
    public let camOn: Bool
    public let isTeacher: Bool
    public init(id: String, name: String, avatar: String, micOn: Bool, camOn: Bool, isTeacher: Bool) {
        self.id = id; self.name = name; self.avatar = avatar
        self.micOn = micOn; self.camOn = camOn; self.isTeacher = isTeacher
    }
}

public actor MockCallEngine {
    private var tiles: [CallTile] = []
    private let stream: AsyncStream<[CallTile]>
    private let cont: AsyncStream<[CallTile]>.Continuation
    public let maxVisibleTiles = 6
    private let meId: String
    private let channel: any RealtimeChannel
    private let allUsers: [User]
    private var presence: [String: ParticipantPresence]

    public init(meId: String, channel: any RealtimeChannel,
                participants: [ParticipantPresence], allUsers: [User]) {
        self.meId = meId; self.channel = channel; self.allUsers = allUsers
        self.presence = Dictionary(uniqueKeysWithValues: participants.map { ($0.userId, $0) })
        var captured: AsyncStream<[CallTile]>.Continuation!
        self.stream = AsyncStream(bufferingPolicy: .bufferingNewest(1)) { captured = $0 }
        self.cont = captured
        self.tiles = []
        rebuildLocked()
    }

    public nonisolated var tilesPublisher: AsyncStream<[CallTile]> { stream }

    public func join() { rebuildLocked() }
    public func leave() {}

    public func setMic(_ on: Bool) async {
        var p = presence[meId] ?? ParticipantPresence(userId: meId, micOn: false, camOn: false,
                                                       handRaised: false, inCall: true)
        p.micOn = on; presence[meId] = p
        await channel.send(ephemeral: .presence(p))
        rebuildLocked()
    }
    public func setCam(_ on: Bool) async {
        var p = presence[meId] ?? ParticipantPresence(userId: meId, micOn: false, camOn: false,
                                                       handRaised: false, inCall: true)
        p.camOn = on; presence[meId] = p
        await channel.send(ephemeral: .presence(p))
        rebuildLocked()
    }

    /// presencia remota desde el bus (VM la alimenta).
    public func applyPresence(_ p: ParticipantPresence) {
        presence[p.userId] = p
        rebuildLocked()
    }

    private func rebuildLocked() {
        let ordered = presence.values.sorted { a, b in
            (allUsers.first { $0.id == a.userId }?.role == .teacher ? 0 : 1)
                < (allUsers.first { $0.id == b.userId }?.role == .teacher ? 0 : 1)
        }
        tiles = ordered.prefix(maxVisibleTiles).map { p in
            let u = allUsers.first { $0.id == p.userId }
            return CallTile(id: p.userId, name: u?.name ?? p.userId, avatar: u?.avatar ?? "?",
                            micOn: p.micOn, camOn: p.camOn, isTeacher: u?.role == .teacher)
        }
        cont.yield(tiles)
    }
}
