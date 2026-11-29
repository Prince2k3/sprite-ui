import Foundation

/// API support for this platform, OS, and runtime, independent of sign-in,
/// entitlements, network access, and App Store Connect configuration.
/// Simulator runtimes use data screens instead of native dashboard services.
public struct GameCenterCapabilities: Equatable, Sendable {
    public let supportsAuthentication: Bool
    public let supportsAchievementProgress: Bool
    public let supportsLeaderboards: Bool
    public let supportsTurnBasedData: Bool
    public let supportsRealTimeMatches: Bool
    public let supportsNativeDashboard: Bool
    public let supportsActivities: Bool
    /// Challenge metadata and score reporting, distinct from native social UI.
    public let supportsChallenges: Bool
    public let supportsNativeSocialDashboard: Bool

    public static var current: Self {
        #if os(watchOS)
        let platform = Platform.watchOS
        #elseif os(tvOS)
        let platform = Platform.tvOS
        #elseif os(visionOS)
        let platform = Platform.visionOS
        #elseif os(macOS)
        let platform = Platform.macOS
        #else
        let platform = Platform.iOS
        #endif
        #if targetEnvironment(simulator)
        let isSimulator = true
        #else
        let isSimulator = false
        #endif
        return Self(platform: platform, majorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
                    isSimulator: isSimulator)
    }

    enum Platform: CaseIterable { case iOS, macOS, tvOS, visionOS, watchOS }

    // All basic data APIs predate this package's minimum deployment versions.
    init(platform: Platform, majorVersion: Int, isSimulator: Bool = false) {
        supportsAuthentication = true
        supportsAchievementProgress = true
        supportsLeaderboards = true
        supportsTurnBasedData = true
        supportsRealTimeMatches = platform != .watchOS
        supportsNativeDashboard = platform != .watchOS && !isSimulator
        supportsActivities = platform != .watchOS && majorVersion >= 26
        supportsChallenges = majorVersion >= 26
        supportsNativeSocialDashboard = (platform == .iOS || platform == .macOS) && majorVersion >= 26 && !isSimulator
    }

    enum PresentationRoute: Equatable { case standard, data, nativeDashboard, unavailable }

    func route(for destination: GameCenterDestination, isPreview: Bool = false) -> PresentationRoute {
        switch destination {
        case .matchmaking: supportsRealTimeMatches ? .standard : .unavailable
        case .achievements, .leaderboards, .leaderboard: isPreview || !supportsNativeDashboard ? .data : .nativeDashboard
        case .activities: supportsActivities ? .standard : .unavailable
        case .challenges: supportsChallenges ? .standard : .unavailable
        case .activityDefinition, .challengeOverview, .challengeDefinition:
            supportsNativeSocialDashboard ? .nativeDashboard : .unavailable
        default: .standard
        }
    }
}
