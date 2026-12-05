import ECSCore
import Foundation
@testable import SpriteUIGameCenter
import Testing

@MainActor @Suite struct GameCenterPlatformServicesTests {
    private let player = NetworkPeer(id: .init(rawValue: "catalog-player"), displayName: "Catalog player")

    @Test func nativeDashboardNeverRequestsAnIntermediateSheet() {
        #expect(!GameCenterCapabilities.PresentationRoute.nativeDashboard.usesSheet)
        #expect(!GameCenterCapabilities.PresentationRoute.nativeTurnBasedMatchmaker.usesSheet)
        #expect(!GameCenterCapabilities.PresentationRoute.unavailable.usesSheet)
        #expect(GameCenterCapabilities.PresentationRoute.standard.usesSheet)
        #expect(GameCenterCapabilities.PresentationRoute.data.usesSheet)
    }

    @Test func previewAndSetupScreensRetainTheirOwnSheets() {
        let services = GameCenterServices.preview()
        #expect(!services.presentsServiceSheet)
        for destination in [GameCenterDestination.setup, .turnBased, .achievements, .leaderboards, .leaderboard("scores"),
                            .activityDefinition("activity"), .challengeOverview, .challengeDefinition("challenge"), .matchmaking] {
            services.present(destination)
            #expect(services.presentsServiceSheet)
            #expect(services.nativeDashboardDestination == nil)
        }
        services.dismiss()
        #expect(!services.presentsServiceSheet)
    }

    @Test func unauthenticatedDashboardRequestOnlyPresentsTheSignInSheet() {
        let services = GameCenterServices(mode: .live)
        services.present(.leaderboards)
        if services.capabilities.supportsNativeDashboard {
            #expect(services.destination == .signIn)
            #expect(services.presentsServiceSheet)
        } else {
            #expect(services.destination == nil)
            #expect(!services.presentsServiceSheet)
            #expect(services.lastError == .unavailable)
        }
        #expect(services.nativeDashboardDestination == nil)
    }

    @Test func capabilityMatrixSeparatesNativeDataFromNativeUI() {
        for platform in GameCenterCapabilities.Platform.allCases {
            for version in [11, 18, 25, 26, 27] {
                let caps = GameCenterCapabilities(platform: platform, majorVersion: version)
                #expect(caps.supportsAuthentication && caps.supportsAchievementProgress)
                #expect(caps.supportsLeaderboards && caps.supportsTurnBasedData)
                #expect(caps.supportsNativeTurnBasedMatchmaker == (platform != .watchOS))
                #expect(caps.route(for: .turnBased) == (platform == .watchOS ? .unavailable : .nativeTurnBasedMatchmaker))
                #expect(caps.route(for: .turnBased, isPreview: true) == .standard)
                #expect(caps.supportsRealTimeMatches == (platform != .watchOS))
                #expect(caps.supportsNativeDashboard == (platform != .watchOS))
                #expect(caps.supportsActivities == (platform != .watchOS && version >= 26))
                #expect(caps.supportsChallenges == (version >= 26))
                #expect(caps.supportsNativeSocialDashboard == ((platform == .iOS || platform == .macOS) && version >= 26))
            }
        }
        #expect(GameCenterServices.preview().capabilities == .current)
    }

    @Test func watchRejectsUnsupportedDashboardWhileTVPreservesLiveDashboard() {
        let watch = GameCenterCapabilities(platform: .watchOS, majorVersion: 27)
        let tv = GameCenterCapabilities(platform: .tvOS, majorVersion: 27)
        for destination in [GameCenterDestination.achievements, .leaderboards, .leaderboard("scores")] {
            #expect(watch.route(for: destination) == .unavailable)
            #expect(tv.route(for: destination) == .nativeDashboard)
            for platform in GameCenterCapabilities.Platform.allCases {
                #expect(GameCenterCapabilities(platform: platform, majorVersion: 27).route(for: destination, isPreview: true) == .data)
            }
        }
        #expect(watch.route(for: .matchmaking) == .unavailable)
        #expect(watch.route(for: .signIn) == .standard)
        #expect(watch.route(for: .turnBased) == .unavailable)
        #expect(watch.route(for: .activities) == .unavailable)
        #expect(watch.route(for: .challenges) == .standard)
        #expect(watch.route(for: .challengeOverview) == .unavailable)
        #expect(tv.route(for: .matchmaking) == .standard)
        #expect(tv.route(for: .activities) == .standard)
        #expect(tv.route(for: .activityDefinition("activity")) == .unavailable)
    }

    #if targetEnvironment(simulator)
    @Test func simulatorUsesNativeDashboardAndExplicitPreviewsUseData() {
        let caps = GameCenterCapabilities.current
        #if os(watchOS)
        #expect(!caps.supportsNativeDashboard)
        #else
        #expect(caps.supportsNativeDashboard)
        #endif
        #expect(caps.supportsAuthentication && caps.supportsAchievementProgress && caps.supportsLeaderboards)
        for destination in [GameCenterDestination.achievements, .leaderboards, .leaderboard("scores")] {
            #expect(caps.route(for: destination) == (caps.supportsNativeDashboard ? .nativeDashboard : .unavailable))
            #expect(caps.route(for: destination, isPreview: true) == .data)
        }
        let services = GameCenterServices(mode: .live)
        #expect(!services.isPreview)
        #expect(services.capabilities == caps)
        #expect(services.multiplayer.authenticationState == .unauthenticated)
    }

    @Test func simulatorNativeOnlyDestinationsFollowPlatformSupport() {
        let services = GameCenterServices(mode: .live)
        for destination in [GameCenterDestination.activityDefinition("activity"), .challengeOverview, .challengeDefinition("challenge")] {
            let supportsNative = services.capabilities.supportsNativeSocialDashboard
            #expect(services.capabilities.route(for: destination) == (supportsNative ? .nativeDashboard : .unavailable))
            services.present(destination)
            #expect(services.destination == (supportsNative ? .signIn : nil))
            #expect(services.lastError == (supportsNative ? nil : .unavailable))
            services.dismiss()
            #expect(services.multiplayer.authenticationState == .unauthenticated)
        }
    }
    #endif

    @Test func previewCatalogDiscoversSubmittedBoardsWithoutNativeCalls() async throws {
        var calls = 0
        let context = GameCenterServiceContext(mode: .preview(player: player))
        let service = GameCenterLeaderboards(context: context, backend: .init(submit: { _, _, _, _ in calls += 1 },
            entries: { _, _, _ in calls += 1; throw GameCenterServiceError.unavailable },
            catalog: { _ in calls += 1; throw GameCenterServiceError.unavailable }), usesPreviewStore: true)
        #expect(try await service.loadCatalog().isEmpty)
        try await service.submit(score: 120, to: "sample.score")
        #expect(try await service.loadCatalog() == [.init(identifier: "sample.score")])
        #expect(try await service.entries(for: "sample.score").entries.first?.score == 120)
        #expect(service.catalog.map(\.identifier) == ["sample.score"])
        #expect(calls == 0)
        service.reset()
        #expect(service.catalog.isEmpty)
    }

    @Test func catalogPreservesTypedMetadataAndDoesNotEraseScorePage() async throws {
        let definition = GameCenterLeaderboardDefinition(identifier: "scores", title: "Weekly Points", groupIdentifier: "group.scores", isRecurring: true)
        let service = boards(catalog: { peer in #expect(peer == player); return [definition] })
        let page = try await service.entries(for: "scores")
        #expect(try await service.loadCatalog() == [definition])
        #expect(service.catalog.first?.isRecurring == true)
        #expect(service.catalog.first?.groupIdentifier == "group.scores")
        #expect(service.lastResults == page)
    }

    @Test func invalidCatalogIsRejectedAsAWhole() async throws {
        for values: [GameCenterLeaderboardDefinition] in [
            [.init(identifier: "valid"), .init(identifier: "")],
            [.init(identifier: "same"), .init(identifier: "same")],
            [.init(identifier: "scores", groupIdentifier: "\n")]
        ] {
            let service = boards(catalog: { _ in values })
            await #expect(throws: GameCenterServiceError.invalidData) { try await service.loadCatalog() }
            #expect(service.catalog.isEmpty && !service.isLoading)
        }
    }

    @Test func cancelledCatalogReleasesBusyStateAndCannotOverwriteReplacement() async throws {
        let gate = CatalogGate()
        var calls = 0
        let service = boards(catalog: { _ in
            calls += 1
            if calls == 1 { return try await gate.value() }
            return [.init(identifier: "current")]
        })
        let old = Task { try await service.loadCatalog() }
        await gate.waitUntilStarted()
        await #expect(throws: GameCenterServiceError.operationInProgress) { try await service.entries(for: "scores") }
        old.cancel()
        await #expect(throws: GameCenterServiceError.cancelled) { try await old.value }
        #expect(!service.isLoading)
        _ = try await service.loadCatalog()
        gate.resolve([.init(identifier: "retired")])
        await Task.yield()
        #expect(service.catalog.map(\.identifier) == ["current"])
    }

    @Test func identityInvalidationClearsCatalogAndRejectsDelayedMetadata() async throws {
        let context = GameCenterServiceContext(mode: .preview(player: player))
        let gate = CatalogGate()
        var calls = 0
        let service = boards(context: context, catalog: { _ in
            calls += 1
            if calls == 1 { return [.init(identifier: "cached")] }
            return try await gate.value()
        })
        _ = try await service.loadCatalog()
        let old = Task { try await service.loadCatalog() }
        await gate.waitUntilStarted()
        context.invalidate()
        #expect(service.catalog.isEmpty)
        await #expect(throws: GameCenterServiceError.cancelled) { try await old.value }
        gate.resolve([.init(identifier: "old-account")])
        await Task.yield()
        #expect(service.catalog.isEmpty && !service.isLoading)
    }

    @Test func catalogResetCannotReleaseAReplacementOperation() async throws {
        let first = CatalogGate(), second = CatalogGate()
        var calls = 0
        let service = boards(catalog: { _ in
            calls += 1
            return try await (calls == 1 ? first : second).value()
        })
        let retired = Task { try await service.loadCatalog() }
        await first.waitUntilStarted()
        service.reset()
        let current = Task { try await service.loadCatalog() }
        await second.waitUntilStarted()
        first.resolve([.init(identifier: "retired")])
        await #expect(throws: GameCenterServiceError.cancelled) { try await retired.value }
        #expect(service.isLoading && service.catalog.isEmpty)
        second.resolve([.init(identifier: "replacement")])
        #expect(try await current.value.map(\.identifier) == ["replacement"])
        #expect(!service.isLoading)
    }

    @Test func catalogFailurePreservesPriorMetadataWithoutRetry() async throws {
        var calls = 0
        let service = boards(catalog: { _ in
            calls += 1
            if calls == 1 { return [.init(identifier: "cached", title: "Cached title")] }
            throw GameCenterServiceError.gameCenter("offline")
        })
        _ = try await service.loadCatalog()
        await #expect(throws: GameCenterServiceError.gameCenter("offline")) { try await service.loadCatalog() }
        #expect(service.catalog.first?.title == "Cached title")
        #expect(calls == 2 && !service.isLoading)
    }

    @Test func achievementMetadataRefreshPreservesMonotonicProgressAndTitles() async throws {
        var load = 0
        let context = GameCenterServiceContext(mode: .preview(player: player))
        let service = GameCenterAchievements(context: context, backend: .init(load: { _ in
            load += 1
            return [.init(identifier: "starter", percentComplete: 10, title: load == 1 ? "First Steps" : "Localized Steps")]
        }, report: { _, _, _, _ in }))
        _ = try await service.load()
        try await service.report(progress: 50, for: "starter")
        #expect(service.achievements.first?.title == "First Steps")
        _ = try await service.load()
        #expect(service.achievements.first?.title == "Localized Steps")
        #expect(service.achievements.first?.percentComplete == 50)
        context.invalidate()
        #expect(service.achievements.isEmpty)
    }

    private func boards(context: GameCenterServiceContext? = nil,
                        catalog: @escaping @MainActor (NetworkPeer) async throws -> [GameCenterLeaderboardDefinition]) -> GameCenterLeaderboards {
        .init(context: context ?? .init(mode: .preview(player: player)), backend: .init(submit: { _, _, _, _ in },
            entries: { id, _, _ in .init(identifier: id, entries: [], totalPlayerCount: 0) }, catalog: catalog))
    }
}

@MainActor private final class CatalogGate {
    private var pending: CheckedContinuation<[GameCenterLeaderboardDefinition], any Error>?
    private var started: CheckedContinuation<Void, Never>?
    func value() async throws -> [GameCenterLeaderboardDefinition] {
        try await withCheckedThrowingContinuation {
            pending = $0; started?.resume(); started = nil
        }
    }
    func waitUntilStarted() async {
        if pending != nil { return }
        await withCheckedContinuation { started = $0 }
    }
    func resolve(_ values: [GameCenterLeaderboardDefinition]) {
        let continuation = pending; pending = nil
        continuation?.resume(returning: values)
    }
}
