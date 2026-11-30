@testable import SpriteUIGameCenter
import Testing

@MainActor @Suite struct GameCenterDashboardWindowHostTests {
    @Test func attachedWindowIsUsedOnceAfterTheViewUpdate() async throws {
        let window = DashboardWindowFixture()
        var received: DashboardWindowFixture?
        var starts = 0
        let host = GameCenterDashboardWindowHost<DashboardWindowFixture>(begin: { received = $0; starts += 1 }, end: {})
        host.attach(to: window)
        let pending = try #require(host.pendingPresentation)
        #expect(starts == 0)
        await pending.value
        #expect(received === window)
        #expect(starts == 1)
        host.attach(to: window)
        #expect(host.pendingPresentation == nil)
        #expect(starts == 1)
    }

    @Test func detachmentCancelsPendingPresentationAndReattachmentCanStart() async throws {
        let window = DashboardWindowFixture()
        var starts = 0
        let host = GameCenterDashboardWindowHost<DashboardWindowFixture>(begin: { _ in starts += 1 }, end: {})
        host.attach(to: window)
        let retired = try #require(host.pendingPresentation)
        host.attach(to: nil)
        await retired.value
        #expect(starts == 0)
        host.attach(to: window)
        let next = try #require(host.pendingPresentation)
        await next.value
        #expect(starts == 1)
    }

    @Test func latestWindowWinsWhilePresentationIsQueued() async throws {
        let first = DashboardWindowFixture(), second = DashboardWindowFixture()
        var received: DashboardWindowFixture?
        let host = GameCenterDashboardWindowHost<DashboardWindowFixture>(begin: { received = $0 }, end: {})
        host.attach(to: first)
        let old = try #require(host.pendingPresentation)
        host.attach(to: second)
        let current = try #require(host.pendingPresentation)
        await old.value
        await current.value
        #expect(received === second)
    }

    @Test func cancellationStopsQueuedWorkAndEndsObservationOnce() async throws {
        let window = DashboardWindowFixture()
        var starts = 0, ends = 0
        let host = GameCenterDashboardWindowHost<DashboardWindowFixture>(begin: { _ in starts += 1 }, end: { ends += 1 })
        host.attach(to: window)
        let pending = try #require(host.pendingPresentation)
        host.cancel()
        host.cancel()
        await pending.value
        host.attach(to: window)
        #expect(starts == 0 && ends == 1)
        #expect(host.pendingPresentation == nil)
    }

    @Test func pendingPresentationDoesNotRetainTheWindow() async throws {
        var window: DashboardWindowFixture? = DashboardWindowFixture()
        weak var weakWindow = window
        var starts = 0
        let host = GameCenterDashboardWindowHost<DashboardWindowFixture>(begin: { _ in starts += 1 }, end: {})
        host.attach(to: window)
        let pending = try #require(host.pendingPresentation)
        window = nil
        #expect(weakWindow == nil)
        await pending.value
        #expect(starts == 0)
    }

    @Test func retiredRequestIsRejectedBeforeSwiftUIDismantlesTheAnchor() async throws {
        let window = DashboardWindowFixture()
        var revision = 1, starts = 0
        let host = GameCenterDashboardWindowHost<DashboardWindowFixture>(
            isCurrent: { revision == 1 }, begin: { _ in starts += 1 }, end: {})
        host.attach(to: window)
        let pending = try #require(host.pendingPresentation)
        revision = 2
        await pending.value
        #expect(starts == 0)
    }
}

private final class DashboardWindowFixture {}
