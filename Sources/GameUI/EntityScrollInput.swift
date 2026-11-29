@_spi(Backend) import ECSCore
import Foundation
@_spi(Backend) import SpriteBackend
#if !os(watchOS)
import SpriteKit
#endif
#if canImport(UIKit) && !os(tvOS) && !os(watchOS)
import UIKit
#endif

/// Routes native scrolling without installing controller handlers or advancing simulation.
@MainActor
final class EntityScrollInput: NSObject {
    /// A renderer-independent seam shared by touch, watch drags and wheel input.
    struct Route {
        let entity: Entity
        let viewportID: String?
        let isValid: @MainActor (CGPoint) -> Bool
        let scroll: @MainActor (SIMD2<Float>, CGPoint) -> Bool
        let claim: @MainActor () -> Void
    }

    private let routeAt: @MainActor (CGPoint) -> Route?
    private var route: Route?
    private var previous = CGPoint.zero
    private var origin = CGPoint.zero
    private var claimed = false
    private var revision: UInt64 = 0
    private var isDelivering = false
    private var subscriptions: [EventSubscription] = []
#if !os(watchOS)
    private weak var view: GameSKView?
#endif
#if canImport(UIKit) && !os(tvOS) && !os(watchOS)
    private var pan: UIPanGestureRecognizer?
#endif

    init(routeAt: @escaping @MainActor (CGPoint) -> Route?) {
        self.routeAt = routeAt
        super.init()
    }

    convenience init(host: GameHost) {
        self.init { [weak host] point in host?.scrollInputRoute(at: point) }
        subscriptions = [
            host.world.subscribe(to: RenderingEvents.DidUpdate.self) { [weak self] _ in self?.refresh() },
            host.world.subscribe(to: WorldEvents.SimulationDidChange.self) { [weak self] _ in self?.refresh() },
            host.world.subscribe(to: WorldEvents.DidChangeEntityActivation.self) { [weak self] _ in self?.refresh() },
            host.world.subscribe(to: GameSurfaceEvents.DidChange.self) { [weak self] _ in self?.refresh() },
            host.world.subscribe(to: WorldEvents.WillRemoveEntity.self) { [weak self] event in
                guard let self, let entity = route?.entity else { return }
                if entity === event.entity || entity.isDescendant(of: event.entity) { cancel() }
            },
            host.world.subscribe(to: VisibilityEvents.DidChange.self) { [weak self, weak host] event in
                guard let self, let host, let route else { return }
                if event.excludes(route.entity, inViewport: route.viewportID, renderer: host.renderer) { cancel() }
                else { refresh() }
            },
            host.world.subscribe(to: ComponentEvents.DidAdd.self) { [weak self] _ in self?.refresh() },
            host.world.subscribe(to: ComponentEvents.WillRemove.self) { [weak self] event in
                guard let self, let entity = route?.entity else { return }
                // Removal is observable before storage changes. A replacement must
                // never resurrect a drag captured against the previous component.
                if entity === event.entity || entity.isDescendant(of: event.entity) { cancel() }
                else { refresh() }
            }
        ]
    }

    /// UIKit manipulation should yield only its translation channel at touch-down.
    /// This probe neither captures a route nor cancels an ordinary tap.
    func canBegin(at point: CGPoint) -> Bool {
        guard !isDelivering, Self.isFinite(point) else { return false }
        let stamp = revision
        guard let next = routeAt(point), next.isValid(point), revision == stamp else { return false }
        return true
    }

    /// Admission does not consume a tap. The first nonzero drag claims its contact.
    @discardableResult
    func begin(at point: CGPoint) -> Bool {
        guard !isDelivering else { return false }
        clear()
        guard Self.isFinite(point) else { return false }
        let stamp = revision
        isDelivering = true
        defer { isDelivering = false }
        guard let next = routeAt(point), next.isValid(point), revision == stamp else { return false }
        route = next; origin = point; previous = point
        return true
    }

    /// Positive offset reveals content to the right/below; content follows the finger.
    /// Once admitted, a drag stays owned even when the renderer clamps at an edge.
    @discardableResult
    func drag(to point: CGPoint) -> Bool {
        guard !isDelivering, let route else { return false }
        let stamp = revision
        isDelivering = true
        defer { isDelivering = false }
        guard Self.isFinite(point), route.isValid(origin), route.isValid(point), revision == stamp else {
            cancel(); return false
        }
        let delta = SIMD2<Float>(Float(previous.x - point.x), Float(previous.y - point.y))
        guard delta.x.isFinite, delta.y.isFinite else { cancel(); return false }
        previous = point
        guard delta != .zero else { return true }
        if !claimed { claimed = true; route.claim() }
        guard revision == stamp, route.isValid(origin), route.isValid(point), revision == stamp else { clear(); return false }
        // Use the initial pane's witness, even after the pointer crosses a pane edge.
        _ = route.scroll(delta, origin)
        guard revision == stamp, route.isValid(origin), route.isValid(point), revision == stamp else { clear(); return false }
        return true
    }

    func end() { clear() }

    func cancel() {
        clear()
#if canImport(UIKit) && !os(tvOS) && !os(watchOS)
        // Resetting recognition prevents a resumed stream from recapturing input.
        if let pan, pan.isEnabled { pan.isEnabled = false; pan.isEnabled = true }
#endif
    }

    private func clear() {
        revision &+= 1
        route = nil; claimed = false
    }

    private func refresh() {
        if let route, !route.isValid(origin) || !route.isValid(previous) { cancel() }
    }

    /// `delta` is already normalized to view-space offset directions by the caller.
    /// An unhandled wheel sample can continue through the native responder chain.
    @discardableResult
    func scrollWheel(delta: CGPoint, at point: CGPoint) -> Bool {
        guard !isDelivering, Self.isFinite(point), Self.isFinite(delta) else { return false }
        let vector = SIMD2<Float>(Float(delta.x), Float(delta.y))
        guard vector.x.isFinite, vector.y.isFinite, vector != .zero else { return false }
        let stamp = revision
        isDelivering = true
        defer { isDelivering = false }
        guard let route = routeAt(point), route.isValid(point), revision == stamp else { return false }
        let handled = route.scroll(vector, point)
        return handled
    }

    private static func isFinite(_ point: CGPoint) -> Bool { point.x.isFinite && point.y.isFinite }

#if !os(watchOS)
    func attach(to view: GameSKView) {
        guard self.view !== view else { return }
        detach()
        self.view = view
#if canImport(UIKit) && !os(tvOS)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.maximumNumberOfTouches = 1
        pan.delegate = self
        pan.cancelsTouchesInView = true
        pan.delaysTouchesBegan = false
        pan.delaysTouchesEnded = false
        self.pan = pan
        view.addGestureRecognizer(pan)
#endif
    }
#endif

    func detach() {
        cancel()
#if canImport(UIKit) && !os(tvOS) && !os(watchOS)
        if let pan { pan.view?.removeGestureRecognizer(pan) }
        pan = nil
#endif
#if !os(watchOS)
        view = nil
#endif
    }
}

#if canImport(UIKit) && !os(tvOS) && !os(watchOS)
extension EntityScrollInput: UIGestureRecognizerDelegate {
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard gestureRecognizer === pan, gestureRecognizer.numberOfTouches == 0,
              let view, view.window != nil, !view.isHidden, view.alpha > 0,
              touch.view === view || touch.view?.isDescendant(of: view) == true else { return false }
        return begin(at: touch.location(in: view))
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        let stamp = revision
        guard gestureRecognizer === pan, let route, route.isValid(origin), revision == stamp else { clear(); return false }
        return true
    }

    @objc private func handlePan(_ pan: UIPanGestureRecognizer) {
        guard let view else { cancel(); return }
        switch pan.state {
        case .began, .changed:
            if !drag(to: pan.location(in: view)) { cancel() }
        case .ended:
            _ = drag(to: pan.location(in: view)); end()
        case .cancelled, .failed: clear()
        default: break
        }
    }
}
#endif

@MainActor
private struct EntityScrollInputStamp: Equatable {
    struct Ancestor: Equatable {
        let instance: ObjectIdentifier
        let activation: UInt64
        let inputTarget: UInt64?
        let focusGroup: UInt64?
    }
    let ancestors: [Ancestor]
    let visibility: UInt64?
    let size: CGSize
    let frame: CGRect
    let surface: GameSurfaceGeometry
    let scrollPolicy: ScrollContainerComponent?
    let presentedBasis: [CGPoint?]
    let cameraBasis: [SIMD2<Float>?]

    init(entity: Entity, viewportID: String?, host: GameHost) {
        var chain: [Ancestor] = []
        var current: Entity? = entity
        while let item = current {
            chain.append(.init(instance: ObjectIdentifier(item), activation: item.activationRevision,
                               inputTarget: host.renderer.inputTargetRevision(of: item),
                               focusGroup: host.renderer.focusGroupRevision(of: item)))
            current = item.parent
        }
        ancestors = chain
        visibility = host.renderer.visibilityRevision(of: entity, inViewport: viewportID)
        size = host.renderer.size; frame = host.viewFrame; surface = host.surfaceState.geometry
        var policy = entity.components[ScrollContainerComponent.self]
        policy?.offset = .zero
        scrollPolicy = policy
        let pane = viewportID ?? "main"
        // The owner's node stays stationary when its own content offset changes.
        // Projecting a basis also catches native actions, ancestor transforms and
        // camera smoothing that do not change the model Transform component.
        presentedBasis = [SIMD2<Float>.zero, [1, 0], [0, 1]].map {
            host.renderer.viewPoint(from: $0, relativeTo: entity, inViewport: pane)
        }
        cameraBasis = [CGPoint.zero, CGPoint(x: 1, y: 0), CGPoint(x: 0, y: 1)].map {
            host.renderer.scenePoint(fromView: $0, inViewport: pane)
        }
    }
}

private extension GameHost {
    func acceptsScrollInput(at point: CGPoint) -> Bool {
        entityFocus.acceptsInput && !isCancellingInputs && world.root.isActive
            && !entityAccessibility.ownsInteraction
            && !attachmentStore.blocksInput(at: point) && !debugBlocksInput(at: point)
    }

    func scrollInputRoute(at point: CGPoint) -> EntityScrollInput.Route? {
        guard acceptsScrollInput(at: point), CGRect(origin: .zero, size: renderer.size).contains(point),
              let viewport = renderer.viewport(at: point),
              let entity = renderer.scrollContainer(atView: point),
              let policy = entity.components[ScrollContainerComponent.self], policy.isEnabled,
              !policy.axes.intersection(.both).isEmpty,
              focusNavigation?.permitsAccessibility(of: entity) != false else { return nil }
        let viewportID = usesScopedViewports ? viewport.id : nil
        let latch = InputViewportLatch(viewport: viewport, renderer: renderer)
        let stamp = EntityScrollInputStamp(entity: entity, viewportID: viewportID, host: self)
        return .init(entity: entity, viewportID: viewportID, isValid: { [weak self, weak entity] location in
            guard let self, let entity, acceptsScrollInput(at: point), acceptsScrollInput(at: location),
                  entity.world === world, world.entity(withID: entity.id) === entity, entity.isActive,
                  entity.components[ScrollContainerComponent.self]?.isEnabled == true,
                  focusNavigation?.permitsAccessibility(of: entity) != false,
                  latch.isValid(in: renderer), renderer.viewport(at: point)?.id == viewport.id,
                  renderer.isVisible(entity, inViewport: viewportID),
                  stamp == EntityScrollInputStamp(entity: entity, viewportID: viewportID, host: self) else { return false }
            return true
        }, scroll: { [weak self, weak entity] delta, anchor in
            guard let self, let entity else { return false }
            return renderer.scroll(entity, byViewDelta: delta, atView: anchor)
        }, claim: { [weak self] in
            guard let self else { return }
            // Cancel captured taps/targeted activations without globally cancelling
            // this scroll or replacing the game's device input handlers.
            for contact in inputContacts.values where contact.viewportID == viewportID
                && hypot(contact.start.x - point.x, contact.start.y - point.y) <= 22 {
                contact.cancelled = true
            }
            entityFocus.cancelActivation()
            focusNavigation?.input.cancel()
        })
    }
}
