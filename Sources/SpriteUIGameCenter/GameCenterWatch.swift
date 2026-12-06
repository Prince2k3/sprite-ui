#if os(watchOS)
import ECSCore
import Foundation
@preconcurrency import GameKit
import Observation

/// watchOS supports account services and turn-based games, but not GKMatch.
/// Authentication uses GameKit's controller-free watchOS handler.
@MainActor @Observable
public final class GameCenterMultiplayer {
    public private(set) var authenticationState: GameCenterAuthenticationState = .unauthenticated
    public private(set) var matchmakingState: GameCenterMatchmakingState = .idle
    public private(set) var localPeer: NetworkPeer?
    public var transport: GameCenterTransport? { nil }
    public var hostPeerID: NetworkPeerID? { nil }
    public var hasPendingInvite: Bool { false }
    public var pendingInviterName: String? { nil }

    @ObservationIgnored private static weak var owner: GameCenterMultiplayer?
    @ObservationIgnored private static var ownerLease: UUID?
    @ObservationIgnored private let ownershipLease = UUID()
    @ObservationIgnored private var authenticationAttempt = GameCenterAttempt()
    @ObservationIgnored private let authenticationDriver: GameCenterAuthenticationDriver
    @ObservationIgnored private let permitsAuthentication: Bool

    public init() { authenticationDriver = .live; permitsAuthentication = true }
    init(authenticationDriver: GameCenterAuthenticationDriver, permitsAuthentication: Bool = true) {
        self.authenticationDriver = authenticationDriver
        self.permitsAuthentication = permitsAuthentication
    }
    isolated deinit { shutdown() }

    public func authenticate() {
        guard permitsAuthentication else {
            authenticationState = .failed("Game Center sign-in is unavailable in local preview mode.")
            return
        }
        guard authenticationState != .authenticating, authenticationState != .authenticated else { return }
        guard Self.owner == nil || Self.owner === self else {
            authenticationState = .failed(GameCenterError.operationInProgress.localizedDescription)
            return
        }
        Self.owner = self; Self.ownerLease = ownershipLease
        let token = authenticationAttempt.begin()
        authenticationState = .authenticating
        authenticationDriver.start { [weak self] _, error in
            guard let self, Self.owner === self, self.authenticationAttempt.accepts(token) else { return }
            let player = GKLocalPlayer.local
            guard error == nil, player.isAuthenticated, !player.spriteUIPlayerID.isEmpty else {
                self.localPeer = nil
                self.authenticationState = error.map(GameCenterAuthenticationState.failed) ?? .unauthenticated
                return
            }
            self.localPeer = .init(id: .init(rawValue: player.spriteUIPlayerID), displayName: player.displayName)
            self.authenticationState = .authenticated
        }
    }

    public func cancelAuthentication() {
        switch authenticationState {
        case .unauthenticated, .authenticating, .failed: break
        default: return
        }
        authenticationAttempt.cancel(); authenticationState = .unauthenticated
        releaseAuthentication()
    }
    public func findMatch(_ request: GameCenterMatchRequest = .init()) throws { throw GameCenterError.unavailable }
    public func acceptPendingInvite() throws { throw GameCenterError.unavailable }
    public func declinePendingInvite() {}
    public func cancelMatchmaking() {}
    public func disconnect() {}
    public func shutdown() {
        authenticationAttempt.cancel(); localPeer = nil; authenticationState = .unauthenticated
        releaseAuthentication()
    }
    private func releaseAuthentication() {
        guard Self.ownerLease == ownershipLease else { return }
        authenticationDriver.cancel(); Self.owner = nil; Self.ownerLease = nil
    }
}

/// No instances can be obtained on watchOS because GameKit excludes GKMatch.
/// The type remains usable in shared service signatures.
@MainActor
public final class GameCenterTransport: NetworkTransport {
    nonisolated public static let maximumReliablePayloadBytes = 48_000
    nonisolated public static let maximumUnreliablePayloadBytes = 1_000
    public let localPeer: NetworkPeer
    public let hostPeerID: NetworkPeerID
    public var connectedPeers: [NetworkPeer] { [] }
    public var isConnected: Bool { false }
    public var onEvent: (@MainActor (NetworkTransportEvent) -> Void)?
    var onDisconnect: (@MainActor (String?) -> Void)?
    private init(localPeer: NetworkPeer, hostPeerID: NetworkPeerID) {
        self.localPeer = localPeer; self.hostPeerID = hostPeerID
    }
    public func send(_ data: Data, to peer: NetworkPeerID, reliably: Bool) throws { throw GameCenterError.unavailable }
    public func disconnect() {}
}
#endif
