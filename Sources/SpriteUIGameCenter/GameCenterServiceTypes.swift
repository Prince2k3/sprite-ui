import ECSCore
import Foundation
@preconcurrency import GameKit

/// Live Apple services or an explicitly local, account-free preview identity.
/// Preview data never reaches Game Center and is not a multiplayer server.
public enum GameCenterServicesMode: Hashable, Sendable {
    case live
    case preview(player: NetworkPeer)
}

/// Service failures expressed without exposing GameKit objects.
public enum GameCenterServiceError: Error, Equatable, Sendable, LocalizedError {
    case notAuthenticated, unavailable, invalidIdentifier, invalidValue, invalidData
    case accountChanged, cancelled, operationInProgress, notFound, notYourTurn
    case matchEnded, staleMatch, capacityExceeded
    case activityEnded, attemptUncertain, timedOut
    case gameCenter(String)

    public var errorDescription: String? {
        switch self {
        case .notAuthenticated: "Sign in to Game Center in Settings, then return to the game and try again."
        case .unavailable: "This service is not available in the current environment."
        case .invalidIdentifier: "Provide a nonempty Game Center identifier without control characters."
        case .invalidValue: "The value is outside this service's supported range."
        case .invalidData: "The saved game data is invalid or incompatible."
        case .accountChanged: "The Game Center account changed during the operation."
        case .cancelled: "The service operation was cancelled."
        case .operationInProgress: "Wait for the current operation to finish."
        case .notFound: "The requested game, achievement, or leaderboard was not found."
        case .notYourTurn: "Wait for your turn before changing this match."
        case .matchEnded: "This match has already ended."
        case .staleMatch: "The match changed. Reload it before submitting your turn."
        case .capacityExceeded: "This operation exceeds the configured data limit."
        case .activityEnded: "Start or accept a current activity before changing or finishing it."
        case .timedOut: "The multiplayer operation timed out. Retry explicitly or return to your game menu."
        case .attemptUncertain: "This attempt may already have been reported. Do not retry it automatically."
        case .gameCenter(let message): message
        }
    }
}

@MainActor
final class GameCenterServiceContext {
    struct Operation {
        let player: NetworkPeer
        let generation: UInt64
    }
    let mode: GameCenterServicesMode
    private var generation: UInt64 = 0
    var isPreview: Bool { if case .preview = mode { true } else { false } }

    init(mode: GameCenterServicesMode) { self.mode = mode }

    func begin() throws -> Operation {
        try Task.checkCancellation()
        return Operation(player: try currentPlayer(), generation: generation)
    }

    func validate(_ operation: Operation) throws {
        try Task.checkCancellation()
        try validateIdentity(operation)
    }

    // Cache ownership is independent of cancellation of the task reading it.
    func validateIdentity(_ operation: Operation) throws {
        guard operation.generation == generation else { throw GameCenterServiceError.cancelled }
        guard operation.player.id == (try currentPlayer()).id else { throw GameCenterServiceError.accountChanged }
    }

    private func currentPlayer() throws -> NetworkPeer {
        let player: NetworkPeer
        switch mode {
        case .preview(let value): player = value
        case .live:
            let native = GKLocalPlayer.local
            guard native.isAuthenticated else { throw GameCenterServiceError.notAuthenticated }
            player = NetworkPeer(id: .init(rawValue: native.spriteUIPlayerID), displayName: native.displayName)
        }
        try validateGameCenterIdentifier(player.id.rawValue)
        return player
    }

    func invalidate() { generation &+= 1 }
}

func validateGameCenterIdentifier(_ value: String) throws {
    guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
          value.utf8.count <= 256, !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
        throw GameCenterServiceError.invalidIdentifier
    }
}

func gameCenterServiceFailure(_ error: any Error) -> GameCenterServiceError {
    if let error = error as? GameCenterServiceError { return error }
    if error is CancellationError { return .cancelled }
    return .gameCenter(error.localizedDescription)
}

// watchOS exposes playerID rather than scoped gamePlayerID. Swift's GameKit
// overlay still exposes the local player as GKLocalPlayer.local on watchOS.
// Never synthesize an account identifier or substitute a display name.
extension GKPlayer {
    var spriteUIPlayerID: String {
        #if os(watchOS)
        playerID
        #else
        gamePlayerID
        #endif
    }
}
