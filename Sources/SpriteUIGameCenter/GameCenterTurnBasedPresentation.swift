import SwiftUI
@preconcurrency import GameKit

/// Owns one native presentation, including its selected-match read and dismissal.
/// The injected driver keeps lifecycle tests independent of accounts and windows.
@MainActor
final class GameCenterTurnBasedPresentationSession<Window: AnyObject> {
    struct Driver {
        var present: (Window, GameCenterMatchRequest, @escaping @MainActor (GameCenterServiceError?) -> Void) throws -> Void
        var dismiss: (@escaping @MainActor () -> Void) -> Void
        var canSelect: @MainActor () -> Bool = { false }
    }
    private let service: GameCenterTurnBasedMatches
    private let request: GameCenterMatchRequest
    private let isCurrent: @MainActor () -> Bool
    private let finished: @MainActor (GameCenterServiceError?) -> Void
    private let driver: Driver
    private var lease: UUID?
    private var started = false
    private var finishing = false
    private var retired = false
    private(set) var selectionTask: Task<Void, Never>?

    init(service: GameCenterTurnBasedMatches, request: GameCenterMatchRequest,
         driver: Driver, isCurrent: @escaping @MainActor () -> Bool,
         finished: @escaping @MainActor (GameCenterServiceError?) -> Void) {
        self.service = service; self.request = request; self.driver = driver
        self.isCurrent = isCurrent; self.finished = finished
    }

    func begin(in window: Window) {
        guard !started, !retired, isCurrent() else { return }
        started = true
        do {
            _ = try request.nativeTurnBasedRequest()
            lease = try service.beginNativeSelection(isCurrent: isCurrent, canSelect: driver.canSelect,
                failed: { [weak self] in self?.finish($0) }) { [weak self] id in self?.nativeMatchSelected(id) }
            try driver.present(window, request) { [weak self] error in self?.finish(error) }
        } catch { finish(gameCenterServiceFailure(error)) }
    }

    func nativeMatchSelected(_ id: String) {
        guard !retired, !finishing, selectionTask == nil, isCurrent(), let lease else { return }
        selectionTask = Task { [weak self, service] in
            do {
                try await service.loadNativeSelection(id: id, lease: lease)
                self?.finish(nil)
            } catch {
                self?.finish(gameCenterServiceFailure(error))
            }
        }
    }

    private func finish(_ error: GameCenterServiceError?) {
        guard !retired, !finishing else { return }
        finishing = true
        releaseSelection()
        driver.dismiss { [weak self] in
            guard let self, !self.retired else { return }
            self.retired = true
            if self.isCurrent() { self.finished(error) }
        }
    }

    func cancel() {
        guard !retired else { return }
        retired = true
        releaseSelection()
        // A delegate result may already have begun dismissal. Never dismiss twice.
        if !finishing { driver.dismiss({}) }
    }

    private func releaseSelection() {
        selectionTask?.cancel()
        if let lease { service.endNativeSelection(lease) }
        lease = nil
    }
}

#if !os(watchOS)
@MainActor
private final class NativeTurnBasedMatchmaker: NSObject, @preconcurrency GKTurnBasedMatchmakerViewControllerDelegate {
    private(set) var controller: GKTurnBasedMatchmakerViewController?
    private var closed: (@MainActor (GameCenterServiceError?) -> Void)?
    var selected: (@MainActor (String) -> Void)?
    private var browser = GameCenterTurnBasedBrowserState()
    var canSelect: Bool {
        #if os(macOS)
        browser.allowsSelection(isDismissing: false)
        #else
        browser.allowsSelection(isDismissing: controller.map {
            $0.isBeingDismissed || $0.presentingViewController == nil
        } ?? false, isInteractive: controller?.transitionCoordinator?.isInteractive == true)
        #endif
    }
    #if os(macOS)
    private let dialog = GKDialogController()
    private var presented = false
    #else
    private let presentation = GameCenterUIKitPresentation()
    #endif

    func present(in window: TurnBasedWindow, request: GameCenterMatchRequest,
                 isCurrent: @escaping @MainActor () -> Bool,
                 closed: @escaping @MainActor (GameCenterServiceError?) -> Void) throws {
        guard GKLocalPlayer.local.isAuthenticated else { throw GameCenterServiceError.notAuthenticated }
        let controller = GKTurnBasedMatchmakerViewController(matchRequest: try request.nativeTurnBasedRequest())
        controller.turnBasedMatchmakerDelegate = self
        controller.showExistingMatches = true
        self.controller = controller
        self.closed = closed
        #if os(macOS)
        let presence = MatchmakerPresenceView(frame: .zero)
        presence.isHidden = true
        presence.windowChanged = { [weak self] attached in
            if attached { self?.browser.presented() } else { self?.browser.left() }
        }
        controller.view.addSubview(presence)
        dialog.parentWindow = window
        presented = dialog.present(controller)
        guard presented else { throw GameCenterServiceError.unavailable }
        #else
        presentation.start(controller, in: window, isCurrent: { [weak self, weak controller] in
            guard let controller else { return false }
            return self?.controller === controller && isCurrent()
        }, presented: { [weak self, weak controller] in
            guard let self, let controller, self.controller === controller else { return }
            self.browser.presented()
            controller.presentationController?.delegate = self
        }, failed: { [weak self] in self?.closed?(.unavailable) })
        #endif
    }

    func dismiss(completion: @escaping @MainActor () -> Void) {
        browser.cancel()
        closed = nil
        #if !os(macOS)
        presentation.cancel()
        #endif
        guard let controller else { completion(); return }
        self.controller = nil
        controller.turnBasedMatchmakerDelegate = nil
        #if os(macOS)
        if presented { presented = false; dialog.dismiss(self) }
        completion()
        #else
        controller.presentationController?.delegate = nil
        if controller.isBeingPresented, let transition = controller.transitionCoordinator {
            let registered = transition.animate(alongsideTransition: nil) { _ in
                controller.dismiss(animated: true, completion: completion)
            }
            if !registered { controller.dismiss(animated: true, completion: completion) }
        } else if controller.presentingViewController != nil {
            controller.dismiss(animated: true, completion: completion)
        } else { completion() }
        #endif
    }

    func turnBasedMatchmakerViewControllerWasCancelled(_ viewController: GKTurnBasedMatchmakerViewController) {
        guard viewController === controller else { return }
        browser.cancel()
        closed?(nil)
    }

    func turnBasedMatchmakerViewController(_ viewController: GKTurnBasedMatchmakerViewController, didFailWithError error: any Error) {
        guard viewController === controller else { return }
        closed?(gameCenterServiceFailure(error))
    }
    #if !os(tvOS)
    // Retain the explicit selection callback where GameKit provides it. Modern
    // turn events also arrive, so the session deduplicates both paths.
    func turnBasedMatchmakerViewController(_ viewController: GKTurnBasedMatchmakerViewController, didFind match: GKTurnBasedMatch) {
        guard viewController === controller else { return }
        selected?(match.matchID)
    }
    #endif
}

#if !os(macOS)
extension NativeTurnBasedMatchmaker: UIAdaptivePresentationControllerDelegate {
    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        guard presentationController.presentedViewController === controller else { return }
        browser.cancel()
        closed?(nil)
    }
}
#else
private final class MatchmakerPresenceView: NSView {
    var windowChanged: (@MainActor (Bool) -> Void)?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowChanged?(window != nil)
    }
}
#endif

@MainActor
private func turnBasedWindowHost(service: GameCenterTurnBasedMatches, request: GameCenterMatchRequest,
                                 isCurrent: @escaping @MainActor () -> Bool,
                                 finished: @escaping @MainActor (GameCenterServiceError?) -> Void) -> GameCenterDashboardWindowHost<TurnBasedWindow> {
    let native = NativeTurnBasedMatchmaker()
    let session = GameCenterTurnBasedPresentationSession<TurnBasedWindow>(service: service, request: request,
        driver: .init(present: { try native.present(in: $0, request: $1, isCurrent: isCurrent, closed: $2) },
                      dismiss: { native.dismiss(completion: $0) }, canSelect: { native.canSelect }), isCurrent: isCurrent, finished: finished)
    native.selected = { [weak session] in session?.nativeMatchSelected($0) }
    return GameCenterDashboardWindowHost(isCurrent: isCurrent, begin: { session.begin(in: $0) }, end: { session.cancel() })
}
#endif

#if os(iOS) || os(tvOS) || os(visionOS)
import UIKit
private typealias TurnBasedWindow = UIWindow

@MainActor
struct GameCenterTurnBasedPresentation: UIViewRepresentable {
    let service: GameCenterTurnBasedMatches
    let request: GameCenterMatchRequest
    let isCurrent: @MainActor () -> Bool
    let finished: @MainActor (GameCenterServiceError?) -> Void

    func makeCoordinator() -> GameCenterDashboardWindowHost<UIWindow> {
        turnBasedWindowHost(service: service, request: request, isCurrent: isCurrent, finished: finished)
    }
    func makeUIView(context: Context) -> Anchor {
        let view = Anchor(frame: .zero)
        view.isHidden = true
        view.isUserInteractionEnabled = false
        let host = context.coordinator
        view.windowChanged = { [weak host] window in host?.attach(to: window) }
        return view
    }
    func updateUIView(_ view: Anchor, context: Context) { context.coordinator.attach(to: view.window) }
    static func dismantleUIView(_ view: Anchor, coordinator: GameCenterDashboardWindowHost<UIWindow>) {
        view.windowChanged = nil
        coordinator.cancel()
    }
    final class Anchor: UIView {
        var windowChanged: (@MainActor (UIWindow?) -> Void)?
        override func didMoveToWindow() {
            super.didMoveToWindow()
            windowChanged?(window)
        }
    }
}
#elseif os(macOS)
import AppKit
private typealias TurnBasedWindow = NSWindow

@MainActor
struct GameCenterTurnBasedPresentation: NSViewRepresentable {
    let service: GameCenterTurnBasedMatches
    let request: GameCenterMatchRequest
    let isCurrent: @MainActor () -> Bool
    let finished: @MainActor (GameCenterServiceError?) -> Void

    func makeCoordinator() -> GameCenterDashboardWindowHost<NSWindow> {
        turnBasedWindowHost(service: service, request: request, isCurrent: isCurrent, finished: finished)
    }
    func makeNSView(context: Context) -> Anchor {
        let view = Anchor(frame: .zero)
        view.isHidden = true
        let host = context.coordinator
        view.windowChanged = { [weak host] window in host?.attach(to: window) }
        return view
    }
    func updateNSView(_ view: Anchor, context: Context) { context.coordinator.attach(to: view.window) }
    static func dismantleNSView(_ view: Anchor, coordinator: GameCenterDashboardWindowHost<NSWindow>) {
        view.windowChanged = nil
        coordinator.cancel()
    }
    final class Anchor: NSView {
        var windowChanged: (@MainActor (NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            windowChanged?(window)
        }
    }
}
#else
@MainActor
struct GameCenterTurnBasedPresentation: View {
    let service: GameCenterTurnBasedMatches
    let request: GameCenterMatchRequest
    let isCurrent: @MainActor () -> Bool
    let finished: @MainActor (GameCenterServiceError?) -> Void
    var body: some View {
        EmptyView().task { if isCurrent() { finished(.unavailable) } }
    }
}
#endif

/// A background save is not a selection merely because the browser is open.
struct GameCenterTurnBasedBrowserState {
    private var hasPresented = false
    private var hasLeft = false
    private var isCancelled = false
    mutating func presented() { hasPresented = true; hasLeft = false }
    mutating func left() { if hasPresented { hasLeft = true } }
    mutating func cancel() { isCancelled = true }
    func allowsSelection(isDismissing: Bool, isInteractive: Bool = false) -> Bool {
        !isCancelled && !isInteractive && hasPresented && (hasLeft || isDismissing)
    }
}
