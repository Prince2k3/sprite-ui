import ECSCore
import Foundation
import Observation

/// Destinations hosted by `View.gameCenter(_:)`. Account checks and
/// matchmaking always follow an explicit application action.
public enum GameCenterDestination: Equatable, Sendable {
    case signIn
    case matchmaking
    /// Apple’s native turn-based match browser; a local list in preview mode.
    case turnBased
    case achievements
    case leaderboards
    case leaderboard(String)
    case setup
    case activities, activityDefinition(String), challenges, challengeOverview, challengeDefinition(String)
}

/// One application-scoped entry point for Game Center's basic services.
///
/// Retain it in SwiftUI state and install `.gameCenter(services)` on one parent
/// view. Call `present(_:)` from buttons, or `connect(in:schema:request:)` to
/// authenticate, match, and attach a retained replication session to a world.
/// Construction never signs in, presents UI, or contacts Game Center.
@MainActor @Observable
public final class GameCenterServices {
    public let mode: GameCenterServicesMode
    public let multiplayer: GameCenterMultiplayer
    public let achievements: GameCenterAchievements
    public let leaderboards: GameCenterLeaderboards
    public let turnBased: GameCenterTurnBasedMatches
    /// Explicit reporting of player-owned quests and local league scores.
    public let progression: GameCenterProgression
    /// Explicit activity lifecycle and pending system intents.
    public let activities: GameCenterActivities
    /// Native challenge metadata and explicit attempt reporting.
    public let challenges: GameCenterChallenges
    public private(set) var destination: GameCenterDestination? {
        didSet { if oldValue != destination { presentationRevision &+= 1 } }
    }
    /// Activity-based party matchmaking and explicit prepared-world handoff.
    public let party: GameCenterParty
    /// The active ordinary or activity-party replication session.
    public var networkSession: NetworkSession? { party.networkSession ?? attachedSession }
    private var attachedSession: NetworkSession?
    public private(set) var lastError: GameCenterServiceError?
    public private(set) var matchRequest = GameCenterMatchRequest()
    /// Player counts and group used by the next turn-based browser.
    public private(set) var turnBasedMatchRequest = GameCenterMatchRequest()
    public var isPreview: Bool { context.isPreview }
    /// Platform and runtime support, independent of preview mode or account state.
    public var capabilities: GameCenterCapabilities { .current }
    public var isAuthenticated: Bool { isPreview || multiplayer.authenticationState == .authenticated }
    public var localPlayer: NetworkPeer? {
        if case .preview(let player) = mode { return player }
        return multiplayer.localPeer
    }
    @ObservationIgnored private let context: GameCenterServiceContext
    @ObservationIgnored private var pendingDestination: GameCenterDestination?
    @ObservationIgnored private var authenticationDeadline: Task<Void, Never>?
    @ObservationIgnored var authenticationCheckTimeout: Duration = .seconds(15)
    @ObservationIgnored private weak var pendingWorld: World?
    @ObservationIgnored private var pendingSchema: NetworkReplicationSchema?
    @ObservationIgnored private var pendingConfiguration: NetworkSessionConfiguration?
    @ObservationIgnored private var pendingReplicationPolicy: NetworkReplicationPolicy?
    @ObservationIgnored private var pendingReplicationBudget: NetworkReplicationBudget?
    @ObservationIgnored private var lastAuthenticatedPlayer: NetworkPeerID?
    private(set) var presentationRevision: UInt64 = 0

    var presentsServiceSheet: Bool {
        guard let destination else { return false }
        if isPreview { return true }
        return capabilities.route(for: destination, isPreview: isPreview).usesSheet
    }

    var nativeDashboardDestination: GameCenterDestination? {
        guard !isPreview, let destination, capabilities.route(for: destination) == .nativeDashboard else { return nil }
        return destination
    }

    var presentsNativeTurnBasedMatchmaker: Bool {
        !isPreview && destination == .turnBased && capabilities.supportsNativeTurnBasedMatchmaker
    }

    public convenience init(mode: GameCenterServicesMode = .live) {
        self.init(mode: mode, authenticationCoordinator: nil)
    }

    init(mode: GameCenterServicesMode, authenticationCoordinator: GameCenterMultiplayer?) {
        self.mode = mode
        let context = GameCenterServiceContext(mode: mode)
        self.context = context
        multiplayer = authenticationCoordinator ?? (context.isPreview
            ? GameCenterMultiplayer(authenticationDriver: .live, permitsAuthentication: false)
            : GameCenterMultiplayer())
        achievements = GameCenterAchievements(context: context)
        leaderboards = GameCenterLeaderboards(context: context)
        turnBased = GameCenterTurnBasedMatches(context: context)
        progression = GameCenterProgression(context: context, achievements: achievements, leaderboards: leaderboards)
        activities = GameCenterActivities(context: context)
        challenges = GameCenterChallenges(context: context, leaderboards: leaderboards)
        party = GameCenterParty(context: context, activities: activities, multiplayer: multiplayer)
        party.canBegin = { [weak self] in
            guard let self else { return false }
            guard self.pendingSchema == nil, self.attachedSession == nil, self.multiplayer.transport == nil,
                  self.destination != .matchmaking else { return false }
            switch self.multiplayer.matchmakingState { case .idle, .failed: return true; default: return false }
        }
    }

    isolated deinit { shutdown() }

    /// An account-free local environment for previews and examples. These
    /// services never connect to Apple or emulate a production multiplayer host.
    public static func preview(player: NetworkPeer = .init(id: .init(rawValue: "preview-player"), displayName: "Preview player")) -> GameCenterServices {
        GameCenterServices(mode: .preview(player: player))
    }

    /// Requests a service screen. Live destinations check the account silently.
    /// If sign-in is required, the host shows Settings guidance in an alert.
    public func present(_ destination: GameCenterDestination) {
        lastError = nil
        guard isPreview || capabilities.route(for: destination) != .unavailable else {
            lastError = .unavailable; return
        }
        if destination == .matchmaking, party.isActive { lastError = .operationInProgress; return }
        switch destination {
        case .activities, .activityDefinition:
            guard isPreview || GameCenterActivities.isSupported else { lastError = .unavailable; return }
        case .challenges, .challengeOverview, .challengeDefinition:
            guard isPreview || GameCenterChallenges.isSupported else { lastError = .unavailable; return }
        default: break
        }
        switch destination {
        case .activityDefinition(let id), .challengeDefinition(let id):
            do { try validateGameCenterIdentifier(id) } catch { recordFailure(error); return }
        default: break
        }
        if destination != .matchmaking && destination != .signIn {
            pendingWorld = nil; pendingSchema = nil; pendingConfiguration = nil; pendingReplicationPolicy = nil; pendingReplicationBudget = nil
        }
        if isPreview || destination == .setup || isAuthenticated {
            authenticationDeadline?.cancel(); authenticationDeadline = nil
            pendingDestination = nil
            self.destination = (!isPreview && destination == .signIn) ? nil : destination
        } else {
            // Checking an account must never mount a sign-in sheet. GameKit may
            // supply a login controller; the host turns that into Settings guidance.
            pendingDestination = destination
            self.destination = nil
            authenticationDeadline?.cancel()
            authenticationDeadline = Task { [weak self, delay = authenticationCheckTimeout] in
                do { try await Task.sleep(for: delay) } catch { return }
                self?.authenticationTimedOut()
            }
            multiplayer.authenticate()
            authenticationDidChange()
        }
    }

    /// Configures a real-time match request before presenting its built-in UI.
    public func presentMatchmaking(_ request: GameCenterMatchRequest = .init()) throws {
        #if os(watchOS)
        guard isPreview else { throw GameCenterServiceError.unavailable }
        #endif
        try request.validate()
        guard !party.isActive, networkSession == nil, multiplayer.transport == nil else { throw GameCenterServiceError.operationInProgress }
        matchRequest = request
        present(.matchmaking)
    }

    /// Opens Apple's turn-based match browser directly from the installed
    /// `.gameCenter(services)` host. Requests wait for the account check.
    /// Observe `turnBased.selectedMatch` to open the selected game.
    public func presentTurnBasedMatchmaking(_ request: GameCenterMatchRequest = .init()) throws {
        guard isPreview || capabilities.supportsNativeTurnBasedMatchmaker else {
            throw GameCenterServiceError.unavailable
        }
        _ = try request.nativeTurnBasedRequest()
        guard destination != .turnBased, pendingDestination != .turnBased else {
            throw GameCenterServiceError.operationInProgress
        }
        turnBasedMatchRequest = request
        present(.turnBased)
    }

    /// Starts the user-driven account check/matchmaking flow and automatically creates
    /// the appropriate host/client session when the complete match is ready.
    /// The world is held weakly until then. Install the SwiftUI modifier first.
    public func connect(in world: World, schema: NetworkReplicationSchema = .init(),
                        request: GameCenterMatchRequest = .init(),
                        configuration: NetworkSessionConfiguration = .init(),
                        replicationPolicy: NetworkReplicationPolicy = .all, replicationBudget: NetworkReplicationBudget? = nil) throws {
        #if os(watchOS)
        throw GameCenterServiceError.unavailable
        #else
        guard !isPreview else { throw GameCenterServiceError.unavailable }
        guard !party.isActive, pendingSchema == nil, networkSession == nil, multiplayer.transport == nil else {
            throw GameCenterServiceError.operationInProgress
        }
        try request.validate()
        pendingWorld = world; pendingSchema = schema; pendingConfiguration = configuration
        pendingReplicationPolicy = replicationPolicy; pendingReplicationBudget = replicationBudget
        matchRequest = request
        present(.matchmaking)
        #endif
    }

    /// Attaches an already-ready Game Center match, choosing authority and
    /// retaining the resulting session. Existing low-level APIs remain usable.
    @discardableResult
    public func startSession(in world: World, schema: NetworkReplicationSchema = .init(),
                             configuration: NetworkSessionConfiguration = .init(),
                             replicationPolicy: NetworkReplicationPolicy = .all, replicationBudget: NetworkReplicationBudget? = nil) throws -> NetworkSession {
        guard multiplayer.matchmakingState == .ready, let transport = multiplayer.transport,
              let host = multiplayer.hostPeerID else { throw GameCenterServiceError.notFound }
        return try attachSession(in: world, transport: transport, host: host, schema: schema, configuration: configuration, replicationPolicy: replicationPolicy, replicationBudget: replicationBudget)
    }

    @discardableResult
    func attachSession(in world: World, transport: any NetworkTransport, host: NetworkPeerID,
                       schema: NetworkReplicationSchema = .init(),
                       configuration: NetworkSessionConfiguration = .init(),
                             replicationPolicy: NetworkReplicationPolicy = .all, replicationBudget: NetworkReplicationBudget? = nil) throws -> NetworkSession {
        guard !party.isActive, networkSession == nil else { throw GameCenterServiceError.operationInProgress }
        let role: NetworkSession.Role = transport.localPeer.id == host ? .host : .client(host: host)
        let session = NetworkSession(world: world, transport: transport, role: role, schema: schema, configuration: configuration, replicationPolicy: replicationPolicy, replicationBudget: replicationBudget)
        try session.start(); attachedSession = session
        return session
    }

    /// Acknowledges the current service error without changing a match or session.
    public func dismissError() { lastError = nil }

    /// Dismisses only this service flow. A ready match is retained until
    /// disconnect; cancelling authentication/matchmaking discards its pending world.
    public func dismiss() {
        let previous = destination
        let wasCheckingAccount = pendingDestination != nil && !isAuthenticated
        authenticationDeadline?.cancel(); authenticationDeadline = nil
        destination = nil; pendingDestination = nil
        if previous == .signIn || wasCheckingAccount { multiplayer.cancelAuthentication() }
        if previous == .matchmaking { multiplayer.cancelMatchmaking() }
        pendingWorld = nil; pendingSchema = nil; pendingConfiguration = nil; pendingReplicationPolicy = nil; pendingReplicationBudget = nil
    }

    /// Stops replication before releasing the native match. Local host entities
    /// remain, following NetworkSession's normal teardown contract.
    public func disconnect() {
        party.leave()
        if destination == .matchmaking || pendingDestination == .matchmaking { dismiss() }
        attachedSession?.stop(); attachedSession = nil
        pendingWorld = nil; pendingSchema = nil; pendingConfiguration = nil; pendingReplicationPolicy = nil; pendingReplicationBudget = nil
        multiplayer.disconnect()
    }

    /// Invalidates pending service results and releases this app's listeners and
    /// presentation. It never signs the person out of their system account.
    public func shutdown() {
        dismiss(); disconnect(); context.invalidate()
        achievements.reset(); leaderboards.reset(); turnBased.reset()
        activities.reset(); challenges.reset()
        multiplayer.shutdown(); lastAuthenticatedPlayer = nil
    }

    func authenticationDidChange() {
        guard !isPreview else { return }
        if pendingDestination != nil {
            #if !os(watchOS)
            if multiplayer.authenticationController != nil {
                failAuthentication(.notAuthenticated)
                return
            }
            #endif
            if case .failed(let message) = multiplayer.authenticationState {
                failAuthentication(.gameCenter(message))
                return
            }
            if multiplayer.authenticationState == .unauthenticated {
                failAuthentication(.notAuthenticated)
                return
            }
        }
        updateAuthenticatedIdentity(isAuthenticated ? multiplayer.localPeer?.id : nil)
        if isAuthenticated {
            authenticationDeadline?.cancel(); authenticationDeadline = nil
            do { try turnBased.start() } catch { recordFailure(error) }
            if GameCenterActivities.isSupported {
                do { try activities.startListening() } catch { recordFailure(error) }
            }
            if let next = pendingDestination {
                pendingDestination = nil
                destination = next == .signIn ? nil : next
            }
        }
    }

    func authenticationTimedOut() {
        guard pendingDestination != nil, !isAuthenticated else { return }
        failAuthentication(.timedOut)
    }

    private func failAuthentication(_ error: GameCenterServiceError) {
        dismiss()
        multiplayer.cancelAuthentication()
        updateAuthenticatedIdentity(nil)
        recordFailure(error)
    }

    // Identity is independent of the status enum: switching accounts can keep
    // `.authenticated` throughout the transition.
    func updateAuthenticatedIdentity(_ player: NetworkPeerID?) {
        if let previous = lastAuthenticatedPlayer, player != previous {
            dismiss(); disconnect(); context.invalidate()
            achievements.reset(); leaderboards.reset(); turnBased.reset()
            activities.reset(); challenges.reset()
        }
        lastAuthenticatedPlayer = player
    }

    func matchmakingDidChange() {
        switch multiplayer.matchmakingState {
        case .ready:
            if let schema = pendingSchema {
                guard let world = pendingWorld else {
                    lastError = .cancelled; disconnect(); destination = nil; return
                }
                do { try startSession(in: world, schema: schema, configuration: pendingConfiguration ?? .init(), replicationPolicy: pendingReplicationPolicy ?? .all, replicationBudget: pendingReplicationBudget) }
                catch { lastError = gameCenterServiceFailure(error); disconnect() }
            }
            pendingWorld = nil; pendingSchema = nil; pendingConfiguration = nil; pendingReplicationPolicy = nil; pendingReplicationBudget = nil
            if destination == .matchmaking { destination = nil }
        case .idle, .failed:
            if multiplayer.transport == nil { attachedSession?.stop(); attachedSession = nil }
        case .matchmaking, .waitingForPlayers: break
        }
    }

    func recordFailure(_ error: any Error) { lastError = gameCenterServiceFailure(error) }

    func performPresentationAction(revision: UInt64?, _ action: () -> Void) {
        if let revision {
            guard destination != nil, presentationRevision == revision else { return }
        }
        action()
    }

    func finishPresentation(revision: UInt64, error: (any Error)? = nil) {
        guard destination != nil, presentationRevision == revision else { return }
        if let error { recordFailure(error) }
        dismiss()
    }
}
