@testable import SpriteUIGameCenter
import Testing

@Suite struct GameCenterDashboardStateTests {
    @Test func triggerWithoutPresentationIsAnError() {
        var state = GameCenterDashboardState()
        #expect(state.presentationChanged(isPresenting: false) == nil)
        #expect(state.triggerCompleted(isPresenting: false) == .unavailable)
        #expect(state.isFinished)
        #expect(state.triggerCompleted(isPresenting: false) == nil)
    }

    @Test func completionWhileVisibleWaitsForDismissal() {
        var state = GameCenterDashboardState()
        #expect(state.presentationChanged(isPresenting: true) == nil)
        #expect(state.triggerCompleted(isPresenting: true) == nil)
        #expect(!state.isFinished)
        #expect(state.presentationChanged(isPresenting: false) == .finished)
        #expect(state.triggerCompleted(isPresenting: false) == nil)
    }

    @Test func dismissalBeforeTriggerCallbackFinishesOnlyOnce() {
        var state = GameCenterDashboardState()
        #expect(state.presentationChanged(isPresenting: true) == nil)
        #expect(state.presentationChanged(isPresenting: false) == .finished)
        #expect(state.triggerCompleted(isPresenting: false) == nil)
        #expect(state.presentationChanged(isPresenting: false) == nil)
    }

    @Test func triggerCanConfirmPresentationBeforeObservationArrives() {
        var state = GameCenterDashboardState()
        #expect(state.triggerCompleted(isPresenting: true) == nil)
        #expect(state.presentationChanged(isPresenting: false) == .finished)
    }

    @Test func triggerAfterPresentationCanConfirmDismissalBeforeObservation() {
        var state = GameCenterDashboardState()
        #expect(state.presentationChanged(isPresenting: true) == nil)
        #expect(state.triggerCompleted(isPresenting: false) == .finished)
        #expect(state.presentationChanged(isPresenting: false) == nil)
    }

    @Test func cancellationIgnoresRetiredCallbacks() {
        var state = GameCenterDashboardState()
        state.cancel()
        #expect(state.presentationChanged(isPresenting: true) == nil)
        #expect(state.triggerCompleted(isPresenting: false) == nil)
        #expect(state.presentationChanged(isPresenting: false) == nil)
    }

    @Test func delayedObservationDeliveryCannotLosePresentationEvidence() {
        let events = GameCenterDashboardEvents()
        // KVO records its events, but the main queue has not delivered them yet.
        events.presentationChanged(isPresenting: true)
        events.presentationChanged(isPresenting: false)
        // Trigger completion reaches the UI first and observes a closed dashboard.
        events.triggerCompleted(isPresenting: false)
        #expect(events.takeResult() == .finished)
        #expect(events.takeResult() == nil)
    }

    @Test func cancellationDropsQueuedResultsAndLateCallbacks() {
        let events = GameCenterDashboardEvents()
        events.presentationChanged(isPresenting: true)
        events.presentationChanged(isPresenting: false)
        events.cancel()
        events.triggerCompleted(isPresenting: false)
        #expect(events.takeResult() == nil)
    }

    @Test func unavailableStartIsDeliveredOnlyOnce() {
        let events = GameCenterDashboardEvents()
        events.failedToStart()
        #expect(events.takeResult() == .unavailable)
        events.failedToStart()
        events.triggerCompleted(isPresenting: false)
        #expect(events.takeResult() == nil)
    }
}
