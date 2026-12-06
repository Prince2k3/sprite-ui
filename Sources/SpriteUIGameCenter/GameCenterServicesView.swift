import SwiftUI
@preconcurrency import GameKit

private struct GameCenterServicesEnvironmentKey: EnvironmentKey {
    static let defaultValue: GameCenterServices? = nil
}

private struct GameCenterPresentationRevisionKey: EnvironmentKey {
    static let defaultValue: UInt64? = nil
}

extension EnvironmentValues {
    var gameCenterPresentationRevision: UInt64? {
        get { self[GameCenterPresentationRevisionKey.self] }
        set { self[GameCenterPresentationRevisionKey.self] = newValue }
    }
    /// The app-scoped services installed by `View.gameCenter(_:)`.
    public var gameCenterServices: GameCenterServices? {
        get { self[GameCenterServicesEnvironmentKey.self] }
        set { self[GameCenterServicesEnvironmentKey.self] = newValue }
    }
}

extension View {
    /// Installs the shared environment and one presentation host. Apply once to
    /// a stable parent view; present destinations through the services object.
    /// Native dashboards and turn-based matchmaking use the existing window
    /// without an intermediate sheet.
    /// No authentication or matchmaking starts just because a view appears.
    public func gameCenter(_ services: GameCenterServices) -> some View {
        modifier(GameCenterServicesModifier(services: services))
    }
}

@MainActor
private struct GameCenterServicesModifier: ViewModifier {
    let services: GameCenterServices
    @Environment(\.scenePhase) private var scenePhase
    @State private var sheets = GameCenterServiceSheetState()
    func body(content: Content) -> some View {
        let sheetCycle = sheets.cycle
        content
            .environment(\.gameCenterServices, services)
            .background {
                if sheetCycle == nil, let destination = services.nativeDashboardDestination {
                    let revision = services.presentationRevision
                    GameCenterDashboardPresentation(destination: destination, isCurrent: {
                        services.presentationRevision == revision && services.nativeDashboardDestination == destination
                    }) {
                        services.finishPresentation(revision: revision)
                    } failed: {
                        services.finishPresentation(revision: revision, error: GameCenterServiceError.unavailable)
                    }
                    .id(revision)
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .background {
                if sheetCycle == nil, services.presentsNativeTurnBasedMatchmaker {
                    let revision = services.presentationRevision
                    GameCenterTurnBasedPresentation(service: services.turnBased, request: services.turnBasedMatchRequest,
                        isCurrent: {
                            services.presentationRevision == revision && services.presentsNativeTurnBasedMatchmaker
                        }, finished: { error in
                            services.finishPresentation(revision: revision, error: error)
                        })
                        .id(revision)
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .sheet(isPresented: Binding(get: { sheets.cycle?.isPresented == true }, set: { presented in
                if !presented, let id = sheetCycle?.id, let revision = sheets.requestDismissal(cycleID: id) {
                    services.finishPresentation(revision: revision)
                }
            }), onDismiss: { if let id = sheetCycle?.id { sheets.dismissed(cycleID: id) } }) {
                if let sheetCycle {
                    GameCenterServicesSheet(services: services, destination: sheetCycle.request.destination,
                                            revision: sheetCycle.request.revision)
                        .onAppear { sheets.appeared(cycleID: sheetCycle.id) }
                }
            }
            .alert("Game Center", isPresented: Binding(get: {
                services.lastError != nil && sheets.cycle == nil && services.destination == nil
            }, set: { if !$0 { services.dismissError() } })) {
                Button("OK", role: .cancel) { services.dismissError() }
            } message: {
                Text(services.lastError?.localizedDescription ?? "")
            }
            .onChange(of: services.presentationRevision, initial: true) { _, revision in
                let request = services.presentsServiceSheet ? services.destination.map {
                    GameCenterServiceSheetState.Request(revision: revision, destination: $0)
                } : nil
                sheets.update(request)
            }
            .onChange(of: services.multiplayer.authenticationState, initial: true) { _, _ in services.authenticationDidChange() }
            #if !os(watchOS)
            .onChange(of: services.multiplayer.authenticationController.map(ObjectIdentifier.init)) { _, _ in services.authenticationDidChange() }
            #endif
            .onChange(of: services.multiplayer.localPeer?.id) { _, _ in services.authenticationDidChange() }
            .onChange(of: services.multiplayer.matchmakingState) { _, _ in services.matchmakingDidChange() }
            .onChange(of: scenePhase) { _, phase in if phase == .background { services.party.applicationDidEnterBackground() } }
            .onDisappear { services.shutdown() }
    }
}

/// Ready-made entry buttons for an app's menu. Install `.gameCenter(services)`
/// on a parent, then use this view or call `services.present(_:)` yourself.
@MainActor
public struct GameCenterServicesView: View {
    private let services: GameCenterServices
    public init(services: GameCenterServices) { self.services = services }
    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(services.isPreview ? "Game services · local preview" : "Game Center").font(.headline)
            Text(services.localPlayer?.displayName ?? "Sign in to use your Game Center account")
                .font(.subheadline).foregroundStyle(.secondary)
            LazyVGrid(columns: menuColumns, spacing: 8) {
                Button("Sign in") { services.present(.signIn) }
                Button(services.capabilities.supportsRealTimeMatches ? "Real-time match" : "Real-time unavailable on watchOS") {
                    services.present(.matchmaking)
                }
                .disabled(!services.capabilities.supportsRealTimeMatches)
                Button("Turn-based games") { services.present(.turnBased) }
                    .disabled(!services.isPreview && !services.capabilities.supportsNativeTurnBasedMatchmaker)
                Button("Achievements") { services.present(.achievements) }
                    .disabled(!services.isPreview && !services.capabilities.supportsNativeDashboard)
                Button("Leaderboards") { services.present(.leaderboards) }
                    .disabled(!services.isPreview && !services.capabilities.supportsNativeDashboard)
                Button("Activities") { services.present(.activities) }
                    .disabled(!services.isPreview && !GameCenterActivities.isSupported)
                Button("Challenges") { services.present(.challenges) }
                    .disabled(!services.isPreview && !GameCenterChallenges.isSupported)
                Button("Setup help") { services.present(.setup) }
            }.buttonStyle(.bordered)
        }
    }
    private var menuColumns: [GridItem] {
        #if os(watchOS)
        [GridItem(.flexible())]
        #elseif os(tvOS)
        [GridItem(.adaptive(minimum: 300), spacing: 24)]
        #else
        [GridItem(.adaptive(minimum: 150))]
        #endif
    }

}

@MainActor
private struct GameCenterServicesSheet: View {
    let services: GameCenterServices
    let destination: GameCenterDestination
    let revision: UInt64
    var body: some View {
        Group {
            switch destination {
            case .signIn:
                if services.isPreview {
                    message(title: "Local preview", text: "Preview services use a local identity. No Game Center sign-in is needed.")
                } else { EmptyView() }
            case .matchmaking:
                if services.isPreview {
                    message(title: "Local preview", text: "Real-time Game Center matchmaking needs two signed-in accounts. Use InMemoryNetwork to preview entity replication without an account.")
                } else { GameCenterMatchmakingView(multiplayer: services.multiplayer, request: services.matchRequest) }
            case .turnBased:
                GameCenterTurnBasedMatchmakingView(service: services.turnBased, request: services.turnBasedMatchRequest)
            case .activities:
                GameCenterActivitiesView(services: services)
            case .challenges:
                GameCenterChallengesView(services: services)
            case .achievements, .leaderboards, .leaderboard, .activityDefinition, .challengeOverview, .challengeDefinition:
                if services.capabilities.route(for: destination, isPreview: services.isPreview) == .data {
                    GameCenterProgressDataView(services: services, destination: destination)
                        .id(revision)
                } else if services.isPreview {
                    message(title: "Local preview", text: "Preview progress, scores, activities, and challenge attempts stay on this device. Native invitations and friend challenges require configured Game Center resources and an account.")
                }
            case .setup:
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Text("Game Center setup").font(.title2.bold())
                        Text("Bundle ID: \(Bundle.main.bundleIdentifier ?? "Missing")")
                            #if !os(tvOS) && !os(watchOS)
                            .textSelection(.enabled)
                            #endif
                        Text("1. Enable Game Center in your app target’s Signing & Capabilities, using your development team.")
                        Text("2. Configure the matching app and Game Center app version in App Store Connect. Enable compatible versions for multiplayer.")
                        Text("3. Create achievement and leaderboard identifiers there, or test their GameKit configuration in Xcode.")
                        Text("Activities and challenges additionally require iOS/macOS 26+, configured definitions, and early application routing for incoming activities. Native multi-account verification is separate from previews.")
                        Text("4. For a sandboxed Mac app, permit incoming and outgoing network connections.")
                        Text("5. Run the bundled check-game-center-setup.py tool against the built app to inspect its signed entitlements. Server configuration requires a separate check in App Store Connect.")
                        Text("Preview mode tests local behavior. Verify live services in a signed build using your Game Center test accounts.").foregroundStyle(.secondary)
                        Button("Done") { services.finishPresentation(revision: revision) }.buttonStyle(.borderedProminent)
                    }.padding()
                }
            }
        }
        .environment(\.gameCenterPresentationRevision, revision)
        .disabled(services.presentationRevision != revision)
        .allowsHitTesting(services.presentationRevision == revision)
        #if os(tvOS)
        .frame(minWidth: 640, minHeight: 480)
        #elseif !os(watchOS)
        .frame(minWidth: 320, minHeight: 240)
        #endif
    }
    private func message(title: String, text: String) -> some View {
        VStack(spacing: 16) {
            Text(title).font(.headline)
            Text(text).multilineTextAlignment(.center)
            Button("Done") { services.finishPresentation(revision: revision) }
        }.padding()
    }
}

#if !os(watchOS)
/// Observe before triggering: GameKit can call its completion while visible or
/// without having presented anything. Neither callback means "user dismissed".
@MainActor
private final class GameCenterDashboardObserver {
    private let events = GameCenterDashboardEvents()
    private var observation: NSKeyValueObservation?
    private let finished: @MainActor () -> Void
    private let failed: @MainActor () -> Void

    init(finished: @escaping @MainActor () -> Void, failed: @escaping @MainActor () -> Void) {
        self.finished = finished
        self.failed = failed
    }

    func start(_ destination: GameCenterDestination) {
        let accessPoint = GKAccessPoint.shared
        let events = events
        observation = accessPoint.observe(\.isPresentingGameCenter, options: [.new]) { [weak self, events] _, change in
            guard let isPresenting = change.newValue else { return }
            events.presentationChanged(isPresenting: isPresenting)
            DispatchQueue.main.async { [weak self] in self?.deliverResult() }
        }
        triggerDashboard(destination, finished: { [weak self] in
            guard let self else { return }
            events.triggerCompleted(isPresenting: accessPoint.isPresentingGameCenter)
            self.deliverResult()
        }, failed: { [weak self] in
            events.failedToStart()
            self?.deliverResult()
        })
    }

    func cancel() {
        events.cancel()
        observation?.invalidate()
        observation = nil
    }

    private func deliverResult() {
        guard let result = events.takeResult() else { return }
        cancel()
        switch result {
        case .finished: finished()
        case .unavailable: failed()
        }
    }
}

@MainActor
private func triggerDashboard(_ destination: GameCenterDestination, finished: @escaping @MainActor () -> Void, failed: @escaping @MainActor () -> Void) {
    let completion = { @Sendable in DispatchQueue.main.async { finished() } }
    switch destination {
    case .activityDefinition(let id):
        #if os(tvOS) || os(visionOS)
        failed()
        #else
        if #available(iOS 26, macCatalyst 26, macOS 26, tvOS 26, visionOS 26, watchOS 26, *) { GKAccessPoint.shared.trigger(gameActivityDefinitionID: id, handler: completion) }
        else { failed() }
        #endif
    case .challengeDefinition(let id):
        #if os(tvOS) || os(visionOS)
        failed()
        #else
        if #available(iOS 26, macCatalyst 26, macOS 26, tvOS 26, visionOS 26, watchOS 26, *) { GKAccessPoint.shared.trigger(challengeDefinitionID: id, handler: completion) }
        else { failed() }
        #endif
    case .challengeOverview:
        #if os(tvOS) || os(visionOS)
        failed()
        #else
        if #available(iOS 26, macCatalyst 26, macOS 26, tvOS 26, visionOS 26, watchOS 26, *) { GKAccessPoint.shared.triggerForChallenges(handler: completion) }
        else { failed() }
        #endif
    case .achievements: GKAccessPoint.shared.trigger(state: .achievements, handler: completion)
    case .leaderboard(let id): GKAccessPoint.shared.trigger(leaderboardID: id, playerScope: .global, timeScope: .allTime, handler: completion)
    default: GKAccessPoint.shared.trigger(state: .leaderboards, handler: completion)
    }
}

#endif

#if !os(watchOS)
@MainActor
private func dashboardWindowHost(destination: GameCenterDestination,
                                 isCurrent: @escaping @MainActor () -> Bool,
                                 finished: @escaping @MainActor () -> Void,
                                 failed: @escaping @MainActor () -> Void) -> GameCenterDashboardWindowHost<DashboardWindow> {
    let observer = GameCenterDashboardObserver(finished: finished, failed: failed)
    return GameCenterDashboardWindowHost(isCurrent: isCurrent, begin: { window in
        guard GKLocalPlayer.local.isAuthenticated, !GKAccessPoint.shared.isPresentingGameCenter else { failed(); return }
        GKAccessPoint.shared.parentWindow = window
        observer.start(destination)
    }, end: { observer.cancel() })
}
#endif

#if os(iOS) || os(tvOS) || os(visionOS)
import UIKit
private typealias DashboardWindow = UIWindow

@MainActor
private struct GameCenterDashboardPresentation: UIViewRepresentable {
    let destination: GameCenterDestination
    let isCurrent: @MainActor () -> Bool
    let finished: @MainActor () -> Void
    let failed: @MainActor () -> Void

    func makeCoordinator() -> GameCenterDashboardWindowHost<UIWindow> {
        dashboardWindowHost(destination: destination, isCurrent: isCurrent, finished: finished, failed: failed)
    }
    func makeUIView(context: Context) -> DashboardAnchor {
        let view = DashboardAnchor(frame: .zero)
        view.isHidden = true
        view.isUserInteractionEnabled = false
        let host = context.coordinator
        view.windowChanged = { [weak host] window in host?.attach(to: window) }
        return view
    }
    func updateUIView(_ view: DashboardAnchor, context: Context) { context.coordinator.attach(to: view.window) }
    static func dismantleUIView(_ view: DashboardAnchor, coordinator: GameCenterDashboardWindowHost<UIWindow>) {
        view.windowChanged = nil
        coordinator.cancel()
    }

    final class DashboardAnchor: UIView {
        var windowChanged: (@MainActor (UIWindow?) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            windowChanged?(window)
        }
    }
}
#elseif os(macOS)
import AppKit
private typealias DashboardWindow = NSWindow

@MainActor
private struct GameCenterDashboardPresentation: NSViewRepresentable {
    let destination: GameCenterDestination
    let isCurrent: @MainActor () -> Bool
    let finished: @MainActor () -> Void
    let failed: @MainActor () -> Void

    func makeCoordinator() -> GameCenterDashboardWindowHost<NSWindow> {
        dashboardWindowHost(destination: destination, isCurrent: isCurrent, finished: finished, failed: failed)
    }
    func makeNSView(context: Context) -> DashboardAnchor {
        let view = DashboardAnchor(frame: .zero)
        view.isHidden = true
        let host = context.coordinator
        view.windowChanged = { [weak host] window in host?.attach(to: window) }
        return view
    }
    func updateNSView(_ view: DashboardAnchor, context: Context) { context.coordinator.attach(to: view.window) }
    static func dismantleNSView(_ view: DashboardAnchor, coordinator: GameCenterDashboardWindowHost<NSWindow>) {
        view.windowChanged = nil
        coordinator.cancel()
    }

    final class DashboardAnchor: NSView {
        var windowChanged: (@MainActor (NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            windowChanged?(window)
        }
    }
}
#else
@MainActor
private struct GameCenterDashboardPresentation: View {
    let destination: GameCenterDestination
    let isCurrent: @MainActor () -> Bool
    let finished: @MainActor () -> Void
    let failed: @MainActor () -> Void
    var body: some View { EmptyView().onAppear { failed() } }
}
#endif
