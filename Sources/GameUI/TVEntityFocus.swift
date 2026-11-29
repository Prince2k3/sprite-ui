#if os(tvOS)
import ECSCore
@_spi(Backend) import SpriteBackend
import UIKit

/// Native focus items preserve UIKit navigation, repeat timing and control handoff.
@MainActor
final class TVEntityFocus {
    private weak var view: GameSKView?
    let session: EntityFocusSession
    private var proxies: [EntityFocusSession.Key: EntityFocusProxy] = [:]
    private var subscriptions: [EventSubscription] = []
    private var synchronizing = false
    private var stopped = false
    // UIKit can retain its focused view when a presentation stamp invalidates
    // a logical activation latch. Keep routing ownership until native handoff.
    var ownsNativeFocus: Bool { proxies.values.contains { $0.isFocused } }
    var hasTargets: Bool { !proxies.isEmpty }

    init(view: GameSKView, host: GameHost) {
        self.view = view
        session = host.entityFocus
        session.didChange = { [weak host] in host?.nativeInputSession?.refresh() }
        subscriptions = [
            host.world.subscribe(to: RenderingEvents.DidUpdate.self) { [weak self] _ in self?.synchronize() },
            host.world.subscribe(to: WorldEvents.SimulationDidChange.self) { [weak self] _ in self?.synchronize() },
            host.world.subscribe(to: WorldEvents.DidChangeEntityActivation.self) { [weak self] _ in self?.synchronize() },
            host.world.subscribe(to: VisibilityEvents.DidChange.self) { [weak self] _ in self?.synchronize() },
            host.world.subscribe(to: WorldEvents.WillRemoveEntity.self) { [weak self] event in
                guard let self else { return }
                // Removal is announced before the index/node disappears.
                for (key, proxy) in proxies where key.entityID == event.entity.id {
                    proxy.cancelSelection(); proxy.removeFromSuperview(); proxies[key] = nil
                    if session.focusedKey == key { session.cancel() }
                }
            }
        ]
    }

    func synchronize() {
        guard !stopped, !synchronizing, let view, let host = view.host else { return }
        synchronizing = true
        defer { synchronizing = false }
        let available = view.window != nil && view.isNativeSurfaceVisible && session.acceptsInput
        let regions = available ? host.renderer.inputFocusRegions() : []
        session.update(regions)
        let semanticRegions = host.renderer.accessibilityRegions()
        let keys = Set(regions.map { EntityFocusSession.Key(entityID: $0.entity.id, viewportID: $0.viewportID) })
        var changed = false
        for key in Array(proxies.keys) where !keys.contains(key) {
            proxies.removeValue(forKey: key)?.removeFromSuperview(); changed = true
        }
        for region in regions {
            let key = EntityFocusSession.Key(entityID: region.entity.id, viewportID: region.viewportID)
            let proxy: EntityFocusProxy
            if let existing = proxies[key] { proxy = existing }
            else {
                proxy = EntityFocusProxy(key: key, session: session)
                proxies[key] = proxy; view.addSubview(proxy); changed = true
            }
            proxy.frame = region.frame
            proxy.accessibilityLabel = region.entity.name.isEmpty ? "Game item" : region.entity.name
            // Explicit semantics are presented by the shared accessibility overlay.
            // Keep the native proxy for remote navigation without a duplicate AX item.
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
            proxy.isAccessibilityElement = !hidden && !replaced
            proxy.isEnabled = session.isEligible(key)
            if !proxy.isEnabled { proxy.cancelSelection() }
        }
        if changed { view.setNeedsFocusUpdate() }
    }

    func didUpdateFocus(_ context: UIFocusUpdateContext) {
        let next = context.nextFocusedView as? EntityFocusProxy
        session.focus(next.flatMap { proxies[$0.key] === $0 ? $0.key : nil })
        view?.host?.nativeInputSession?.refresh()
    }

    func cancel() {
        for proxy in proxies.values { proxy.cancelSelection() }
        session.cancelActivation()
        synchronize()
    }

    func stop() {
        stopped = true
        subscriptions.removeAll()
        session.didChange = nil
        session.cancel()
        for proxy in proxies.values { proxy.removeFromSuperview() }
        proxies.removeAll()
        session.update([])
    }
}

@MainActor
private final class EntityFocusProxy: UIControl {
    let key: EntityFocusSession.Key
    private weak var session: EntityFocusSession?
    private var selecting = false
    init(key: EntityFocusSession.Key, session: EntityFocusSession) {
        self.key = key; self.session = session
        super.init(frame: .zero)
        backgroundColor = .clear
        layer.cornerRadius = 10
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityIdentifier = "spriteui-focus-\(key.entityID)-\(key.viewportID)"
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override var canBecomeFocused: Bool { isEnabled && session?.isEligible(key) == true }
    override func didUpdateFocus(in context: UIFocusUpdateContext, with coordinator: UIFocusAnimationCoordinator) {
        super.didUpdateFocus(in: context, with: coordinator)
        if !isFocused { cancelSelection() }
        coordinator.addCoordinatedAnimations {
            self.layer.borderWidth = self.isFocused ? 4 : 0
            self.layer.borderColor = UIColor.white.cgColor
        }
    }
    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let select = presses.filter { $0.type == .select }
        if !select.isEmpty, !selecting, isFocused, canBecomeFocused {
            session?.focus(key)
            selecting = true; session?.beginActivation(key)
        }
        let other = presses.subtracting(select)
        if !other.isEmpty { super.pressesBegan(other, with: event) }
    }
    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let select = presses.filter { $0.type == .select }
        if !select.isEmpty, selecting {
            selecting = false
            _ = session?.endActivation(key)
        }
        let other = presses.subtracting(select)
        if !other.isEmpty { super.pressesEnded(other, with: event) }
    }
    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if presses.contains(where: { $0.type == .select }) { cancelSelection() }
        super.pressesCancelled(presses, with: event)
    }
    func cancelSelection() { selecting = false; session?.cancelActivation(for: key) }
    override func accessibilityActivate() -> Bool {
        guard isFocused, canBecomeFocused else { return false }
        session?.beginActivation(key)
        return session?.endActivation(key) == true
    }
}
#endif
