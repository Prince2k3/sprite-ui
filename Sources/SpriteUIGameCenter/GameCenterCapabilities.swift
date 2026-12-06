import Foundation

/// API support for this platform, OS, and runtime, independent of sign-in,
/// entitlements, network access, and App Store Connect configuration.
public struct GameCenterCapabilities: Equatable, Sendable {
    public let supportsAuthentication: Bool
    public let supportsAchievementProgress: Bool
    public let supportsLeaderboards: Bool
    public let supportsTurnBasedData: Bool
    /// Apple’s turn-based match browser and invitation interface.
    public let supportsNativeTurnBasedMatchmaker: Bool
    public let supportsRealTimeMatches: Bool
    /// Platform API availability, not proof that GameKit's service is reachable.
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
        return Self(platform: platform, majorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion)
    }

    enum Platform: CaseIterable { case iOS, macOS, tvOS, visionOS, watchOS }

    // All basic data APIs predate this package's minimum deployment versions.
    init(platform: Platform, majorVersion: Int) {
        supportsAuthentication = true
        supportsAchievementProgress = true
        supportsLeaderboards = true
        supportsTurnBasedData = true
        supportsNativeTurnBasedMatchmaker = platform != .watchOS
        supportsRealTimeMatches = platform != .watchOS
        supportsNativeDashboard = platform != .watchOS
        supportsActivities = platform != .watchOS && majorVersion >= 26
        supportsChallenges = majorVersion >= 26
        supportsNativeSocialDashboard = (platform == .iOS || platform == .macOS) && majorVersion >= 26
    }

    enum PresentationRoute: Equatable {
        case standard, data, accountAlert, nativeDashboard, nativeTurnBasedMatchmaker, unavailable
        var usesSheet: Bool { self == .standard || self == .data }
    }

    func route(for destination: GameCenterDestination, isPreview: Bool = false) -> PresentationRoute {
        switch destination {
        case .signIn: isPreview ? .standard : .accountAlert
        case .turnBased: isPreview ? .standard : (supportsNativeTurnBasedMatchmaker ? .nativeTurnBasedMatchmaker : .unavailable)
        case .matchmaking: supportsRealTimeMatches ? .standard : .unavailable
        case .achievements, .leaderboards, .leaderboard: isPreview ? .data : (supportsNativeDashboard ? .nativeDashboard : .unavailable)
        case .activities: supportsActivities ? .standard : .unavailable
        case .challenges: supportsChallenges ? .standard : .unavailable
        case .activityDefinition, .challengeOverview, .challengeDefinition:
            supportsNativeSocialDashboard ? .nativeDashboard : .unavailable
        default: .standard
        }
    }
}
