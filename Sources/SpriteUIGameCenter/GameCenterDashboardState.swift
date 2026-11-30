import Synchronization

/// Tracks the dashboard independently of GameKit's trigger callback, which can
/// arrive while it is visible, after dismissal, or without any presentation.
struct GameCenterDashboardState: Sendable {
    enum Result: Equatable, Sendable { case finished, unavailable }
    private(set) var isFinished = false
    private var hasPresented = false

    mutating func presentationChanged(isPresenting: Bool) -> Result? {
        guard !isFinished else { return nil }
        if isPresenting {
            hasPresented = true
            return nil
        }
        guard hasPresented else { return nil }
        isFinished = true
        return .finished
    }

    mutating func triggerCompleted(isPresenting: Bool) -> Result? {
        guard !isFinished else { return nil }
        if isPresenting {
            hasPresented = true
            return nil
        }
        isFinished = true
        return hasPresented ? .finished : .unavailable
    }

    mutating func cancel() { isFinished = true }
}

/// Records KVO evidence at its source, before scheduling any UI callback. A
/// delayed main-queue delivery cannot let trigger completion erase that evidence.
final class GameCenterDashboardEvents: Sendable {
    private struct Storage: Sendable {
        var state = GameCenterDashboardState()
        var result: GameCenterDashboardState.Result?
    }
    private let storage = Mutex(Storage())

    func presentationChanged(isPresenting: Bool) {
        storage.withLock {
            if let result = $0.state.presentationChanged(isPresenting: isPresenting) { $0.result = result }
        }
    }

    func triggerCompleted(isPresenting: Bool) {
        storage.withLock {
            if let result = $0.state.triggerCompleted(isPresenting: isPresenting) { $0.result = result }
        }
    }

    func failedToStart() {
        storage.withLock {
            guard !$0.state.isFinished else { return }
            $0.state.cancel()
            $0.result = .unavailable
        }
    }

    func takeResult() -> GameCenterDashboardState.Result? {
        storage.withLock {
            defer { $0.result = nil }
            return $0.result
        }
    }

    func cancel() {
        storage.withLock {
            $0.state.cancel()
            $0.result = nil
        }
    }
}
