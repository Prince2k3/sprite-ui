import ECSCore
import Foundation
@preconcurrency import GameKit
@testable import SpriteUIGameCenter
import Testing

@MainActor @Suite struct GameCenterNativeDateTests {
    @Test(arguments: [#keyPath(GKLeaderboard.Entry.date), #keyPath(GKAchievement.lastReportedDate)])
    func missingObjectiveCDateStaysNil(key: String) {
        let source = NativeDateValueFixture()
        #expect(gameCenterNativeDate(from: source, forKey: key) == nil)
    }

    @Test(arguments: [#keyPath(GKLeaderboard.Entry.date), #keyPath(GKAchievement.lastReportedDate)])
    func existingNSDateBridgesWithoutChangingItsValue(key: String) {
        let date = Date(timeIntervalSinceReferenceDate: 123_456)
        let source = NativeDateValueFixture()
        source.date = date as NSDate
        source.lastReportedDate = date as NSDate
        #expect(gameCenterNativeDate(from: source, forKey: key) == date)
    }

    @Test(arguments: [#keyPath(GKLeaderboard.Entry.date), #keyPath(GKAchievement.lastReportedDate)])
    func nonDateObjectiveCValuesAreNotTimestamps(key: String) {
        let source = NativeDateValueFixture()
        source.date = NSNull()
        source.lastReportedDate = "not a date" as NSString
        #expect(gameCenterNativeDate(from: source, forKey: key) == nil)
    }

    @Test func achievementSnapshotPreservesMissingNativeDate() {
        let value = NativeAchievementDateFixture(identifier: "missing-date")
        value.percentComplete = 25
        let snapshot = GameCenterAchievementsBackend.snapshot(value)
        #expect(snapshot.identifier == "missing-date")
        #expect(snapshot.percentComplete == 25)
        #expect(snapshot.lastReportedDate == nil)
    }

    @Test func achievementSnapshotPreservesExistingNativeDate() {
        let date = Date(timeIntervalSinceReferenceDate: 123_456)
        let value = NativeAchievementDateFixture(identifier: "dated")
        value.nativeDate = date as NSDate
        #expect(GameCenterAchievementsBackend.snapshot(value).lastReportedDate == date)
    }

    @Test(arguments: [false, true])
    func leaderboardPageAndLocalEntryPreserveOptionalNativeDate(hasDate: Bool) async throws {
        let source = NativeDateValueFixture()
        let date = hasDate ? Date(timeIntervalSinceReferenceDate: 123_456) : nil
        source.date = date.map { $0 as NSDate }
        let player = NetworkPeer(id: .init(rawValue: "native-date-player"), displayName: "Player")
        let entry = GameCenterLeaderboardEntry(rank: 1, score: 250, formattedScore: "250 points", player: player,
            context: .max, date: gameCenterNativeDate(from: source, forKey: #keyPath(GKLeaderboard.Entry.date)))
        let service = GameCenterLeaderboards(context: .init(mode: .preview(player: player)),
            backend: .init(submit: { _, _, _, _ in }, entries: { identifier, _, _ in
                .init(identifier: identifier, entries: [entry], localPlayerEntry: entry, totalPlayerCount: 1)
            }))
        let page = try await service.entries(for: "scores")
        #expect(page.entries == [entry])
        #expect(page.localPlayerEntry == entry)
        #expect(page.localPlayerEntry?.date == date)
        #expect(service.lastResults == page)
    }
}

private final class NativeDateValueFixture: NSObject {
    @objc var date: Any?
    @objc var lastReportedDate: Any?
}

/// Emulates a nullable Objective-C response behind GameKit's nonnull annotation.
/// Tests must inspect the raw KVC value without invoking the imported Date getter.
private final class NativeAchievementDateFixture: GKAchievement {
    var nativeDate: NSDate?
    override func value(forKey key: String) -> Any? {
        if key == "lastReportedDate" { return nativeDate }
        return super.value(forKey: key)
    }
}
