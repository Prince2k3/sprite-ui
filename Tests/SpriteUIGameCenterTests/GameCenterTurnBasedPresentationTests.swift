import ECSCore
import Foundation
@preconcurrency import GameKit
@testable import SpriteUIGameCenter
import Testing

@MainActor @Suite struct GameCenterTurnBasedPresentationTests {
    @Test func acknowledgingPresentationErrorKeepsTheSelectedMatch() async throws {
        let services = GameCenterServices.preview()
        let selected = try await services.turnBased.findMatch()
        services.recordFailure(GameCenterServiceError.unavailable)
        #expect(services.lastError == .unavailable)
        services.dismissError()
        #expect(services.lastError == nil)
        #expect(services.turnBased.selectedMatch?.id == selected.id)
    }

    @Test func requestsUseTurnBasedLimitsAndKeepTheirConfiguration() throws {
        let maximum = GKMatchRequest.maxPlayersAllowedForMatch(of: .turnBased)
        let request = GameCenterMatchRequest(minPlayers: 2, maxPlayers: maximum, playerGroup: 72)
        let native = try request.nativeTurnBasedRequest()
        #expect(native.minPlayers == 2 && native.maxPlayers == maximum)
        #expect(native.defaultNumberOfPlayers == maximum && native.playerGroup == 72)
        let services = GameCenterServices.preview()
        try services.presentTurnBasedMatchmaking(request)
        #expect(services.destination == .turnBased)
        #expect(services.turnBasedMatchRequest == request)
        #expect(services.presentsServiceSheet && !services.presentsNativeTurnBasedMatchmaker)
        #expect(throws: GameCenterServiceError.operationInProgress) { try services.presentTurnBasedMatchmaking() }
        services.dismiss()
        #expect(throws: (any Error).self) {
            try services.presentTurnBasedMatchmaking(.init(maxPlayers: maximum + 1))
        }
        #expect(services.destination == nil && services.turnBasedMatchRequest == request)
        #expect(throws: (any Error).self) { try GameCenterMatchRequest(playerGroup: -1).nativeTurnBasedRequest() }
    }

    @Test func liveRequestChecksTheAccountWithoutPresentingCustomUI() throws {
        let services = makeAccountCheckingServices()
        let request = GameCenterMatchRequest(playerGroup: 19)
        if services.capabilities.supportsNativeTurnBasedMatchmaker {
            try services.presentTurnBasedMatchmaking(request)
            #expect(services.destination == nil && !services.presentsServiceSheet)
            #expect(services.turnBasedMatchRequest == request)
            #expect(!services.presentsNativeTurnBasedMatchmaker)
        } else {
            #expect(throws: GameCenterServiceError.unavailable) { try services.presentTurnBasedMatchmaking(request) }
            services.present(.turnBased)
            #expect(services.destination == nil && services.lastError == .unavailable)
        }
        services.dismiss()
        #expect(services.destination == nil)
    }

    @Test func nativeUIStartsOnceAndCancellationCompletesAfterDismissal() throws {
        let fixture = try TurnBasedPresentationFixture()
        let session = fixture.session()
        session.begin(in: fixture.window)
        session.begin(in: fixture.window)
        #expect(fixture.presentations == 1 && fixture.seenWindow === fixture.window)
        let close = try #require(fixture.closed)
        close(nil); close(.unavailable)
        #expect(fixture.dismissals == 1 && fixture.results.isEmpty)
        fixture.dismissed?()
        #expect(fixture.results.count == 1 && fixture.results[0] == nil)
        session.cancel()
        #expect(fixture.dismissals == 1)
    }

    @Test func nativeSelectionLoadsEvenWhenGameKitDidNotActivateTheApp() async throws {
        let fixture = try TurnBasedPresentationFixture()
        let session = fixture.session()
        session.begin(in: fixture.window)
        fixture.browserDismissed = true
        fixture.receive?(.updated(fixture.matchID, didBecomeActive: false))
        fixture.receive?(.updated(fixture.matchID, didBecomeActive: true))
        let selection = try #require(session.selectionTask)
        await selection.value
        #expect(fixture.service.selectedMatch?.id == fixture.matchID)
        #expect(fixture.dismissals == 1)
        fixture.dismissed?()
        #expect(fixture.results.count == 1 && fixture.results[0] == nil)
    }

    @Test func queuedInboxRefreshDoesNotRaceThePlayersSelection() async throws {
        let fixture = try TurnBasedPresentationFixture()
        try fixture.service.start()
        fixture.receive?(.updated(fixture.matchID, didBecomeActive: false))
        let session = fixture.session()
        session.begin(in: fixture.window)
        fixture.browserDismissed = true
        fixture.receive?(.updated(fixture.matchID, didBecomeActive: false))
        let task = try #require(session.selectionTask)
        await task.value
        #expect(fixture.service.selectedMatch?.id == fixture.matchID)
        #expect(fixture.dismissals == 1)
        fixture.dismissed?()
        #expect(fixture.results.count == 1 && fixture.results[0] == nil)
    }

    @Test func backgroundEventOutsideTheBrowserOnlyRefreshesTheInbox() async throws {
        let fixture = try TurnBasedPresentationFixture()
        try fixture.service.start()
        fixture.receive?(.updated(fixture.matchID, didBecomeActive: false))
        for _ in 0..<100 where fixture.service.matches.isEmpty { await Task.yield() }
        #expect(fixture.service.matches.count == 1)
        #expect(fixture.service.selectedMatch == nil && fixture.presentations == 0)
    }

    @Test func cancellationAndReplacementCannotPublishDelayedSelection() async throws {
        let fixture = try TurnBasedPresentationFixture()
        fixture.pauseLoad = true
        let session = fixture.session()
        session.begin(in: fixture.window)
        fixture.receive?(.updated(fixture.matchID, didBecomeActive: true))
        let task = try #require(session.selectionTask)
        await fixture.waitForLoad()
        fixture.current = false
        session.cancel()
        fixture.resumeLoad()
        await task.value
        fixture.dismissed?()
        #expect(fixture.service.selectedMatch == nil && fixture.results.isEmpty)
        #expect(fixture.dismissals == 1)
        // The old lease is gone, so another presentation can own selection.
        fixture.current = true
        let replacement = fixture.session()
        replacement.begin(in: fixture.window)
        #expect(fixture.presentations == 2)
        replacement.cancel()
    }

    @Test func revisionChangeBeforeDismantlingRejectsDelayedSelection() async throws {
        let fixture = try TurnBasedPresentationFixture()
        fixture.pauseLoad = true
        let session = fixture.session()
        session.begin(in: fixture.window)
        fixture.receive?(.updated(fixture.matchID, didBecomeActive: true))
        let task = try #require(session.selectionTask)
        await fixture.waitForLoad()
        fixture.current = false
        fixture.resumeLoad()
        await task.value
        fixture.dismissed?()
        #expect(fixture.service.selectedMatch == nil && fixture.results.isEmpty)
        session.cancel()
    }

    @Test func accountInvalidationRejectsSelectionInFlight() async throws {
        let fixture = try TurnBasedPresentationFixture()
        fixture.pauseLoad = true
        let session = fixture.session()
        session.begin(in: fixture.window)
        fixture.receive?(.updated(fixture.matchID, didBecomeActive: true))
        let task = try #require(session.selectionTask)
        await fixture.waitForLoad()
        fixture.context.invalidate()
        fixture.service.reset()
        fixture.resumeLoad()
        await task.value
        fixture.dismissed?()
        #expect(fixture.service.selectedMatch == nil)
        #expect(fixture.results == [.cancelled])
    }

    @Test func failureUsesTypedErrorAndRetiresOnlyItsOwnLease() throws {
        let fixture = try TurnBasedPresentationFixture()
        fixture.presentationError = .unavailable
        let session = fixture.session()
        session.begin(in: fixture.window)
        fixture.dismissed?()
        #expect(fixture.results == [.unavailable])
        let second = fixture.session()
        fixture.presentationError = nil
        second.begin(in: fixture.window)
        // A retired session cannot cancel the new presentation's listener lease.
        session.cancel()
        #expect(fixture.presentations == 2)
        second.cancel()
    }

    @Test func staleRequestNeverPresentsAndDelegateFailureDoesNotBecomeSuccess() throws {
        let fixture = try TurnBasedPresentationFixture()
        fixture.current = false
        let stale = fixture.session()
        stale.begin(in: fixture.window)
        #expect(fixture.presentations == 0)
        stale.cancel()
        fixture.current = true
        let live = fixture.session()
        live.begin(in: fixture.window)
        fixture.closed?(.gameCenter("offline"))
        fixture.closed?(nil)
        fixture.dismissed?()
        #expect(fixture.results == [.gameCenter("offline")])
    }
}

@MainActor private final class TurnBasedPresentationFixture {
    final class Window {}
    let window = Window()
    var seenWindow: Window?
    let player = NetworkPeer(id: .init(rawValue: "matchmaker-player"), displayName: "Player")
    let store = InMemoryTurnBasedStore()
    let context: GameCenterServiceContext
    let matchID: String
    lazy var service = GameCenterTurnBasedMatches(context: context, driver: driver)
    var receive: (@MainActor @Sendable (GameCenterTurnBasedEvent) -> Void)?
    var closed: (@MainActor (GameCenterServiceError?) -> Void)?
    var dismissed: (@MainActor () -> Void)?
    var results: [GameCenterServiceError?] = []
    var presentations = 0, dismissals = 0
    var current = true
    var browserDismissed = false
    var presentationError: GameCenterServiceError?
    var pauseLoad = false
    private var paused: CheckedContinuation<Void, Never>?
    private var loadStarted: CheckedContinuation<Void, Never>?

    init() throws {
        context = GameCenterServiceContext(mode: .preview(player: player))
        matchID = try store.createMatch(participants: [player, nil])
    }
    var driver: GameCenterTurnBasedDriver {
        .init(list: { [weak self] check in
                  guard let self else { throw GameCenterServiceError.cancelled }
                  try check()
                  return store.list(player: player.id).map { .init(snapshot: $0) }
              }, load: { [weak self] id, check in
                  guard let self else { throw GameCenterServiceError.cancelled }
                  if pauseLoad {
                      await withCheckedContinuation { paused = $0; loadStarted?.resume(); loadStarted = nil }
                  }
                  try check()
                  return .init(snapshot: try store.load(id: id, player: player.id))
              }, find: { _, _ in throw GameCenterServiceError.unavailable },
              write: { _, _, _ in throw GameCenterServiceError.unavailable },
              start: { [weak self] _, callback in self?.receive = callback }, stop: { [weak self] _ in self?.receive = nil })
    }
    func session() -> GameCenterTurnBasedPresentationSession<Window> {
        .init(service: service, request: .init(playerGroup: 42), driver: .init(present: { [self] window, request, close in
            presentations += 1; seenWindow = window; closed = close
            #expect(request.playerGroup == 42)
            if let presentationError { throw presentationError }
        }, dismiss: { [self] callback in dismissals += 1; dismissed = callback }, canSelect: { [weak self] in self?.browserDismissed == true }),
              isCurrent: { [weak self] in self?.current == true }, finished: { [weak self] in self?.results.append($0) })
    }
    func waitForLoad() async {
        if paused != nil { return }
        await withCheckedContinuation { loadStarted = $0 }
    }
    func resumeLoad() { let callback = paused; paused = nil; callback?.resume() }
}


#if os(iOS) || os(tvOS) || os(visionOS)
import UIKit
import SwiftUI

@MainActor @Suite(.serialized) struct GameCenterUIKitPresentationTests {
    @Test func servicePresentationFailureIsAnAlertInsteadOfASheet() async throws {
        let services = GameCenterServices.preview()
        let host = UIHostingController(rootView: Text("Game").gameCenter(services))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        window.rootViewController = host
        window.isHidden = false
        defer { host.dismiss(animated: false); window.isHidden = true }
        host.view.layoutIfNeeded()
        services.recordFailure(GameCenterServiceError.unavailable)
        for _ in 0..<100 where host.presentedViewController == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        let alert = try #require(host.presentedViewController as? UIAlertController)
        #expect(alert.preferredStyle == .alert)
        #expect(alert.message == GameCenterServiceError.unavailable.localizedDescription)
        #expect(services.destination == nil && !services.presentsServiceSheet)
    }

    @Test func accountCheckShowsSettingsAlertWithoutPresentingASignInSheet() async throws {
        // Complete before yielding so parallel suites never share a pending
        // system authentication lease.
        let multiplayer = GameCenterMultiplayer(authenticationDriver: .init(start: {
            $0(.init(UIViewController()), nil)
        }, cancel: {}))
        let services = GameCenterServices(mode: .live, authenticationCoordinator: multiplayer)
        let host = UIHostingController(rootView: Text("Game").gameCenter(services))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        window.rootViewController = host
        window.isHidden = false
        defer { services.shutdown(); host.dismiss(animated: false); window.isHidden = true }
        host.view.layoutIfNeeded()
        services.present(.signIn)
        #expect(services.destination == nil && !services.presentsServiceSheet)
        #expect(host.presentedViewController == nil)
        #expect(services.lastError == .notAuthenticated)
        for _ in 0..<250 where !(host.presentedViewController is UIAlertController) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(host.presentedViewController is UIAlertController)
        let alert = host.presentedViewController as? UIAlertController
        #expect(alert?.preferredStyle == .alert)
        #expect(alert?.message == GameCenterServiceError.notAuthenticated.localizedDescription)
        #expect(services.destination == nil && multiplayer.authenticationState == .unauthenticated)
        #expect(multiplayer.authenticationController == nil)
    }

    @Test func standaloneSignInUsesSettingsAlertWithoutStartingAuthentication() async throws {
        var starts = 0
        let multiplayer = GameCenterMultiplayer(authenticationDriver: .init(start: { _ in starts += 1 }, cancel: {}))
        let host = UIHostingController(rootView: GameCenterAuthenticationView(multiplayer: multiplayer))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
        window.rootViewController = host
        window.isHidden = false
        defer { multiplayer.shutdown(); host.dismiss(animated: false); window.isHidden = true }
        host.view.layoutIfNeeded()
        for _ in 0..<250 where !(host.presentedViewController is UIAlertController) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(host.presentedViewController is UIAlertController)
        let alert = host.presentedViewController as? UIAlertController
        #expect(alert?.preferredStyle == .alert)
        #expect(alert?.message == GameCenterServiceError.notAuthenticated.localizedDescription)
        #expect(starts == 0 && multiplayer.authenticationController == nil)
    }

    @Test(arguments: [false, true])
    func waitsForPresentingAndDismissingControllers(dismissing: Bool) async throws {
        let fixture = UIKitPresentationFixture()
        fixture.root.appearing = !dismissing
        fixture.root.disappearing = dismissing
        var retries = 0
        let presenter = fixture.presenter(retry: {
            retries += 1
            fixture.root.appearing = false
            fixture.root.disappearing = false
        })
        fixture.start(presenter)
        await presenter.task?.value
        #expect(retries == 1 && fixture.presentations == 1 && fixture.failures == 0)
    }

    @Test func asynchronousUIKitAcceptanceIsNotReportedAsUnavailable() async {
        let fixture = UIKitPresentationFixture()
        fixture.acceptImmediately = false
        let presenter = fixture.presenter(retry: { fixture.accepted = true })
        fixture.start(presenter)
        await presenter.task?.value
        #expect(fixture.presentations == 1 && fixture.failures == 0)
    }

    @Test func cancelledRequestCannotPresentAfterTheTransitionFinishes() async {
        let fixture = UIKitPresentationFixture()
        fixture.root.appearing = true
        var presenter: GameCenterUIKitPresentation!
        presenter = fixture.presenter(retry: {
            presenter.cancel()
            fixture.root.appearing = false
        })
        fixture.start(presenter)
        let task = presenter.task
        await task?.value
        #expect(fixture.presentations == 0 && fixture.failures == 0)
    }

    @Test func replacedRequestCannotPresentAfterTheTransitionFinishes() async {
        let fixture = UIKitPresentationFixture()
        fixture.root.appearing = true
        let presenter = fixture.presenter(retry: {
            fixture.current = false
            fixture.root.appearing = false
        })
        fixture.start(presenter)
        await presenter.task?.value
        #expect(fixture.presentations == 0 && fixture.failures == 0)
    }

    @Test func unavailableWindowFailsOnceInsteadOfWaitingForever() async {
        let fixture = UIKitPresentationFixture()
        fixture.root.disappearing = true
        let presenter = fixture.presenter(retry: {})
        fixture.start(presenter)
        await presenter.task?.value
        #expect(fixture.presentations == 0 && fixture.failures == 1)
    }
}

@MainActor private final class UIKitPresentationFixture {
    final class Surface: UIView {
        weak var attachedWindow: UIWindow?
        override var window: UIWindow? { attachedWindow }
    }
    final class Controller: UIViewController {
        var appearing = false, disappearing = false
        override var isBeingPresented: Bool { appearing }
        override var isBeingDismissed: Bool { disappearing }
    }
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 800))
    let root = Controller(), controller = UIViewController()
    var presentations = 0, failures = 0
    var acceptImmediately = true, accepted = false, current = true

    init() {
        let surface = Surface(frame: window.bounds)
        surface.attachedWindow = window
        root.view = surface
        window.rootViewController = root
    }
    func presenter(retry: @escaping @MainActor () async throws -> Void) -> GameCenterUIKitPresentation {
        .init(maximumChecks: 3, retry: retry, present: { [self] source, target in
            #expect(source === root && target === controller)
            presentations += 1
            accepted = acceptImmediately
        }, accepted: { [self] _ in accepted })
    }
    func start(_ presenter: GameCenterUIKitPresentation) {
        presenter.start(controller, in: window, isCurrent: { [self] in current }, failed: { [self] in failures += 1 })
    }
}
#endif
