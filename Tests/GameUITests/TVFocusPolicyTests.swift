import Foundation
@testable import GameUI
import Testing

@Suite struct TVFocusPolicyTests {
    private let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
    private let source = CGRect(x: 160, y: 120, width: 40, height: 30)

    @Test func forwardNavigationNeverGetsAWrapGuide() {
        let targets: [(TVFocusPolicy.Direction, CGRect)] = [
            (.up, source.offsetBy(dx: 0, dy: -60)),
            (.down, source.offsetBy(dx: 0, dy: 60)),
            (.left, source.offsetBy(dx: -60, dy: 0)),
            (.right, source.offsetBy(dx: 60, dy: 0))
        ]
        for (direction, target) in targets {
            #expect(TVFocusPolicy.guideFrame(from: source, to: target, direction: direction,
                                             candidates: [source, target], bounds: bounds) == nil)
        }
    }

    @Test func wrappingStaysInTheFocusedLaneBeyondOrdinaryCandidates() throws {
        let candidates = [source, CGRect(x: 30, y: 20, width: 300, height: 240)]
        let targets: [(TVFocusPolicy.Direction, CGRect)] = [
            (.up, source.offsetBy(dx: 0, dy: 60)),
            (.down, source.offsetBy(dx: 0, dy: -60)),
            (.left, source.offsetBy(dx: 60, dy: 0)),
            (.right, source.offsetBy(dx: -60, dy: 0))
        ]
        for (direction, target) in targets {
            let frame = try #require(TVFocusPolicy.guideFrame(from: source, to: target, direction: direction,
                                                              candidates: candidates, bounds: bounds))
            switch direction {
            case .up:
                #expect(frame.maxY < 20)
                #expect(frame.minX == source.minX && frame.width == source.width)
            case .down:
                #expect(frame.minY > 260)
                #expect(frame.minX == source.minX && frame.width == source.width)
            case .left:
                #expect(frame.maxX < 30)
                #expect(frame.minY == source.minY && frame.height == source.height)
            case .right:
                #expect(frame.minX > 330)
                #expect(frame.minY == source.minY && frame.height == source.height)
            }
            #expect(bounds.contains(frame))
        }
    }

    @Test func boundaryTouchingTargetsKeepGuidesInsideTheNativeSurface() throws {
        for direction in TVFocusPolicy.Direction.allCases {
            let target: CGRect
            switch direction {
            case .up: target = source.offsetBy(dx: 0, dy: 60)
            case .down: target = source.offsetBy(dx: 0, dy: -60)
            case .left: target = source.offsetBy(dx: 60, dy: 0)
            case .right: target = source.offsetBy(dx: -60, dy: 0)
            }
            let frame = try #require(TVFocusPolicy.guideFrame(from: source, to: target, direction: direction,
                                                              candidates: [bounds], bounds: bounds))
            #expect(bounds.contains(frame))
            #expect(frame.width > 0 && frame.height > 0)
        }
    }

    @Test func invalidGeometryAndSelfDestinationsFailClosed() {
        let invalid: [CGRect] = [.null, .infinite, .zero,
                               CGRect(x: CGFloat.nan, y: 0, width: 20, height: 20)]
        let target = source.offsetBy(dx: -80, dy: 0)
        for rect in invalid {
            #expect(TVFocusPolicy.guideFrame(from: rect, to: target, direction: .right,
                                             candidates: [], bounds: bounds) == nil)
            #expect(TVFocusPolicy.guideFrame(from: source, to: rect, direction: .right,
                                             candidates: [], bounds: bounds) == nil)
            #expect(TVFocusPolicy.guideFrame(from: source, to: target, direction: .right,
                                             candidates: [], bounds: rect) == nil)
        }
        #expect(TVFocusPolicy.guideFrame(from: source, to: source, direction: .right,
                                         candidates: [], bounds: bounds) == nil)
    }

    @Test func menuAutorepeatProducesExactlyOneCancellationOnRelease() {
        var press = TVFocusMenuPress()
        let menuResult1 = press.begin(canHandle: true)
        #expect(menuResult1)
        let menuResult2 = press.begin(canHandle: true)
        #expect(menuResult2)
        let menuResult3 = press.begin(canHandle: true)
        #expect(menuResult3)
        let release = press.end(isEligible: true)
        #expect(release.consumed && release.shouldCancel)
        let duplicate = press.end(isEligible: true)
        #expect(!duplicate.consumed && !duplicate.shouldCancel)
    }

    @Test func focusLossOrDetachConsumesTheOwnedReleaseWithoutCancellation() {
        var press = TVFocusMenuPress()
        let menuResult4 = press.begin(canHandle: true)
        #expect(menuResult4)
        press.cancel()
        // An autorepeat after handoff cannot rearm the cancelled press.
        let menuResult5 = press.begin(canHandle: true)
        #expect(menuResult5)
        let release = press.end(isEligible: true)
        #expect(release.consumed && !release.shouldCancel)
        let menuResult6 = press.begin(canHandle: true)
        #expect(menuResult6)
        let menuResult7 = press.end(isEligible: true).shouldCancel
        #expect(menuResult7)
    }

    @Test func eligibilityIsRecheckedAtMenuRelease() {
        var press = TVFocusMenuPress()
        let menuResult8 = press.begin(canHandle: true)
        #expect(menuResult8)
        let release = press.end(isEligible: false)
        #expect(release.consumed && !release.shouldCancel)
    }

    @Test func legacyOrNativeControlMenuPressesAreNotConsumed() {
        var press = TVFocusMenuPress()
        let menuResult9 = press.begin(canHandle: false)
        #expect(!menuResult9)
        let release = press.end(isEligible: true)
        #expect(!release.consumed && !release.shouldCancel)
    }
}

@Suite struct TVFocusRequestQueueTests {
    @Test func scopeResetsOnceBeforeApplyingEachCurrentRequest() {
        var queue = TVFocusRequestQueue<String>()
        _ = queue.enqueue("item-4")
        let revision = queue.revision
        let resetFirst = queue.beginScopeReset(revision)
        let retry = queue.finish(revision, retry: true)
        let resetAgain = queue.beginScopeReset(revision)
        #expect(resetFirst && retry && !resetAgain)
        // A duplicate frame request must not restart the scope reset.
        _ = queue.enqueue("item-4")
        let resetDuplicate = queue.beginScopeReset(revision)
        #expect(!resetDuplicate && queue.isCurrent(revision))
    }

    @Test func replacingOrCancellingDuringScopeResetRejectsStaleApplication() {
        var queue = TVFocusRequestQueue<String>()
        _ = queue.enqueue("old-item")
        let oldRevision = queue.revision
        let resetOld = queue.beginScopeReset(oldRevision)
        _ = queue.enqueue("new-item")
        let resetStale = queue.beginScopeReset(oldRevision)
        let retryLatest = queue.finish(oldRevision, retry: true)
        let currentRevision = queue.revision
        let resetCurrent = queue.beginScopeReset(currentRevision)
        #expect(resetOld && !resetStale && retryLatest && resetCurrent)
        queue.invalidate()
        let resetCancelled = queue.beginScopeReset(currentRevision)
        let retryCancelled = queue.finish(currentRevision, retry: true)
        #expect(!resetCancelled && !retryCancelled && queue.request == nil)
        _ = queue.enqueue("new-item")
        let resetNew = queue.beginScopeReset(queue.revision)
        #expect(resetNew)
    }

    @Test func repeatedFrameRequestsCoalesceAndLatestTargetWins() {
        var queue = TVFocusRequestQueue<String>()
        let firstNeedsCallback = queue.enqueue("item-1")
        let originalRevision = queue.revision
        let duplicateNeedsCallback = queue.enqueue("item-1")
        #expect(firstNeedsCallback && !duplicateNeedsCallback)
        #expect(queue.revision == originalRevision)
        let replacementNeedsCallback = queue.enqueue("item-4")
        #expect(!replacementNeedsCallback)
        #expect(queue.request == "item-4")
        #expect(!queue.isCurrent(originalRevision))
    }

    @Test func replacementDuringNativeUpdateSurvivesTheOldCompletion() {
        var queue = TVFocusRequestQueue<String>()
        _ = queue.enqueue("old-modal")
        let applyingRevision = queue.revision
        _ = queue.enqueue("restored-item-4")
        let needsNextCallback = queue.finish(applyingRevision)
        #expect(needsNextCallback)
        #expect(queue.request == "restored-item-4")
        let duplicateNeedsCallback = queue.enqueue("restored-item-4")
        #expect(!duplicateNeedsCallback)
    }

    @Test func renderingDefersWithoutLosingThePendingRequest() {
        var queue = TVFocusRequestQueue<String>()
        _ = queue.enqueue("item-4")
        let revision = queue.revision
        let needsRetry = queue.finish(revision, retry: true)
        #expect(needsRetry && queue.isCurrent(revision))
        let needsAnotherCallback = queue.finish(revision)
        #expect(!needsAnotherCallback && queue.request == nil)
        #expect(!queue.isCurrent(revision))
        let newRequestNeedsCallback = queue.enqueue("next-modal")
        #expect(newRequestNeedsCallback)
    }

    @Test func detachInvalidatesWorkAndReattachReusesTheQueuedCallback() {
        var queue = TVFocusRequestQueue<String>()
        _ = queue.enqueue("old-controller")
        let staleRevision = queue.revision
        queue.invalidate()
        let needsExtraCallback = queue.enqueue("new-controller")
        #expect(!needsExtraCallback)
        #expect(!queue.isCurrent(staleRevision))
        #expect(queue.request == "new-controller")
    }

    @Test func stoppingMakesAnAlreadyQueuedCallbackHarmless() {
        var queue = TVFocusRequestQueue<String>()
        _ = queue.enqueue("item-4")
        let staleRevision = queue.revision
        queue.invalidate()
        let needsAnotherCallback = queue.finish(staleRevision)
        #expect(!needsAnotherCallback && queue.request == nil)
        #expect(!queue.isCurrent(staleRevision))
    }

    @Test func clearOrExternalHandoffCannotBeRevivedByAnInFlightRetry() {
        var queue = TVFocusRequestQueue<String>()
        _ = queue.enqueue("item-4")
        let applyingRevision = queue.revision
        queue.invalidate()
        let needsRetry = queue.finish(applyingRevision, retry: true)
        #expect(!needsRetry && queue.request == nil)
        #expect(!queue.isCurrent(applyingRevision))
        // A later explicit request is fresh, even when it targets the same item.
        let needsCallback = queue.enqueue("item-4")
        #expect(needsCallback && queue.revision != applyingRevision)
    }
}

@Suite struct TVFocusNativeIntentTests {
    @Test func validatedScrollHandoffCanBridgeAnEmptyNativeFocus() {
        #expect(!TVFocusPolicy.shouldCancelPendingFocus(pending: "B", next: nil, applying: false,
                                                        preservingScrollHandoff: true))
        #expect(TVFocusPolicy.shouldCancelPendingFocus(pending: "B", next: nil, applying: false))
        #expect(TVFocusPolicy.shouldCancelPendingFocus(pending: Optional<String>.none, next: nil, applying: false,
                                                       preservingScrollHandoff: true))
    }

    @Test func externalFocusAlwaysSupersedesAScrollHandoff() {
        #expect(TVFocusPolicy.shouldCancelPendingFocus(pending: "B", next: "C", applying: false,
                                                       preservingScrollHandoff: true))
        #expect(!TVFocusPolicy.shouldCancelPendingFocus(pending: "B", next: "B", applying: false,
                                                        preservingScrollHandoff: true))
    }

    @Test func newerNativeTargetDiscardsQueuedTargetAndItsRetry() {
        var queue = TVFocusRequestQueue<String>()
        _ = queue.enqueue("B")
        let revision = queue.revision
        let cancel = TVFocusPolicy.shouldCancelPendingFocus(pending: queue.request, next: "C", applying: false)
        if cancel { queue.invalidate() }
        let needsRetry = queue.finish(revision, retry: true)
        #expect(cancel && !needsRetry && queue.request == nil)
        #expect(!queue.isCurrent(revision))
    }

    @Test func matchingConfirmationAndDeliberateApplicationPreserveQueuedIntent() {
        var queue = TVFocusRequestQueue<String>()
        _ = queue.enqueue("B")
        let revision = queue.revision
        #expect(!TVFocusPolicy.shouldCancelPendingFocus(pending: queue.request, next: "B", applying: false))
        #expect(!TVFocusPolicy.shouldCancelPendingFocus(pending: queue.request, next: "C", applying: true))
        #expect(queue.isCurrent(revision))
        #expect(TVFocusPolicy.shouldCancelPendingFocus(pending: queue.request, next: nil, applying: false))
    }

    @Test func menuCancelsHeldSelectAndWinsASharedReleaseBatch() {
        var select = TVFocusSelectPress()
        var menu = TVFocusMenuPress()
        let beganSelect = select.begin(isEligible: true)
        select.cancel()
        let beganMenu = menu.begin(canHandle: true)
        let activated = select.end(menuHasPriority: menu.blocksSelection)
        let cancelled = menu.end(isEligible: true)
        #expect(beganSelect && beganMenu)
        #expect(!activated && cancelled.consumed && cancelled.shouldCancel)
    }

    @Test func menuReleaseCannotRearmTheStillHeldSelectThroughAutorepeat() {
        var select = TVFocusSelectPress()
        var menu = TVFocusMenuPress()
        _ = select.begin(isEligible: true)
        select.cancel()
        _ = menu.begin(canHandle: true)
        let cancelled = menu.end(isEligible: true)
        let repeatedSelect = select.begin(isEligible: true)
        let staleActivation = select.end(menuHasPriority: false)
        #expect(cancelled.shouldCancel && !repeatedSelect && !staleActivation)
        let freshSelect = select.begin(isEligible: true)
        let freshActivation = select.end(menuHasPriority: false)
        #expect(freshSelect && freshActivation)
    }

    @Test func selectBeginningWhileMenuIsHeldNeverActivatesOnItsRelease() {
        var select = TVFocusSelectPress()
        var menu = TVFocusMenuPress()
        _ = menu.begin(canHandle: true)
        let beganSelect = select.begin(isEligible: !menu.blocksSelection)
        _ = menu.end(isEligible: true)
        let activated = select.end(menuHasPriority: false)
        #expect(!beganSelect && !activated)
    }

    @Test func menuReleaseSuppressesSelectEvenWhenItsBeginWasNotDelivered() {
        var select = TVFocusSelectPress()
        _ = select.begin(isEligible: true)
        let activated = select.end(menuHasPriority: true)
        #expect(!activated)
    }
}
