import Foundation

/// Error de dominio único para ambas plataformas (misma taxonomía que contract/EVENTS.md).
public struct AppError: Error, Equatable, Identifiable, Sendable {
    public enum Kind: String, Sendable, Equatable {
        case generic
        case netOffline          // sin ruta OS
        case ladderExhausted     // escalerola agotada -> OFFLINE_LOCAL
        case sessionExpired      // expulsado de la sala
        case rejoinClosed        // ventana de reingreso cerrada
        case notPencilHolder     // op rechazada por servidor
        case sceneStale          // diff insuficiente -> snapshot
        case queueFull           // cola offline 200 ev / 2MB
        case unauthorized
        case notFound
    }
    public let id = UUID()
    public let kind: Kind
    public let message: String
    public let retryable: Bool

    public init(_ kind: Kind, message: String, retryable: Bool = true) {
        self.kind = kind; self.message = message; self.retryable = retryable
    }
}

public typealias AppResult<T> = Result<T, AppError>

// Presenta el mensaje de dominio en alertas/toasts de Foundation y SwiftUI.
extension AppError: LocalizedError {
    public var errorDescription: String? { message }
}
