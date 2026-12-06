import ECSCore
import Foundation
@preconcurrency import GameKit
@testable import SpriteUIGameCenter
import Testing

@MainActor @Suite struct GameCenterTurnBasedRegressionTests {
    @Test func backgroundSaveMustNotSelectAMatchOrCloseTheNativeBrowser() async throws {
        let f = try TurnBasedRegressionFixture()
        let original = try await f.service.load(id: f.first)
        let window = TurnBasedRegressionWindow()
        let session = GameCenterTurnBasedPresentationSession<TurnBasedRegressionWindow>(service: f.service, request: .init(),
            driver: .init(present: { _, _, _ in }, dismiss: { f.dismissals += 1; $0() }),
            isCurrent: { true }, finished: { _ in })
        session.begin(in: window)
        // A remote participant saving a different match has this callback shape.
        f.receive?(.updated(f.second, didBecomeActive: false))
        if let selection = session.selectionTask { await selection.value }
        #expect(f.service.selectedMatch?.id == original.id)
        #expect(f.dismissals == 0)
        session.cancel()
    }

    @Test func cancellingAReadMustNotEraseTheCurrentMatchOrUnregisterItsListener() async throws {
        let f = try TurnBasedRegressionFixture()
        let original = try await f.service.load(id: f.first)
        f.pause = true
        let read = Task { try await f.service.load(id: f.second) }
        await f.waitForPause()
        read.cancel()
        f.resume()
        await #expect(throws: GameCenterServiceError.cancelled) { try await read.value }
        #expect(f.service.selectedMatch?.id == original.id)
        #expect(f.service.matches.contains { $0.id == original.id })
        #expect(f.stops == 0)
    }
}

private final class TurnBasedRegressionWindow {}
@MainActor private final class TurnBasedRegressionFixture {
    let player = NetworkPeer(id: .init(rawValue: "review-player"), displayName: "Review")
    let store = InMemoryTurnBasedStore()
    let context: GameCenterServiceContext
    let first: String, second: String
    var pause = false, stops = 0, dismissals = 0, writes = 0, loads = 0
    var forfeitSlots: [Int]?
    var writeError: GameCenterServiceError?
    var receive: (@MainActor @Sendable (GameCenterTurnBasedEvent) -> Void)?
    var paused: CheckedContinuation<Void, Never>?
    var started: CheckedContinuation<Void, Never>?
    lazy var service = GameCenterTurnBasedMatches(context: context, driver: driver)
    init() throws {
        context = .init(mode: .preview(player: player))
        first = try store.createMatch(participants: [player, nil])
        second = try store.createMatch(participants: [player, nil])
    }
    var driver: GameCenterTurnBasedDriver {
        .init(list: { [weak self] check in
            guard let self else { throw GameCenterServiceError.cancelled }
            try check(); return store.list(player: player.id).map { .init(snapshot: $0) }
        }, load: { [weak self] id, check in
            guard let self else { throw GameCenterServiceError.cancelled }
            loads += 1
            if pause { await withCheckedContinuation { paused = $0; started?.resume(); started = nil } }
            try check(); return .init(snapshot: try store.load(id: id, player: player.id))
        }, find: { _, _ in throw GameCenterServiceError.unavailable },
              write: { [weak self] loaded, change, check in
                  guard let self else { throw GameCenterServiceError.cancelled }
                  try check()
                  if let writeError { throw writeError }
                  writes += 1
                  if case .forfeit(let slots) = change { forfeitSlots = slots }
                  _ = try store.update(loaded.snapshot, player: player.id, change: change)
              },
              start: { [weak self] _, receiver in self?.receive = receiver },
              stop: { [weak self] _ in self?.stops += 1; self?.receive = nil })
    }
    func waitForPause() async {
        if paused != nil { return }
        await withCheckedContinuation { started = $0 }
    }
    func resume() { let value = paused; paused = nil; value?.resume() }
    func wait(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<500 {
            if condition() { return }
            await Task.yield()
        }
        #expect(condition())
    }
}

@MainActor @Suite struct GameCenterNativeTurnIntentTests {
    @Test func endedMatchNeverClosesThePickerOrSelectsAnotherGame() async throws {
        let f = try TurnBasedRegressionFixture()
        let selected = try await f.service.load(id: f.first)
        let window = TurnBasedRegressionWindow()
        let session = GameCenterTurnBasedPresentationSession<TurnBasedRegressionWindow>(service: f.service, request: .init(),
            driver: .init(present: { _, _, _ in }, dismiss: { f.dismissals += 1; $0() }, canSelect: { true }),
            isCurrent: { true }, finished: { _ in })
        session.begin(in: window)
        f.receive?(.ended(f.second))
        for _ in 0..<20 { await Task.yield() }
        #expect(session.selectionTask == nil)
        #expect(f.service.selectedMatch == selected && f.dismissals == 0)
        session.cancel()
    }

    @Test func explicitNativeSelectionWorksWithoutAnActivationFlag() async throws {
        let f = try TurnBasedRegressionFixture()
        let window = TurnBasedRegressionWindow()
        let session = GameCenterTurnBasedPresentationSession<TurnBasedRegressionWindow>(service: f.service, request: .init(),
            driver: .init(present: { _, _, _ in }, dismiss: { f.dismissals += 1; $0() }),
            isCurrent: { true }, finished: { _ in })
        session.begin(in: window)
        session.nativeMatchSelected(f.second)
        session.nativeMatchSelected(f.second)
        let task = try #require(session.selectionTask)
        await task.value
        #expect(f.service.selectedMatch?.id == f.second && f.dismissals == 1)
    }

    @Test func nativeForfeitPreservesDataAndDoesNotStealTheSelectedMatch() async throws {
        let f = try TurnBasedRegressionFixture()
        let original = try await f.service.load(id: f.first)
        let raw = Data("saved game data".utf8)
        let pending = try f.store.load(id: f.second, player: f.player.id)
        _ = try f.store.update(pending, player: f.player.id, change: .save(raw))
        let window = TurnBasedRegressionWindow()
        let session = GameCenterTurnBasedPresentationSession<TurnBasedRegressionWindow>(service: f.service, request: .init(),
            driver: .init(present: { _, _, _ in }, dismiss: { f.dismissals += 1; $0() }),
            isCurrent: { true }, finished: { _ in })
        session.begin(in: window)
        f.receive?(.quitRequested(f.second))
        f.receive?(.quitRequested(f.second))
        await f.wait { f.writes == 1 && !f.service.isLoading }
        let updated = try f.store.load(id: f.second, player: f.player.id)
        #expect(updated.data == raw && updated.currentTurnSlot == 1)
        #expect(updated.participants[0].outcome == .quit)
        #expect(f.service.selectedMatch == original && f.dismissals == 0)
        let loads = f.loads
        f.receive?(.quitRequested(f.second))
        await f.wait { f.loads > loads && !f.service.isLoading }
        #expect(f.writes == 1)
        f.receive?(.updated(f.second, didBecomeActive: false))
        for _ in 0..<20 { await Task.yield() }
        #expect(session.selectionTask == nil && f.dismissals == 0)
        session.cancel()
    }

    @Test func nativeForfeitUsesEligibleCircularSlotOrder() async throws {
        let f = try TurnBasedRegressionFixture()
        let a = NetworkPeer(id: .init(rawValue: "a"), displayName: "A")
        let b = NetworkPeer(id: .init(rawValue: "b"), displayName: "B")
        let id = try f.store.createMatch(participants: [a, f.player, b])
        let initial = try f.store.load(id: id, player: a.id)
        _ = try f.store.update(initial, player: a.id, change: .endTurn(Data(), [1]))
        try f.service.start()
        f.receive?(.quitRequested(id))
        await f.wait { f.writes == 1 && !f.service.isLoading }
        #expect(f.forfeitSlots == [2, 0])
        #expect(try f.store.load(id: id, player: f.player.id).currentTurnSlot == 2)
    }

    @Test func nativeForfeitEndsTheMatchWhenNoOtherParticipantCanContinue() async throws {
        let f = try TurnBasedRegressionFixture()
        let other = NetworkPeer(id: .init(rawValue: "other"), displayName: "Other")
        let id = try f.store.createMatch(participants: [f.player, other])
        let initial = try f.store.load(id: id, player: other.id)
        _ = try f.store.update(initial, player: other.id, change: .forfeit([]))
        try f.service.start()
        f.receive?(.quitRequested(id))
        await f.wait { f.writes == 1 && !f.service.isLoading }
        let result = try f.store.load(id: id, player: f.player.id)
        #expect(result.status == .ended)
        #expect(result.participants.allSatisfy { $0.outcome == .quit })
    }

    @Test func nativeForfeitFailureReachesThePresentationAlertPath() async throws {
        let f = try TurnBasedRegressionFixture()
        let window = TurnBasedRegressionWindow()
        var failure: GameCenterServiceError?
        let session = GameCenterTurnBasedPresentationSession<TurnBasedRegressionWindow>(service: f.service, request: .init(),
            driver: .init(present: { _, _, _ in }, dismiss: { f.dismissals += 1; $0() }),
            isCurrent: { true }, finished: { failure = $0 })
        session.begin(in: window)
        f.writeError = .gameCenter("Connection lost")
        f.receive?(.quitRequested(f.second))
        await f.wait { failure != nil }
        #expect(failure == .gameCenter("Connection lost") && f.dismissals == 1)
        #expect(f.service.selectedMatch == nil)
    }

    @Test func retiringTheListenerRejectsLateNativeForfeitRequests() async throws {
        let f = try TurnBasedRegressionFixture()
        try f.service.start()
        let receive = try #require(f.receive)
        f.context.invalidate()
        f.service.reset()
        receive(.quitRequested(f.second))
        for _ in 0..<20 { await Task.yield() }
        #expect(f.writes == 0)
    }

    @Test func browserMustLeaveBeforeAnOrdinaryUpdateCanBeASelection() {
        var state = GameCenterTurnBasedBrowserState()
        #expect(!state.allowsSelection(isDismissing: true))
        state.presented()
        #expect(!state.allowsSelection(isDismissing: false))
        #expect(state.allowsSelection(isDismissing: true))
        #expect(!state.allowsSelection(isDismissing: true, isInteractive: true))
        state.left()
        #expect(state.allowsSelection(isDismissing: false))
        state.presented()
        #expect(!state.allowsSelection(isDismissing: false))
        state.cancel()
        #expect(!state.allowsSelection(isDismissing: true))
    }
}

@MainActor @Suite struct GameCenterNativeQuitBridgeTests {
    @Test func listenerImplementsAndForwardsGameKitsQuitCallback() async {
        let events = NativeEventBox()
        let listener = GameCenterTurnBasedListener { events.values.append($0) }
        #expect(listener.responds(to: NSSelectorFromString("player:wantsToQuitMatch:")))
        listener.player(GKLocalPlayer.local, wantsToQuitMatch: QuitCallbackMatch())
        for _ in 0..<100 where events.values.isEmpty { await Task.yield() }
        #expect(events.values == [.quitRequested("native-quit-match")])
    }
}
@MainActor private final class NativeEventBox { var values: [GameCenterTurnBasedEvent] = [] }
private final class QuitCallbackMatch: GKTurnBasedMatch {
    override var matchID: String { "native-quit-match" }
}
