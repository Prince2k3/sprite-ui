/// Defers presentation until the invisible anchor joins an app window. Repeated
/// SwiftUI updates do not retrigger it; detachment cancels queued work.
@MainActor
final class GameCenterDashboardWindowHost<Window: AnyObject> {
    private(set) var pendingPresentation: Task<Void, Never>?
    private var started = false
    private var retired = false
    private let begin: @MainActor (Window) -> Void
    private let end: @MainActor () -> Void
    private let isCurrent: @MainActor () -> Bool

    init(isCurrent: @escaping @MainActor () -> Bool = { true },
         begin: @escaping @MainActor (Window) -> Void, end: @escaping @MainActor () -> Void) {
        self.isCurrent = isCurrent
        self.begin = begin
        self.end = end
    }

    func attach(to window: Window?) {
        guard !retired, !started else { return }
        pendingPresentation?.cancel()
        pendingPresentation = nil
        guard let window else { return }
        // Do not change observable service state during a representable update.
        pendingPresentation = Task { @MainActor [weak self, weak window] in
            guard !Task.isCancelled, let self, !self.retired else { return }
            self.pendingPresentation = nil
            guard let window, self.isCurrent() else { return }
            self.started = true
            self.begin(window)
        }
    }

    func cancel() {
        guard !retired else { return }
        retired = true
        pendingPresentation?.cancel()
        pendingPresentation = nil
        end()
    }
}
