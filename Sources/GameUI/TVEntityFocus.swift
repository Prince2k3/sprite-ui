import Foundation

/// Geometry and press pairing stay independent of a window/focus engine.
internal enum TVFocusPolicy {
    enum Direction: CaseIterable, Equatable { case up, down, left, right }

    static func shouldCancelPendingFocus<Key: Equatable>(pending: Key?, next: Key?, applying: Bool,
                                                        preservingScrollHandoff: Bool = false) -> Bool {
        guard let next else { return pending == nil || !preservingScrollHandoff }
        return !applying && pending.map { $0 != next } == true
    }

    /// Put the fallback beyond ordinary candidates, in the focused item's lane.
    /// The destination must be behind the source: forward movement belongs to UIKit.
    static func guideFrame(from source: CGRect, to destination: CGRect, direction: Direction,
                           candidates: [CGRect], bounds: CGRect) -> CGRect? {
        func valid(_ rect: CGRect) -> Bool {
            !rect.isNull && !rect.isInfinite && rect.width > 0 && rect.height > 0
                && [rect.minX, rect.maxX, rect.minY, rect.maxY].allSatisfy(\.isFinite)
        }
        guard valid(source), valid(destination), valid(bounds) else { return nil }
        let horizontal = direction == .left || direction == .right
        let positive = direction == .right || direction == .down
        let delta = horizontal ? destination.midX - source.midX : destination.midY - source.midY
        guard positive ? delta < 0 : delta > 0 else { return nil }
        let extent = candidates.filter(valid).reduce(source) { $0.union($1) }
        // Stay inside the focus environment even when a target touches its boundary.
        let thickness: CGFloat = min(1, horizontal ? bounds.width : bounds.height)
        let frame: CGRect
        switch direction {
        case .up:
            frame = CGRect(x: source.minX, y: max(bounds.minY, extent.minY - thickness - 1),
                           width: source.width, height: thickness)
        case .down:
            frame = CGRect(x: source.minX, y: min(bounds.maxY - thickness, extent.maxY + 1),
                           width: source.width, height: thickness)
        case .left:
            frame = CGRect(x: max(bounds.minX, extent.minX - thickness - 1), y: source.minY,
                           width: thickness, height: source.height)
        case .right:
            frame = CGRect(x: min(bounds.maxX - thickness, extent.maxX + 1), y: source.minY,
                           width: thickness, height: source.height)
        }
        let clipped = frame.intersection(bounds)
        return valid(clipped) ? clipped : nil
    }
}

/// A swallowed Menu press keeps ownership through cancellation/handoff so its
/// release cannot also reach a native control or the responder chain.
internal struct TVFocusMenuPress {
    private var owned = false
    private var valid = false
    var blocksSelection: Bool { owned }

    mutating func begin(canHandle: Bool) -> Bool {
        if owned { return true }
        guard canHandle else { return false }
        owned = true; valid = true
        return true
    }
    mutating func cancel() { valid = false }
    mutating func end(isEligible: Bool) -> (consumed: Bool, shouldCancel: Bool) {
        let result = (owned, owned && valid && isEligible)
        owned = false; valid = false
        return result
    }
}

/// Cancellation disarms a held Select until its physical release, including
/// autorepeat arriving after Menu has already been released.
internal struct TVFocusSelectPress {
    private(set) var isHeld = false
    private var valid = false

    mutating func begin(isEligible: Bool) -> Bool {
        guard !isHeld else { return false }
        isHeld = true; valid = isEligible
        return valid
    }
    mutating func cancel() { valid = false }
    mutating func end(menuHasPriority: Bool) -> Bool {
        let activate = isHeld && valid && !menuHasPriority
        isHeld = false; valid = false
        return activate
    }
}

/// Keep one queued callback while letting newer requests supersede its work.
internal struct TVFocusRequestQueue<Request: Equatable> {
    private(set) var request: Request?
    private(set) var revision: UInt64 = 0
    private var scheduled = false
    private var scopeResetRevision: UInt64?

    mutating func enqueue(_ request: Request) -> Bool {
        if self.request != request { self.request = request; revision &+= 1 }
        guard !scheduled else { return false }
        scheduled = true
        return true
    }

    func isCurrent(_ revision: UInt64) -> Bool { request != nil && self.revision == revision }

    /// The first application yields after resetting its enclosing SwiftUI scope.
    /// Retries of the same request must not repeatedly restart that reset.
    mutating func beginScopeReset(_ revision: UInt64) -> Bool {
        guard isCurrent(revision), scopeResetRevision != revision else { return false }
        scopeResetRevision = revision
        return true
    }

    /// Called after applying a snapshot. A replacement needs the next callback;
    /// a renderer still on the stack needs the same request deferred again.
    mutating func finish(_ revision: UInt64, retry: Bool = false, awaitingConfirmation: Bool = false) -> Bool {
        let current = self.revision == revision
        if current && !retry && !awaitingConfirmation { invalidate() }
        scheduled = request != nil && (!current || retry)
        return scheduled
    }

    mutating func invalidate() { request = nil; scopeResetRevision = nil; revision &+= 1 }
}

#if os(tvOS)
import Dispatch
import os
private let tvFocusProbe = Logger(subsystem: "SpriteUIFocusProbe", category: "Focus")
@_spi(Backend) import ECSCore
@_spi(Backend) import SpriteBackend
import SwiftUI
import UIKit

private final class TVFocusMovementObservation {
    private let token: NSObjectProtocol
    init(_ action: @escaping @Sendable (Notification) -> Void) {
        token = NotificationCenter.default.addObserver(forName: UIFocusSystem.movementDidFailNotification,
                                                       object: nil, queue: .main, using: action)
    }
    deinit { NotificationCenter.default.removeObserver(token) }
}

/// Native focus items preserve UIKit navigation, repeat timing and control handoff.
@MainActor
final class TVEntityFocus {
    private weak var view: GameSKView?
    let session: EntityFocusSession
    private var proxies: [EntityFocusSession.Key: EntityFocusProxy] = [:]
    private var subscriptions: [EventSubscription] = []
    private var movementObservation: TVFocusMovementObservation?
    private var synchronizing = false
    private var synchronizationScheduled = false
    private var stopped = false
    private var requestingFocus = false
    private var applyingNativeFocus = false
    private struct AncestorStamp: Equatable {
        let instance: ObjectIdentifier
        let activation: UInt64
        let group: UInt64?
    }
    private struct NativeFocusRequest: Equatable {
        let key: EntityFocusSession.Key
        let view: ObjectIdentifier
        let surface: ObjectIdentifier
        let window: ObjectIdentifier
        let host: ObjectIdentifier
        let controller: ObjectIdentifier
        let proxy: ObjectIdentifier
        let hierarchy: [AncestorStamp]
        let inputTarget: UInt64?
        let visibility: UInt64?
        let viewport: GameViewport?
        let viewportRect: CGRect?
        let camera: ObjectIdentifier?
        let cameraActivation: UInt64?
        let collectionTarget: EntityCollectionNavigationTarget?
    }
    private var nativeRequests = TVFocusRequestQueue<NativeFocusRequest>()
    private var requestedKey: EntityFocusSession.Key? { nativeRequests.request?.key }
    private enum ScrollFocusTarget: Equatable {
        case entity(EntityFocusSession.Key)
        case collection(EntityCollectionNavigationTarget)
    }
    private struct ScrollFocusRequest: Equatable {
        let source: NativeFocusRequest
        let destination: ScrollFocusTarget
        let direction: EntityFocusDirection
        let controllerRevision: UInt64
    }
    private var pendingScrollFocus: ScrollFocusRequest?
    private var scrollFocusDestination: EntityFocusSession.Key?
    private var revealingScrollFocus = false
    private var revealingCollectionFocus: EntityCollectionNavigationTarget?
    private var scrollFocusSource: EntityFocusSession.Key?
    private var controllerID: ObjectIdentifier?
    private var controllerEnabled = false
    private struct GuideSpec: Equatable {
        let direction: TVFocusPolicy.Direction
        let source: EntityFocusSession.Key
        let destination: EntityFocusSession.Key
        let frame: CGRect
    }
    private var guideSpecs: [GuideSpec] = []
    private var guides: [UIFocusGuide] = []
    private var guideConstraints: [NSLayoutConstraint] = []

    // Keep ownership while UIKit retains a proxy, even if its logical stamp expires.
    var ownsNativeFocus: Bool { proxies.values.contains { $0.isFocused } }
    var hasTargets: Bool { !proxies.isEmpty }

    init(view: GameSKView, host: GameHost) {
        self.view = view
        session = host.entityFocus
        movementObservation = TVFocusMovementObservation { [weak self] note in
            let context = note.userInfo?[UIFocusSystem.focusUpdateContextUserInfoKey] as? UIFocusUpdateContext
            MainActor.assumeIsolated {
                guard let context else { return }
                self?.focusMovementFailed(context)
            }
        }
        session.didChange = { [weak self, weak host] in
            if let self { for proxy in proxies.values { proxy.updateIndicator() } }
            host?.nativeInputSession?.refresh()
        }
        subscriptions = [
            host.world.subscribe(to: RenderingEvents.DidUpdate.self) { [weak self] _ in self?.synchronize() },
            host.world.subscribe(to: WorldEvents.SimulationDidChange.self) { [weak self] _ in self?.synchronize() },
            host.world.subscribe(to: WorldEvents.DidChangeEntityActivation.self) { [weak self] _ in self?.synchronize() },
            host.world.subscribe(to: VisibilityEvents.DidChange.self) { [weak self] _ in self?.synchronize() },
            host.world.subscribe(to: WorldEvents.WillRemoveEntity.self) { [weak self] event in
                guard let self else { return }
                // Removal is announced before the index/node disappears.
                let removed = proxies.keys.filter { $0.entityID == event.entity.id }
                if !removed.isEmpty { removeGuides() }
                for key in removed {
                    let proxy = proxies.removeValue(forKey: key)
                    proxy?.cancelPresses(); proxy?.removeFromSuperview()
                    if requestedKey == key { nativeRequests.invalidate() }
                    if session.focusedKey == key { session.cancel() }
                }
                self.view?.focusContainer?.setNeedsFocusUpdate()
            }
        ]
    }

    /// GameSKView should return these ahead of its superclass preferences.
    var preferredFocusEnvironments: [UIFocusEnvironment] {
        guard !stopped, let view, view.window != nil, view.isNativeSurfaceVisible,
              session.acceptsInput, let controller = view.host?.focusNavigation, controller.isEnabled,
              let key = requestedKey ?? session.focusedKey
                ?? controller.navigationDestination(from: nil, direction: .next),
              let proxy = proxies[key], proxy.canBecomeFocused else { return [] }
        return [proxy]
    }

    /// Veto disallowed proxy acquisition and native escape from an active modal.
    /// Inactive/unavailable surfaces must always allow UIKit to release focus.
    func shouldUpdateFocus(in context: UIFocusUpdateContext) -> Bool {
        tvFocusProbe.notice("SHOULD heading:\(context.focusHeading.rawValue) previous:\((context.previouslyFocusedView as? EntityFocusProxy)?.key.entityID ?? 0) next:\((context.nextFocusedView as? EntityFocusProxy)?.key.entityID ?? 0) applying:\(self.applyingNativeFocus) time:\(ProcessInfo.processInfo.systemUptime)")
        guard !stopped, let view, view.window != nil, view.isNativeSurfaceVisible,
              session.acceptsInput, let controller = view.host?.focusNavigation, controller.isEnabled else { return true }
        // UIKit resolves Remote directions before delivering responder presses.
        // Hold this movement while a clipped destination is revealed, then ask
        // UIKit to acquire its newly visible proxy on the next main-queue turn.
        if !applyingNativeFocus, let source = context.previouslyFocusedView as? EntityFocusProxy,
           proxies[source.key] === source, let direction = navigationDirection(context.focusHeading),
           queueScrollFocus(from: source, direction: direction, controller: controller) { return false }
        if let next = context.nextFocusedView as? EntityFocusProxy, proxies[next.key] === next {
            return next.canBecomeFocused && controller.permitsNativeFocus(next.key)
        }
        return !controller.trapsNativeFocus || !proxies.values.contains(where: { $0.canBecomeFocused })
    }

    /// No candidate means UIKit emits failure instead of asking shouldUpdateFocus.
    /// Notifications are global, so only this surface's still-focused proxy may act.
    private func focusMovementFailed(_ context: UIFocusUpdateContext) {
        guard !stopped, !applyingNativeFocus, let view, view.window != nil, view.isNativeSurfaceVisible,
              session.acceptsInput, let controller = view.host?.focusNavigation, controller.isEnabled,
              let source = context.previouslyFocusedView as? EntityFocusProxy,
              proxies[source.key] === source, let direction = navigationDirection(context.focusHeading) else { return }
        _ = queueScrollFocus(from: source, direction: direction, controller: controller)
    }

    private func navigationDirection(_ heading: UIFocusHeading) -> EntityFocusDirection? {
        switch heading {
        case .up: return .up
        case .down: return .down
        case .left: return .left
        case .right: return .right
        default: return nil
        }
    }

    private func queueScrollFocus(from source: EntityFocusProxy, direction: EntityFocusDirection,
                                  controller: EntityFocusController) -> Bool {
        guard source.isFocused, source.canBecomeFocused else { return false }
        let destination: ScrollFocusTarget
        if let target = controller.collectionNavigationTarget(from: source.key, direction: direction) {
            guard controller.permitsCollectionFocus(target, inViewport: source.key.viewportID) else { return false }
            // Pure queries return nil for unseen cells; do not let UIKit wrap the
            // currently realized subset while a logical neighbor exists.
            if let key = controller.navigationDestination(from: source.key, direction: direction),
               proxies[key]?.canBecomeFocused == true { return false }
            guard target.canReveal else { return false }
            destination = .collection(target)
        } else {
            guard let key = controller.navigationDestination(from: source.key, direction: direction),
                  key != source.key, proxies[key]?.canBecomeFocused != true,
                  let entity = view?.host?.world.entity(withID: key.entityID) else { return false }
            var ancestor = entity.parent
            var canReveal = false
            while let item = ancestor {
                if let scroll = item.components[ScrollContainerComponent.self], scroll.isEnabled,
                   scroll.scrollsToFocusedEntity, !scroll.axes.isEmpty { canReveal = true }
                ancestor = item.parent
            }
            guard canReveal else { return false }
            destination = .entity(key)
        }
        // Ordinary visible moves belong to UIKit. Capture a source snapshot
        // only after deciding that a deferred reveal is actually required.
        guard let stamp = nativeRequest(for: source.key) else { return false }
        let request = ScrollFocusRequest(source: stamp, destination: destination, direction: direction,
                                         controllerRevision: controller.nativeFocusRequestRevision)
        guard pendingScrollFocus != request else { return true }
        pendingScrollFocus = request
        DispatchQueue.main.async { @MainActor [weak self, weak controller] in
            guard let self, pendingScrollFocus == request else { return }
            pendingScrollFocus = nil
            guard let controller, view?.host?.focusNavigation === controller,
                  controller.nativeFocusRequestRevision == request.controllerRevision,
                  nativeRequest(for: request.source.key) == request.source,
                  proxies[request.source.key]?.isFocused == true else { return }
            switch request.destination {
            case .entity(let key):
                guard controller.collectionNavigationTarget(from: request.source.key, direction: request.direction) == nil,
                      controller.navigationDestination(from: request.source.key, direction: request.direction) == key else { return }
                scrollFocusDestination = key
            case .collection(let target):
                guard target.isCurrent,
                      controller.collectionNavigationTarget(from: request.source.key, direction: request.direction) == target,
                      controller.permitsCollectionFocus(target, inViewport: request.source.key.viewportID) else { return }
            }
            switch request.destination {
            case .entity(let key):
                revealingScrollFocus = true
                _ = controller.requestNavigationFocus(key)
                revealingScrollFocus = false
                if !hasPendingFocus(key) { scrollFocusDestination = nil }
            case .collection(let target):
                _ = try? controller.requestCollectionNavigationFocus(target, inViewport: request.source.key.viewportID)
            }
        }
        return true
    }

    /// The shared selection path also calls this for explicit-ID and controller
    /// moves. Only a live, scoped ticket may bridge removal of the old proxy.
    func beginCollectionFocusReveal(_ target: EntityCollectionNavigationTarget, inViewport viewport: String) -> Bool {
        guard !stopped, !revealingScrollFocus, target.canReveal, let view, view.window != nil, view.isNativeSurfaceVisible,
              let controller = view.host?.focusNavigation,
              controller.permitsCollectionFocus(target, inViewport: viewport), let container = target.container else { return false }
        revealingScrollFocus = true
        revealingCollectionFocus = target
        // This key records intent only; it never creates an activation proxy.
        scrollFocusSource = session.focusedKey ?? .init(entityID: container.id, viewportID: viewport)
        scrollFocusDestination = nil
        return true
    }

    func endCollectionFocusReveal(_ target: EntityCollectionNavigationTarget) {
        // Cancellation from Menu/external focus must not be overwritten by the
        // selection's eventual unwind or by a newer request from a callback.
        guard revealingCollectionFocus == target else { return }
        if let request = nativeRequests.request, request.collectionTarget == target {
            scrollFocusDestination = request.key
        }
        revealingScrollFocus = false
        revealingCollectionFocus = nil
        scrollFocusSource = nil
    }

    /// Requests are coalesced onto the next main-queue turn. The validated queue
    /// keeps intent until UIKit confirms focus or input/lifecycle policy cancels it.
    @discardableResult
    func requestFocus(_ key: EntityFocusSession.Key, collectionTarget: EntityCollectionNavigationTarget? = nil) -> Bool {
        guard !stopped, !requestingFocus, let view, view.window != nil, view.isNativeSurfaceVisible,
              session.acceptsInput, let controller = view.host?.focusNavigation, controller.isEnabled else { return false }
        requestingFocus = true
        // A newer explicit request supersedes a not-yet-applied scroll movement.
        pendingScrollFocus = nil
        defer { requestingFocus = false }
        // Explicit requests need their proxy before capturing its identity. The
        // actual UIKit focus update remains queued outside presentation work.
        synchronize(allowDuringRendering: true)
        let request = nativeRequest(for: key, collectionTarget: collectionTarget)
        guard let request, let proxy = proxies[key] else { return false }
        if proxy.isFocused {
            nativeRequests.invalidate()
            // An already-focused proxy may not get another UIKit callback.
            session.focus(key)
            controller.nativeFocusDidChange()
            return proxy.isFocused && session.isCurrentFocus(key)
        }
        let schedule = nativeRequests.enqueue(request)
        if schedule { scheduleNativeFocus() }
        return false
    }

    private func nativeRequest(for key: EntityFocusSession.Key, collectionTarget: EntityCollectionNavigationTarget? = nil) -> NativeFocusRequest? {
        guard !stopped, let view, let host = view.host, host.nativeView === view,
              view.entityFocus === self, let window = view.window, let surface = view.focusContainer,
              surface.gameView === view, surface.window === window, view.isNativeSurfaceVisible,
              session.acceptsInput, let controller = host.focusNavigation, controller.isEnabled,
              controller.host === host, controller.permitsNativeFocus(key),
              let proxy = proxies[key], proxy.superview === surface, proxy.window === window, proxy.canBecomeFocused,
              let entity = host.world.entity(withID: key.entityID) else { return nil }
        if let collectionTarget {
            guard collectionTarget.isCurrent, controller.permitsCollectionFocus(collectionTarget, inViewport: key.viewportID) else { return nil }
        }
        var hierarchy: [AncestorStamp] = []
        var ancestor: Entity? = entity
        while let item = ancestor {
            hierarchy.append(.init(instance: ObjectIdentifier(item), activation: item.activationRevision,
                                   group: host.renderer.focusGroupRevision(of: item)))
            ancestor = item.parent
        }
        let viewport = host.renderer.resolvedViewports.first { $0.id == key.viewportID }
        let camera = viewport?.camera.flatMap { host.world.entity(withID: $0) } ?? host.renderer.activeCamera
        return NativeFocusRequest(key: key, view: ObjectIdentifier(view), surface: ObjectIdentifier(surface),
                                  window: ObjectIdentifier(window), host: ObjectIdentifier(host),
                                  controller: ObjectIdentifier(controller), proxy: ObjectIdentifier(proxy),
                                  hierarchy: hierarchy, inputTarget: host.renderer.inputTargetRevision(of: entity),
                                  visibility: host.renderer.visibilityRevision(of: entity, inViewport: key.viewportID),
                                  viewport: viewport, viewportRect: host.renderer.viewportRect(id: key.viewportID),
                                  camera: camera.map(ObjectIdentifier.init), cameraActivation: camera?.activationRevision,
                                  collectionTarget: collectionTarget)
    }

    private func scheduleNativeFocus() {
        DispatchQueue.main.async { @MainActor [weak self] in self?.applyPendingNativeFocus() }
    }

    /// Invalidation also clears requestedKey, which is derived from this queue.
    func cancelPendingFocus() {
        pendingScrollFocus = nil
        scrollFocusDestination = nil
        revealingCollectionFocus = nil
        scrollFocusSource = nil
        revealingScrollFocus = false
        nativeRequests.invalidate()
        view?.host?.focusNavigation?.invalidateNativeFocusRequests()
    }

    func hasPendingFocus(_ key: EntityFocusSession.Key) -> Bool { nativeRequests.request?.key == key }

    private func applyPendingNativeFocus() {
        let revision = nativeRequests.revision
        var retry = false
        var awaitingConfirmation = false
        var confirmedController: EntityFocusController?
        applyingNativeFocus = true
        defer {
            applyingNativeFocus = false
            if nativeRequests.finish(revision, retry: retry, awaitingConfirmation: awaitingConfirmation) { scheduleNativeFocus() }
            // Refresh observable controller state after native confirmation.
            confirmedController?.refresh()
        }
        guard let request = nativeRequests.request, let view, let host = view.host else { return }
        guard !host.renderer.isUpdatingPresentation else { retry = true; return }
        synchronize()
        guard !host.renderer.isUpdatingPresentation else { retry = true; return }
        let latest = nativeRequest(for: request.key, collectionTarget: request.collectionTarget)
        guard nativeRequests.isCurrent(revision), latest == request,
              let proxy = proxies[request.key], let controller = host.focusNavigation else { return }
        guard let window = view.window, let surface = view.focusContainer,
              let system = UIFocusSystem.focusSystem(for: window) else { return }
        let focusedView = system.focusedItem as? UIView
        let ownsFocus = focusedView.map { $0 === surface || $0.isDescendant(of: surface) } == true
        // SwiftUI only needs to prepare its enclosing scope when focus enters
        // from outside the game. Internal moves must not reset that outer scope.
        if !ownsFocus {
            if request.collectionTarget != nil {
                if nativeRequests.beginScopeReset(revision) {
                    controller.requestKeyboardFocus?()
                    retry = true
                    return
                }
            } else { controller.requestKeyboardFocus?() }
        }
        guard !host.renderer.isUpdatingPresentation else { retry = true; return }
        guard nativeRequests.isCurrent(revision), nativeRequest(for: request.key, collectionTarget: request.collectionTarget) == request,
              view.window === window else { return }
        // Run outside the renderer's presentation stack. Starting at the game
        // surface preserves its explicit preferred proxy; starting at the window
        // can instead choose an unrelated SwiftUI control.
        if ownsFocus { system.requestFocusUpdate(to: surface) }
        else { system.requestFocusUpdate(to: window) }
        system.updateFocusIfNeeded()
        guard nativeRequests.isCurrent(revision), nativeRequest(for: request.key, collectionTarget: request.collectionTarget) == request else { return }
        guard proxy.isFocused else { awaitingConfirmation = true; return }
        session.focus(request.key)
        controller.nativeFocusDidChange()
        if session.isCurrentFocus(request.key) { confirmedController = controller }
    }

    func synchronize(allowDuringRendering: Bool = false) {
        guard !stopped, !synchronizing, let view, let host = view.host, let surface = view.focusContainer else { return }
        // Rendering events may arrive from SKView's synchronous layout render.
        // Routine proxy updates must not enqueue more UIKit layout on that stack.
        if host.renderer.isUpdatingPresentation && !allowDuringRendering {
            if !synchronizationScheduled {
                synchronizationScheduled = true
                DispatchQueue.main.async { @MainActor [weak self] in
                    guard let self else { return }
                    synchronizationScheduled = false
                    synchronize()
                }
            }
            return
        }
        synchronizing = true
        defer { synchronizing = false }
        let attached = host.focusNavigation
        // Save the outgoing scope before filtering can clear its logical focus.
        // Regression: Item 4 -> modal -> Menu must restore Item 4, not the default.
        attached?.refresh()
        guard !stopped else { return }
        let activeController = attached?.isEnabled == true ? attached : nil
        let nextControllerID = attached.map(ObjectIdentifier.init)
        if controllerID != nextControllerID || controllerEnabled != (attached?.isEnabled == true) {
            removeGuides()
            nativeRequests.invalidate()
            for proxy in proxies.values { proxy.cancelPresses() }
            controllerID = nextControllerID
            controllerEnabled = attached?.isEnabled == true
        }
        let available = view.window != nil && view.isNativeSurfaceVisible && session.acceptsInput
        let all = available ? host.renderer.inputFocusRegions() : []
        let regions = attached.map { $0.allowedRegions(all) } ?? all
        session.update(regions)
        let semanticRegions = host.renderer.accessibilityRegions()
        let keys = Set(regions.map { EntityFocusSession.Key(entityID: $0.entity.id, viewportID: $0.viewportID) })
        var changed = false
        for key in Array(proxies.keys) where !keys.contains(key) {
            // Keep UIKit's current focus ancestry until a validated reveal can
            // transfer it. Removing the source first leaves focusedItem nil, so
            // even a window-level focus-update request can be ignored. This
            // proxy is already ineligible in the session and cannot activate.
            if available, let proxy = proxies[key], proxy.isFocused, preservesScrollFocusSource {
                proxy.cancelPresses()
                proxy.isAccessibilityElement = false
                proxy.updateIndicator()
                continue
            }
            removeGuides()
            let proxy = proxies.removeValue(forKey: key)
            proxy?.cancelPresses(); proxy?.removeFromSuperview()
            changed = true
        }
        for region in regions {
            let key = EntityFocusSession.Key(entityID: region.entity.id, viewportID: region.viewportID)
            let proxy: EntityFocusProxy
            if let existing = proxies[key] { proxy = existing }
            else {
                proxy = EntityFocusProxy(key: key, session: session)
                proxies[key] = proxy; surface.addSubview(proxy); changed = true
            }
            proxy.navigation = attached
            // Reassigning unchanged native properties can invalidate layout and
            // focus while SpriteKit is publishing its rendering callback.
            if proxy.frame != region.frame { proxy.frame = region.frame }
            let label = region.entity.name.isEmpty ? "Game item" : region.entity.name
            if proxy.accessibilityLabel != label { proxy.accessibilityLabel = label }
            // Explicit semantics are presented by the shared accessibility overlay.
            var ancestor: Entity? = region.entity
            var semanticOwner: Entity?
            var hidden = false
            while let item = ancestor {
                if let semantics = item.components[AccessibilityComponent.self] {
                    hidden = hidden || semantics.isHidden
                    if semanticOwner == nil { semanticOwner = item }
                }
                ancestor = item.parent
            }
            let replaced = semanticRegions.contains {
                $0.entity === semanticOwner && $0.viewportID == region.viewportID
            }
            let accessible = !hidden && !replaced
            if proxy.isAccessibilityElement != accessible { proxy.isAccessibilityElement = accessible }
            let enabled = session.isEligible(key) && (attached?.isEnabled ?? true)
                && (activeController?.permitsNativeFocus(key) ?? true)
            if proxy.isEnabled != enabled { proxy.isEnabled = enabled }
            if !proxy.isEnabled { proxy.cancelPresses() }
            proxy.updateIndicator()
        }
        if let requestedKey, !keys.contains(requestedKey) { nativeRequests.invalidate() }
        if changed { surface.setNeedsFocusUpdate() }
        // Retry pending native restoration now that its proxies exist.
        attached?.refresh()
        guard !stopped else { return }
        updateGuides()
    }

    /// Only an in-flight, revision-checked reveal may retain the clipped native
    /// source. Confirmation, external focus, cancellation, or invalid policy
    /// makes the next synchronization remove it normally.
    private var preservesScrollFocusSource: Bool {
        guard let controller = view?.host?.focusNavigation else { return false }
        if revealingScrollFocus, let target = revealingCollectionFocus, let source = scrollFocusSource,
           controller.permitsCollectionFocus(target, inViewport: source.viewportID) { return true }
        guard let key = scrollFocusDestination, controller.permitsNativeFocus(key) else { return false }
        return revealingScrollFocus || (nativeRequests.request.map {
            $0.key == key && nativeRequest(for: key, collectionTarget: $0.collectionTarget) == $0
        } ?? false)
    }

    func didUpdateFocus(_ context: UIFocusUpdateContext) {
        tvFocusProbe.notice("DID heading:\(context.focusHeading.rawValue) previous:\((context.previouslyFocusedView as? EntityFocusProxy)?.key.entityID ?? 0) next:\((context.nextFocusedView as? EntityFocusProxy)?.key.entityID ?? 0) time:\(ProcessInfo.processInfo.systemUptime)")
        guard !stopped else { return }
        let next = (context.nextFocusedView as? EntityFocusProxy).flatMap { proxies[$0.key] === $0 ? $0 : nil }
        // Scrolling can temporarily remove the old native focus item before the
        // revealed proxy acquires focus. Preserve only this validated handoff;
        // an actual external item, Menu, detachment, or changed policy still wins.
        let preservesScrollHandoff = context.nextFocusedItem == nil && preservesScrollFocusSource
        // Distinguish a nil transition from an external native item, whose key is
        // also nil in this adapter. External focus always cancels reveal intent.
        let externalHandoff = context.nextFocusedItem != nil && next == nil
        if externalHandoff || TVFocusPolicy.shouldCancelPendingFocus(pending: requestedKey ?? scrollFocusDestination ?? scrollFocusSource, next: next?.key,
                                                  applying: applyingNativeFocus, preservingScrollHandoff: preservesScrollHandoff) {
            cancelPendingFocus()
        }
        session.focus(next.flatMap { $0.canBecomeFocused ? $0.key : nil })
        view?.host?.focusNavigation?.nativeFocusDidChange()
        view?.host?.nativeInputSession?.refresh()
        updateGuides()
        // A SwiftUI scope reset may confirm on a later update cycle. Preserve
        // revisions during synchronous application; retire delayed confirmation.
        if !applyingNativeFocus, let next, let request = nativeRequests.request,
           request.key == next.key, nativeRequest(for: next.key, collectionTarget: request.collectionTarget) == request,
           session.isCurrentFocus(next.key) {
            cancelPendingFocus()
            view?.host?.focusNavigation?.refresh()
        }
    }

    private func updateGuides() {
        guard let view, let surface = view.focusContainer, view.window != nil, view.isNativeSurfaceVisible, session.acceptsInput,
              let controller = view.host?.focusNavigation, controller.isEnabled,
              let source = proxies.values.first(where: { $0.isFocused && $0.canBecomeFocused }) else {
            removeGuides(); return
        }
        let candidates = proxies.values.filter { $0.canBecomeFocused }.map(\.frame)
        let specs = TVFocusPolicy.Direction.allCases.compactMap { direction -> GuideSpec? in
            let key: EntityFocusSession.Key?
            switch direction {
            case .up: key = controller.navigationDestination(from: source.key, direction: .up)
            case .down: key = controller.navigationDestination(from: source.key, direction: .down)
            case .left: key = controller.navigationDestination(from: source.key, direction: .left)
            case .right: key = controller.navigationDestination(from: source.key, direction: .right)
            }
            guard let key, key != source.key, let destination = proxies[key], destination.canBecomeFocused,
                  let frame = TVFocusPolicy.guideFrame(from: source.frame, to: destination.frame,
                                                       direction: direction, candidates: candidates, bounds: view.bounds) else { return nil }
            return GuideSpec(direction: direction, source: source.key, destination: key, frame: frame)
        }
        guard specs != guideSpecs else { return }
        removeGuides()
        guideSpecs = specs
        for spec in specs {
            guard let destination = proxies[spec.destination] else { continue }
            let guide = UIFocusGuide()
            surface.addLayoutGuide(guide)
            guide.preferredFocusEnvironments = [destination]
            guide.isEnabled = true
            let constraints = [
                guide.leadingAnchor.constraint(equalTo: surface.leadingAnchor, constant: spec.frame.minX - view.bounds.minX),
                guide.topAnchor.constraint(equalTo: surface.topAnchor, constant: spec.frame.minY - view.bounds.minY),
                guide.widthAnchor.constraint(equalToConstant: spec.frame.width),
                guide.heightAnchor.constraint(equalToConstant: spec.frame.height)
            ]
            NSLayoutConstraint.activate(constraints)
            guides.append(guide)
            guideConstraints.append(contentsOf: constraints)
        }
    }

    private func removeGuides() {
        for guide in guides { guide.isEnabled = false; guide.preferredFocusEnvironments = [] }
        NSLayoutConstraint.deactivate(guideConstraints)
        for guide in guides { guide.owningView?.removeLayoutGuide(guide) }
        guides.removeAll(); guideConstraints.removeAll(); guideSpecs.removeAll()
    }

    func cancel() {
        cancelPendingFocus()
        for proxy in proxies.values { proxy.cancelPresses() }
        session.cancelActivation()
        removeGuides()
        synchronize()
    }

    func stop() {
        stopped = true
        subscriptions.removeAll()
        movementObservation = nil
        cancelPendingFocus()
        removeGuides()
        session.didChange = nil
        session.cancel()
        for proxy in proxies.values { proxy.cancelPresses(); proxy.removeFromSuperview() }
        proxies.removeAll()
        controllerID = nil; controllerEnabled = false
        session.update([])
        view?.host?.focusNavigation?.nativeFocusDidChange()
    }
}

@MainActor
private final class EntityFocusProxy: UIControl {
    let key: EntityFocusSession.Key
    private weak var session: EntityFocusSession?
    weak var navigation: EntityFocusController?
    private var selectPress = TVFocusSelectPress()
    private var menuPress = TVFocusMenuPress()
    private let indicatorLayer = CAShapeLayer()

    init(key: EntityFocusSession.Key, session: EntityFocusSession) {
        self.key = key; self.session = session
        super.init(frame: .zero)
        backgroundColor = .clear
        layer.cornerRadius = 10
        indicatorLayer.fillColor = UIColor.clear.cgColor
        layer.addSublayer(indicatorLayer)
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityIdentifier = "spriteui-focus-\(key.entityID)-\(key.viewportID)"
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var canBecomeFocused: Bool {
        isEnabled && session?.isEligible(key) == true && (navigation?.permitsNativeFocus(key) ?? true)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        updateIndicator()
    }
    func updateIndicator() {
        // Preserve the legacy four-point white ring when no controller is attached.
        if let navigation {
            if layer.borderWidth != 0 { layer.borderWidth = 0 }
            guard let style = navigation.indicator, navigation.isEnabled, isFocused,
                  session?.focusedKey == key else {
                if !indicatorLayer.isHidden { indicatorLayer.isHidden = true }
                return
            }
            let padding = style.padding.isFinite ? max(0, style.padding) : 0
            let lineWidth = style.lineWidth.isFinite ? max(0, style.lineWidth) : 0
            let cornerRadius = style.cornerRadius.isFinite ? max(0, style.cornerRadius) : 0
            if indicatorLayer.isHidden { indicatorLayer.isHidden = false }
            let color = UIColor(style.color).cgColor
            if indicatorLayer.strokeColor != color { indicatorLayer.strokeColor = color }
            if indicatorLayer.lineWidth != lineWidth { indicatorLayer.lineWidth = lineWidth }
            let path = UIBezierPath(roundedRect: bounds.insetBy(dx: -padding, dy: -padding),
                                    cornerRadius: cornerRadius).cgPath
            if indicatorLayer.path != path { indicatorLayer.path = path }
        } else {
            if !indicatorLayer.isHidden { indicatorLayer.isHidden = true }
            let width: CGFloat = isFocused ? 4 : 0
            if layer.borderWidth != width { layer.borderWidth = width }
            let color = UIColor.white.cgColor
            if layer.borderColor != color { layer.borderColor = color }
        }
    }
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if !isFocused { cancelPresses() }
        coordinator.addCoordinatedAnimations { self.updateIndicator() }
    }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses { tvFocusProbe.notice("BEGIN key:\(self.key.entityID) type:\(press.type.rawValue) physical:\(press.timestamp) now:\(ProcessInfo.processInfo.systemUptime)") }
        let select = presses.filter { $0.type == .select }
        let menu = presses.filter { $0.type == .menu }
        var consumedMenu = false
        if !menu.isEmpty {
            cancelSelection()
            let eligible = navigation?.isEnabled == true && isFocused && canBecomeFocused
            if eligible {
                navigation?.host?.nativeView?.entityFocus?.cancelPendingFocus()
                session?.focus(key)
            }
            consumedMenu = menuPress.begin(canHandle: eligible && session?.isCurrentFocus(key) == true)
        }
        if !select.isEmpty {
            let eligible = menu.isEmpty && !menuPress.blocksSelection && isFocused && canBecomeFocused
            if eligible && !selectPress.isHeld { session?.focus(key) }
            if selectPress.begin(isEligible: eligible && session?.isCurrentFocus(key) == true) {
                session?.beginActivation(key)
            }
        }
        let other = presses.subtracting(select).subtracting(consumedMenu ? menu : [])
        if !other.isEmpty { super.pressesBegan(other, with: event) }
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses { tvFocusProbe.notice("END key:\(self.key.entityID) type:\(press.type.rawValue) physical:\(press.timestamp) now:\(ProcessInfo.processInfo.systemUptime)") }
        let select = presses.filter { $0.type == .select }
        let menu = presses.filter { $0.type == .menu }
        let menuHasPriority = !menu.isEmpty || menuPress.blocksSelection
        if menuHasPriority { cancelSelection() }
        var consumedMenu = false
        var shouldCancel = false
        if !menu.isEmpty {
            let result = menuPress.end(isEligible: navigation?.isEnabled == true && isFocused
                                       && canBecomeFocused && session?.isCurrentFocus(key) == true)
            consumedMenu = result.consumed
            shouldCancel = result.shouldCancel
        }
        if !select.isEmpty, selectPress.end(menuHasPriority: menuHasPriority) {
            _ = session?.endActivation(key)
        }
        if shouldCancel { _ = navigation?.cancel() }
        let other = presses.subtracting(select).subtracting(consumedMenu ? menu : [])
        if !other.isEmpty { super.pressesEnded(other, with: event) }
    }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for press in presses { tvFocusProbe.notice("CANCEL key:\(self.key.entityID) type:\(press.type.rawValue) physical:\(press.timestamp) now:\(ProcessInfo.processInfo.systemUptime)") }
        let select = presses.filter { $0.type == .select }
        if !select.isEmpty {
            cancelSelection()
            _ = selectPress.end(menuHasPriority: true)
        }
        let menu = presses.filter { $0.type == .menu }
        let consumedMenu = !menu.isEmpty && menuPress.end(isEligible: false).consumed
        let other = (navigation == nil ? presses : presses.subtracting(select)).subtracting(consumedMenu ? menu : [])
        if !other.isEmpty { super.pressesCancelled(other, with: event) }
    }
    private func cancelSelection() { selectPress.cancel(); session?.cancelActivation(for: key) }
    func cancelPresses() { cancelSelection(); menuPress.cancel() }
    override func accessibilityActivate() -> Bool {
        guard isFocused, canBecomeFocused else { return false }
        session?.beginActivation(key)
        return session?.endActivation(key) == true
    }
}
#endif
