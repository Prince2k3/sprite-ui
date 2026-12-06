import Foundation
@preconcurrency import GameKit
@testable import SpriteUIGameCenter
import Testing

@MainActor @Suite(.serialized) struct GameCenterAuthenticationRegressionTests {
    @Test func signInFailureNeverOpensASheetAndRecordsAnAlertError() throws {
        let fixture = AuthenticationFailureFixture()
        let multiplayer = GameCenterMultiplayer(authenticationDriver: fixture.driver)
        let services = GameCenterServices(mode: .live, authenticationCoordinator: multiplayer)
        defer { services.shutdown() }
        services.present(.signIn)
        #expect(services.destination == nil && !services.presentsServiceSheet)
        let oldCallback = try #require(fixture.callback)
        oldCallback(nil, "This service is not available.")
        services.authenticationDidChange()
        #expect(services.destination == nil)
        #expect(services.lastError == .gameCenter("This service is not available."))
        #expect(multiplayer.authenticationState == .unauthenticated)
        #expect(fixture.cancellations == 1)
        oldCallback(nil, "Stale failure")
        #expect(multiplayer.authenticationState == .unauthenticated)
        #expect(services.lastError == .gameCenter("This service is not available."))
        services.dismissError()
        services.present(.signIn)
        #expect(multiplayer.authenticationState == .authenticating && fixture.starts == 2)
        oldCallback(nil, "Old failure during retry")
        #expect(multiplayer.authenticationState == .authenticating && services.lastError == nil)
    }

    @Test func signInFailureCancelsThePendingDestination() {
        let fixture = AuthenticationFailureFixture()
        let multiplayer = GameCenterMultiplayer(authenticationDriver: fixture.driver)
        let services = GameCenterServices(mode: .live, authenticationCoordinator: multiplayer)
        defer { services.shutdown() }
        #if os(watchOS)
        services.present(.signIn)
        #else
        services.present(.turnBased)
        #endif
        fixture.callback?(nil, "Authentication failed")
        services.authenticationDidChange()
        services.authenticationDidChange()
        #expect(services.destination == nil && services.lastError == .gameCenter("Authentication failed"))
    }
    @Test func missingAccountShowsSettingsGuidanceAndIgnoresLateCallbacks() throws {
        let fixture = AuthenticationFailureFixture()
        let services = GameCenterServices(mode: .live, authenticationCoordinator: .init(authenticationDriver: fixture.driver))
        defer { services.shutdown() }
        services.present(.signIn)
        let callback = try #require(fixture.callback)
        #if !os(watchOS)
        callback(.init(GameCenterAuthenticationController()), nil)
        #else
        // watchOS has no login controller; its unauthenticated result is nil.
        callback(nil, nil)
        #endif
        services.authenticationDidChange()
        #expect(services.destination == nil && !services.presentsServiceSheet)
        #expect(services.lastError == .notAuthenticated)
        #expect(services.lastError?.localizedDescription.contains("Settings") == true)
        services.dismissError()
        callback(nil, "Late failure")
        #expect(services.lastError == nil)
    }

    @Test func nilUnauthenticatedCallbackAlsoRetiresItsHandler() throws {
        // A signed-in runner cannot produce this GameKit result. The controller
        // and failure branches above are independent of the system account.
        guard !GKLocalPlayer.local.isAuthenticated else { return }
        let fixture = AuthenticationFailureFixture()
        let services = GameCenterServices(mode: .live, authenticationCoordinator: .init(authenticationDriver: fixture.driver))
        defer { services.shutdown() }
        services.present(.signIn)
        let callback = try #require(fixture.callback)
        callback(nil, nil)
        services.authenticationDidChange()
        #expect(services.lastError == .notAuthenticated && fixture.cancellations == 1)
        callback(nil, "Late failure")
        #expect(services.multiplayer.authenticationState == .unauthenticated)
    }

    @Test func stalledAccountCheckTimesOutWithoutOpeningASheet() {
        let fixture = AuthenticationFailureFixture()
        let services = GameCenterServices(mode: .live, authenticationCoordinator: .init(authenticationDriver: fixture.driver))
        defer { services.shutdown() }
        services.present(.signIn)
        services.authenticationTimedOut()
        #expect(services.lastError == .timedOut)
        #expect(services.destination == nil && !services.presentsServiceSheet)
        #expect(services.multiplayer.authenticationState == .unauthenticated)
    }

}

@MainActor private final class AuthenticationFailureFixture {
    var callback: GameCenterAuthenticationDriver.Handler?
    var starts = 0, cancellations = 0
    var driver: GameCenterAuthenticationDriver {
        .init(start: { [weak self] callback in self?.starts += 1; self?.callback = callback },
              cancel: { [weak self] in self?.cancellations += 1 })
    }
}

/// A suspended account check, never a real system authentication request.
@MainActor func makeAccountCheckingServices() -> GameCenterServices {
    GameCenterServices(mode: .live, authenticationCoordinator: .init(authenticationDriver: .init(start: { _ in }, cancel: {})))
}
