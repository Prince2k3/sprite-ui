#if os(iOS) || os(tvOS) || os(visionOS)
import UIKit

/// Presentation anchors can join a window before SwiftUI's modal transition
/// finishes. Resolve the window's current presenter only when it is ready.
@MainActor
final class GameCenterUIKitPresentation {
    private let retry: @MainActor () async throws -> Void
    private let maximumChecks: Int
    private let presentController: @MainActor (UIViewController, UIViewController) -> Void
    private let accepted: @MainActor (UIViewController) -> Bool
    private(set) var task: Task<Void, Never>?

    init(maximumChecks: Int = 400,
         retry: @escaping @MainActor () async throws -> Void = { try await Task.sleep(for: .milliseconds(25)) },
         present: @escaping @MainActor (UIViewController, UIViewController) -> Void = { $0.present($1, animated: true) },
         accepted: @escaping @MainActor (UIViewController) -> Bool = { $0.presentingViewController != nil }) {
        self.maximumChecks = maximumChecks; self.retry = retry
        presentController = present; self.accepted = accepted
    }

    func start(_ controller: UIViewController, in window: UIWindow,
               isCurrent: @escaping @MainActor () -> Bool,
               presented: @escaping @MainActor () -> Void = {},
               failed: @escaping @MainActor () -> Void) {
        cancel()
        task = Task { [weak self, weak window] in
            guard let self else { return }
            var submitted = false
            do {
                for _ in 0..<maximumChecks {
                    guard !Task.isCancelled, isCurrent(), let window else { return }
                    if submitted {
                        if accepted(controller) { presented(); return }
                    } else if let presenter = Self.presenter(in: window) {
                        submitted = true
                        presentController(presenter, controller)
                        if accepted(controller) { presented(); return }
                    }
                    try await retry()
                }
                if !Task.isCancelled, isCurrent() { failed() }
            } catch is CancellationError { }
            catch { if !Task.isCancelled, isCurrent() { failed() } }
        }
    }

    func cancel() { task?.cancel(); task = nil }

    private static func presenter(in window: UIWindow) -> UIViewController? {
        guard var presenter = window.rootViewController else { return nil }
        while true {
            // Check the entire chain, including a parent whose child is about
            // to disappear; never present from a stale topmost controller.
            guard !presenter.isBeingPresented, !presenter.isBeingDismissed else { return nil }
            guard let next = presenter.presentedViewController else { break }
            presenter = next
        }
        guard presenter.viewIfLoaded?.window === window, !(presenter is UIAlertController) else { return nil }
        return presenter
    }
}
#endif
