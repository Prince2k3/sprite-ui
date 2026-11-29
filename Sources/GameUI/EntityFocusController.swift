@_spi(Backend) import ECSCore
import Foundation
import Observation
@_spi(Backend) import SpriteBackend
import SwiftUI

/// An optional outline around the focused entity. Set the controller's indicator
/// to nil when drawing your own feedback from `InputEvents.FocusChanged`.
public struct EntityFocusIndicatorStyle: Equatable {
    public var color: Color
    public var lineWidth: CGFloat
    public var padding: CGFloat
    public var cornerRadius: CGFloat
    public init(color: Color = .accentColor, lineWidth: CGFloat = 3,
                padding: CGFloat = 4, cornerRadius: CGFloat = 8) {
        self.color = color; self.lineWidth = lineWidth
        self.padding = padding; self.cornerRadius = cornerRadius
    }
}

/// View-scoped navigation between input targets. Attach one controller to one
/// GameView with `.entityFocus(_:)`. Assistive focus remains independent.
@MainActor @Observable
public final class EntityFocusController {
    /// Suspending navigation cancels held activation without disabling pointer input.
    public var isEnabled: Bool = true {
        didSet { if oldValue != isEnabled { resetInput(); initialFocusPending = isEnabled; refresh() } }
    }
    /// Native TV outlines and the shared overlay use this style; nil hides the outline.
    public var indicator: EntityFocusIndicatorStyle?
    public private(set) var focusedEntity: Entity?
    public private(set) var focusedViewportID: String?
    private(set) var focusFrame: CGRect?
    @ObservationIgnored weak var host: GameHost?
    @ObservationIgnored lazy var input = EntityNavigationInput(controller: self)
    @ObservationIgnored private var subscriptions: [EventSubscription] = []
    @ObservationIgnored private var presentationActive = true
    @ObservationIgnored private var nativeFocused = false
    @ObservationIgnored var handlingNativeInput = false
    @ObservationIgnored private(set) var nativeFocusRequestRevision: UInt64 = 0
    @ObservationIgnored private var refreshing = false
    @ObservationIgnored private var revealingFocus = false
    @ObservationIgnored private var selectionRevision: UInt64 = 0
    @ObservationIgnored private var initialFocusPending = true
    @ObservationIgnored private var allRegions: [InputFocusRegion] = []
    @ObservationIgnored private var currentModal: Entity?
    @ObservationIgnored private var pendingRestoration: SavedFocus?
    @ObservationIgnored private var history: [(scope: ObjectIdentifier?, focus: SavedFocus?)] = []
    @ObservationIgnored private var removing: [Entity.ID: ObjectIdentifier] = [:]
    @ObservationIgnored var requestKeyboardFocus: (() -> Void)?

    private struct SavedFocus {
        weak var entity: Entity?
        let viewport: String
        let activation: UInt64
        let hierarchy: [ObjectIdentifier]
        let targetRevision: UInt64?
    }

    public init(indicator: EntityFocusIndicatorStyle? = .init()) { self.indicator = indicator }

    /// Reveals and requests an eligible target. Returns false when detached, blocked,
    /// or outside the current modal scope. Omit the viewport for the current pane.
    @discardableResult public func requestFocus(on entity: Entity, inViewport viewportID: String? = nil) -> Bool {
        refresh()
        guard canNavigate, let host else { return false }
        let candidates = allowedRegions(host.renderer.navigationFocusRegions()).filter { $0.entity === entity }
        let preferred = viewportID ?? focusedViewportID
        let region = candidates.first { $0.viewportID == preferred } ?? (viewportID == nil ? candidates.first : nil)
        guard let region else { return false }
        let result = select(key(for: region), requestingNativeFocus: true)
        if result != .rejected { initialFocusPending = false; pendingRestoration = nil }
        return result == .confirmed
    }

    /// Reveals a logical collection item before requesting its visible focus target.
    /// Model eligibility and current scope policy are checked before realization.
    @discardableResult public func requestFocus<ItemID: Hashable & Sendable>(
        in collection: EntityCollection<ItemID>, on itemID: ItemID, inViewport viewportID: String? = nil
    ) throws -> Bool {
        refresh()
        guard let target = collection.navigationTarget(for: itemID),
              let viewport = collectionViewport(for: target, preferred: viewportID ?? focusedViewportID,
                                                requiresPreferred: viewportID != nil) else { return false }
        let result = try selectCollectionTarget(target, inViewport: viewport)
        if result != .rejected { initialFocusPending = false; pendingRestoration = nil }
        return result == .confirmed
    }

    /// Selects a group's default item, or its first ordered item. Group IDs are
    /// scoped to this world; a duplicate visible ID is rejected rather than guessed.
    @discardableResult public func requestDefaultFocus(inGroup id: String? = nil, inViewport viewportID: String? = nil) -> Bool {
        refresh()
        guard canNavigate, let host else { return false }
        var candidates = allowedRegions(host.renderer.navigationFocusRegions())
        if let id {
            let groups = ([host.world.root] + Array(host.world.allEntities)).filter { entity in
                entity.components[FocusGroupComponent.self]?.id == id && entity.isActive && groupsAreEnabled(entity)
                    && !isRemoving(entity) && host.renderer.resolvedViewports.contains { viewport in
                        viewport.isInteractive && host.renderer.isVisible(entity, inViewport: viewport.id)
                    }
            }
            guard groups.count == 1, let group = groups.first else { return false }
            candidates = candidates.filter { isWithin($0.entity, group: group) }
        }
        if let viewportID { candidates = candidates.filter { $0.viewportID == viewportID } }
        guard let destination = FocusNavigation.destination(from: nil, direction: .next, regions: candidates, wraps: false) else { return false }
        let result = select(destination, requestingNativeFocus: true)
        if result != .rejected { initialFocusPending = false; pendingRestoration = nil }
        return result == .confirmed
    }

    /// Moves in surface coordinates. Sequential navigation respects explicit
    /// focus order; spatial navigation follows the displayed geometry.
    @discardableResult public func move(_ direction: EntityFocusDirection) -> Bool {
        refresh()
        guard canNavigate else { return false }
        let source = host?.entityFocus.focusedKey
        let result: SelectionResult
        if let target = collectionNavigationTarget(from: source, direction: direction), let source {
            // A known logical neighbor owns this move even if reveal fails. Never
            // wrap the visible subset when its next item has not been realized.
            result = (try? selectCollectionTarget(target, inViewport: source.viewportID)) ?? .rejected
        } else {
            guard let destination = navigationDestination(from: source, direction: direction) else { return false }
            result = select(destination, requestingNativeFocus: true)
        }
        if result != .rejected { initialFocusPending = false; pendingRestoration = nil }
        return result == .confirmed
    }

    /// Performs one immediate activation. Hardware adapters use a validated
    /// press/release pair instead, so a held control cannot activate a replacement.
    @discardableResult public func activateFocusedEntity() -> Bool {
        beginNativeActivation()
        return endNativeActivation()
    }

    /// Requests cancellation from game rules; it does not remove a dialog itself.
    /// Close or hide the modal group in the handler to restore its previous focus.
    @discardableResult public func cancel() -> Bool {
        refresh()
        guard canNavigate, let host else { return false }
        let modal = modalGroup()
        let entity = host.entityFocus.focusedEntity
        guard entity != nil || modal != nil else { return false }
        resetInput()
        let event = InputEvents.CancelRequested(entity: entity, group: modal ?? nearestGroup(of: entity), viewportID: host.entityFocus.focusedKey?.viewportID)
        host.world.publish(event, from: [entity, event.group].compactMap { $0 })
        return true
    }

    /// Clears logical focus and held activation until a new request/navigation.
    public func clearFocus() {
        initialFocusPending = false; pendingRestoration = nil
        resetInput()
        host?.entityFocus.focus(nil)
    }

    private var canNavigate: Bool {
        guard isEnabled, presentationActive, let host else { return false }
        return host.isPresentationActive && !host.isCancellingInputs && host.entityFocus.acceptsInput
            && !host.entityAccessibility.ownsInteraction
    }

    var acceptsNativeInput: Bool {
        guard canNavigate, !allowedRegions(allRegions).isEmpty || modalGroup() != nil, let host else { return false }
#if os(tvOS)
        return host.nativeView?.ownsInputFocus == true
#else
        return nativeFocused || host.nativeInputSession?.availability.acceptsInput == true
#endif
    }
    var ownsInteraction: Bool { acceptsNativeInput }
    var trapsNativeFocus: Bool { canNavigate && modalGroup() != nil }

    @discardableResult func attach(to next: GameHost) -> Bool {
        guard host == nil || host === next, next.focusNavigation == nil || next.focusNavigation === self else { return false }
        if host === next { refresh(); return true }
        host = next; next.focusNavigation = self
        initialFocusPending = true
        subscriptions = [
            next.world.subscribe(to: RenderingEvents.DidUpdate.self) { [weak self] _ in
                guard let self else { return }
                refresh()
                let wasHandling = handlingNativeInput
                handlingNativeInput = true
                defer { handlingNativeInput = wasHandling }
                input.pollNativeControllers()
            },
            next.world.subscribe(to: WorldEvents.SimulationDidChange.self) { [weak self] _ in self?.refresh() },
            next.world.subscribe(to: WorldEvents.DidChangeEntityActivation.self) { [weak self] _ in self?.refresh() },
            next.world.subscribe(to: VisibilityEvents.DidChange.self) { [weak self] _ in self?.refresh() },
            next.world.subscribe(to: WorldEvents.DidAddEntity.self) { [weak self] event in
                self?.removing[event.entity.id] = nil; self?.refresh()
            },
            next.world.subscribe(to: WorldEvents.WillRemoveEntity.self) { [weak self] event in
                guard let self else { return }
                event.entity.visit { removing[$0.id] = ObjectIdentifier($0) }
                refresh()
            }
        ]
        refresh()
        return true
    }

    func detach(from previous: GameHost) {
        guard host === previous else { return }
        presentationActive = false
        resetInput(); previous.entityFocus.focus(nil)
        subscriptions.removeAll(); history.removeAll(); allRegions = []; currentModal = nil; pendingRestoration = nil
        focusedEntity = nil; focusedViewportID = nil; focusFrame = nil
        if previous.focusNavigation === self { previous.focusNavigation = nil }
        host = nil; nativeFocused = false; requestKeyboardFocus = nil; presentationActive = true
#if os(tvOS)
        previous.nativeView?.entityFocus?.synchronize()
#endif
        previous.nativeInputSession?.refresh()
    }

    func setPresentationActive(_ active: Bool) {
        guard presentationActive != active else { return }
        presentationActive = active
        resetInput()
        if !active { host?.entityFocus.focus(nil) }
        else { initialFocusPending = true }
        refresh()
    }
    func setNativeFocus(_ focused: Bool) {
        guard nativeFocused != focused else { return }
        nativeFocused = focused
        if !focused { resetInput() }
        host?.nativeInputSession?.refresh()
    }

    func refresh() {
        guard !refreshing, let host else { return }
        refreshing = true
        defer { refreshing = false }
        removing = removing.filter { host.world.entity(withID: $0.key).map(ObjectIdentifier.init) == $0.value }
        allRegions = host.renderer.navigationFocusRegions()
        let nextModal = modalGroup()
        let changedScope = nextModal !== currentModal
        if changedScope {
            let nextID = nextModal.map(ObjectIdentifier.init)
            if let index = history.lastIndex(where: { $0.scope == nextID }) {
                pendingRestoration = history[index].focus
                history.removeSubrange(index...)
            } else {
                pendingRestoration = nil
                history.append((currentModal.map(ObjectIdentifier.init), savedFocus()))
            }
            currentModal = nextModal
            initialFocusPending = true
            resetInput()
        }
        let previous = host.entityFocus.focusedKey
        // Navigation may include clipped scroll descendants; activation never does.
        let visibleRegions = allowedRegions(host.renderer.inputFocusRegions())
        host.entityFocus.update(visibleRegions)
        nativeFocusDidChange()
        if !canNavigate { resetInput(); return }
        // A reveal flush can publish rendering/focus events while selection is
        // still on the stack. Preserve restoration and let that selection finish.
        if revealingFocus { return }
        if let restore = pendingRestoration {
            if restoreIsValid(restore), let entity = restore.entity {
                if select(.init(entityID: entity.id, viewportID: restore.viewport), requestingNativeFocus: true) != .rejected {
                    pendingRestoration = nil; initialFocusPending = false
                }
            } else { pendingRestoration = nil }
        }
        if pendingRestoration == nil && (initialFocusPending || (previous != nil && host.entityFocus.focusedKey == nil)) {
            // Scrolling an existing selection out of view must not immediately
            // scroll back to a clipped default. Explicit/default requests and
            // initial acquisition can still reveal navigation candidates.
            let candidates = initialFocusPending ? allowedRegions(allRegions) : allowedRegions(visibleRegions)
            if let target = FocusNavigation.destination(from: nil, direction: .next, regions: candidates, wraps: false) {
                let selected = select(target, requestingNativeFocus: changedScope)
                // A gain handler may have explicitly selected a different valid item.
                // A validated native queue owns its pending intent. Reissuing it
                // from every layout pass can prevent UIKit focus from settling.
                if selected != .rejected || host.entityFocus.focusedKey != nil { initialFocusPending = false }
            }
        }
#if os(tvOS)
        host.nativeView?.entityFocus?.synchronize()
#endif
    }

    /// Read live policy at use time, even when a modal appeared between frames.
    func allowedRegions(_ regions: [InputFocusRegion]) -> [InputFocusRegion] {
        guard canNavigate else { return [] }
        let modal = modalGroup()
        return regions.filter { region in
            guard !isRemoving(region.entity), groupsAreEnabled(region.entity),
                  modal.map({ isWithin(region.entity, group: $0) }) ?? true else { return false }
            return true
        }
    }
    /// Modal policy also constrains assistive navigation, without merging its
    /// focus state or recursively depending on assistive input ownership.
    func permitsAccessibility(of entity: Entity) -> Bool {
        guard isEnabled, presentationActive else { return true }
        guard !isRemoving(entity) else { return false }
        return modalGroup().map { isWithin(entity, group: $0) } ?? true
    }
    func permitsNativeFocus(_ key: EntityFocusSession.Key) -> Bool {
        guard canNavigate, let host, let entity = host.world.entity(withID: key.entityID),
              !isRemoving(entity), groupsAreEnabled(entity) else { return false }
        return modalGroup().map { isWithin(entity, group: $0) } ?? true
    }
    func navigationDestination(from key: EntityFocusSession.Key?, direction: EntityFocusDirection) -> EntityFocusSession.Key? {
        if let target = collectionNavigationTarget(from: key, direction: direction), let key {
            guard permitsCollectionFocus(target, inViewport: key.viewportID), let entity = target.realizedEntity else { return nil }
            return collectionFocusKey(for: entity, inViewport: key.viewportID)
        }
        var regions = allowedRegions(allRegions)
        if let key { regions = regions.filter { $0.viewportID == key.viewportID } }
        let group = nearestGroup(of: key.flatMap { host?.world.entity(withID: $0.entityID) })
        let groupWraps = group?.components[FocusGroupComponent.self]?.wrapsNavigation == true
        let scope = groupWraps ? group : currentModal
        let wraps = groupWraps || currentModal != nil
        if let scope { regions = regions.filter { isWithin($0.entity, group: scope) } }
        return FocusNavigation.destination(from: key, direction: direction, regions: regions, wraps: wraps)
    }
    /// A pure query: a ticket is also returned for an unrealized neighbor. Callers
    /// must not substitute visible-subset geometry when that ticket cannot focus.
    func collectionNavigationTarget(from key: EntityFocusSession.Key?, direction: EntityFocusDirection) -> EntityCollectionNavigationTarget? {
        guard let key, let host, let entity = host.world.entity(withID: key.entityID) else { return nil }
        let group = nearestGroup(of: entity)
        let groupWraps = group?.components[FocusGroupComponent.self]?.wrapsNavigation == true
        let modal = modalGroup()
        guard let target = host.renderer.collectionNavigationTarget(from: entity, direction: direction,
                                                                    wraps: groupWraps || modal != nil) else { return nil }
        // A nested group inside one cell navigates its own descendants. The
        // enclosing collection's sibling cells are outside that group's scope.
        if let scope = groupWraps ? group : modal, let container = target.container,
           !isWithin(container, group: scope) { return nil }
        return target
    }

    func permitsCollectionFocus(_ target: EntityCollectionNavigationTarget, inViewport viewport: String) -> Bool {
        guard canNavigate, target.isCurrent, let host, let container = target.container,
              container.world === host.world, host.world.entity(withID: container.id) === container,
              container.isActive, !isRemoving(container), groupsAreEnabled(container),
              container.components[EntityCollectionComponent.self]?.isEnabled == true,
              modalGroup().map({ isWithin(container, group: $0) }) ?? true,
              host.renderer.resolvedViewports.contains(where: { $0.id == viewport && $0.isInteractive }),
              host.renderer.isVisible(container, inViewport: viewport) else { return false }
        // A disabled collection/ancestor must not scroll or acquire new leases.
        var current: Entity? = container
        while let entity = current {
            if let input = entity.components[InputTargetComponent.self], !input.isEnabled || !input.isFocusEnabled { return false }
            current = entity.parent
        }
        var native = host.renderer.node(for: container)
        while let node = native {
            if !node.alpha.isFinite || node.alpha <= 0 { return false }
            native = node.parent
        }
        if let entity = target.realizedEntity {
            guard entity.world === host.world, entity.isActive, !isRemoving(entity), groupsAreEnabled(entity),
                  host.renderer.isVisible(entity, inViewport: viewport),
                  collectionFocusKey(for: entity, inViewport: viewport) != nil else { return false }
        }
        return true
    }

    private func collectionViewport(for target: EntityCollectionNavigationTarget, preferred: String?, requiresPreferred: Bool) -> String? {
        if let preferred, permitsCollectionFocus(target, inViewport: preferred) { return preferred }
        guard !requiresPreferred, let host else { return nil }
        return host.renderer.resolvedViewports.first { permitsCollectionFocus(target, inViewport: $0.id) }?.id
    }

    private func collectionFocusKey(for root: Entity, inViewport viewport: String) -> EntityFocusSession.Key? {
        guard let host else { return nil }
        let regions = allowedRegions(host.renderer.navigationFocusRegions()).filter {
            $0.viewportID == viewport && isWithin($0.entity, group: root)
        }
        if let region = regions.first(where: { $0.entity === root }) { return key(for: region) }
        return FocusNavigation.destination(from: nil, direction: .next, regions: regions, wraps: false)
    }

    /// TV validates its native source stamp before calling this on the next turn.
    @discardableResult func requestCollectionNavigationFocus(_ target: EntityCollectionNavigationTarget, inViewport viewport: String) throws -> Bool {
        let result = try selectCollectionTarget(target, inViewport: viewport)
        if result != .rejected { initialFocusPending = false; pendingRestoration = nil }
        return result != .rejected
    }

    private func selectCollectionTarget(_ target: EntityCollectionNavigationTarget, inViewport viewport: String) throws -> SelectionResult {
        guard !revealingFocus, permitsCollectionFocus(target, inViewport: viewport), let host else { return .rejected }
        // A visible realized target needs no collection scroll. Every other path
        // respects scroll-to-focus opt-out before invoking the side-effecting ticket.
        if let entity = target.realizedEntity, let key = collectionFocusKey(for: entity, inViewport: viewport),
           allowedRegions(host.renderer.inputFocusRegions()).contains(where: { self.key(for: $0) == key }) {
            return select(key, requestingNativeFocus: true, collectionTarget: target)
        }
        guard target.canReveal else { return .rejected }
#if os(tvOS)
        guard let native = host.nativeView?.entityFocus,
              native.beginCollectionFocusReveal(target, inViewport: viewport) else { return .rejected }
        defer { native.endCollectionFocusReveal(target) }
#endif
        selectionRevision &+= 1
        let selection = selectionRevision
        let revision = nativeFocusRequestRevision
        let entity: Entity?
        revealingFocus = true
        do {
            defer { revealingFocus = false }
            entity = try target.reveal()
            // Synchronize the newly configured roots before inspecting geometry.
            host.renderer.flush()
            allRegions = host.renderer.navigationFocusRegions()
            host.entityFocus.update(allowedRegions(host.renderer.inputFocusRegions()))
            nativeFocusDidChange()
        }
        guard self.host === host, selectionRevision == selection, nativeFocusRequestRevision == revision,
              permitsCollectionFocus(target, inViewport: viewport), let entity,
              let key = collectionFocusKey(for: entity, inViewport: viewport) else { return .rejected }
        return select(key, requestingNativeFocus: true, collectionTarget: target)
    }

    func nativeFocusDidChange() {
        guard let host else { return }
        let entity = host.entityFocus.focusedEntity
        let viewport = host.entityFocus.focusedKey?.viewportID
        let frame = host.renderer.inputFocusRegions().first { key(for: $0) == host.entityFocus.focusedKey }?.frame
        if focusedEntity !== entity { focusedEntity = entity }
        if focusedViewportID != viewport { focusedViewportID = viewport }
        if focusFrame != frame { focusFrame = frame }
        host.nativeInputSession?.refresh()
    }
    func beginNativeActivation() {
        guard canNavigate, let host, let key = host.entityFocus.focusedKey else { return }
        host.entityFocus.beginActivation(key)
    }
    @discardableResult func endNativeActivation() -> Bool {
        guard canNavigate, let host, let key = host.entityFocus.focusedKey else { cancelNativeActivation(); return false }
        return host.entityFocus.endActivation(key)
    }
    func cancelNativeActivation() { host?.entityFocus.cancelActivation() }
    func cancelFromHost() { resetInput(); host?.entityFocus.focus(nil) }
    func invalidateNativeFocusRequests() { nativeFocusRequestRevision &+= 1 }
    private func resetInput() {
        invalidateNativeFocusRequests()
        input.cancel(); host?.entityFocus.cancelActivation()
#if os(tvOS)
        host?.nativeView?.entityFocus?.cancelPendingFocus()
#endif
    }

    private enum SelectionResult { case rejected, queued, confirmed }
    /// TV consumes a custom arrow only when its destination lacks a native proxy.
    /// A queued UIKit request owns that press even before native confirmation.
    @discardableResult
    func requestNavigationFocus(_ key: EntityFocusSession.Key) -> Bool {
        let result = select(key, requestingNativeFocus: true)
        if result != .rejected { initialFocusPending = false; pendingRestoration = nil }
        return result != .rejected
    }

    private func select(_ key: EntityFocusSession.Key, requestingNativeFocus: Bool, collectionTarget: EntityCollectionNavigationTarget? = nil) -> SelectionResult {
        guard collectionTarget?.isCurrent != false, !revealingFocus else { return .rejected }
        selectionRevision &+= 1
        let selection = selectionRevision
        guard let saved = revealSelection(key), let host, selectionRevision == selection, collectionTarget?.isCurrent != false else { return .rejected }
#if os(tvOS)
        guard collectionTarget?.isCurrent != false, selectionIsValid(saved, key: key, host: host), let native = host.nativeView?.entityFocus else { return .rejected }
        if native.requestFocus(key, collectionTarget: collectionTarget) { return .confirmed }
        return native.hasPendingFocus(key) ? .queued : .rejected
#else
        let revision = nativeFocusRequestRevision
        if requestingNativeFocus && !handlingNativeInput { requestKeyboardFocus?() }
        guard self.host === host, nativeFocusRequestRevision == revision, selectionRevision == selection else { return .rejected }
        host.entityFocus.update(allowedRegions(host.renderer.inputFocusRegions()))
        nativeFocusDidChange()
        guard self.host === host, nativeFocusRequestRevision == revision, selectionRevision == selection,
              collectionTarget?.isCurrent != false, selectionIsValid(saved, key: key, host: host) else { return .rejected }
        host.entityFocus.focus(key)
        return collectionTarget?.isCurrent != false && host.entityFocus.isCurrentFocus(key) ? .confirmed : .rejected
#endif
    }

    private func revealSelection(_ key: EntityFocusSession.Key) -> SavedFocus? {
        guard !revealingFocus, permitsNativeFocus(key), let host,
              let region = allowedRegions(host.renderer.navigationFocusRegions()).first(where: { self.key(for: $0) == key }),
              host.world.entity(withID: key.entityID) === region.entity,
              region.entity.world === host.world, region.entity.isActive else { return nil }
        let entity = region.entity
        let saved = SavedFocus(entity: entity, viewport: key.viewportID, activation: entity.activationRevision,
                               hierarchy: hierarchy(entity), targetRevision: host.renderer.inputTargetRevision(of: entity))
        let revision = nativeFocusRequestRevision
        revealingFocus = true
        defer { revealingFocus = false }
        _ = host.renderer.revealForFocus(entity, inViewport: key.viewportID)
        guard self.host === host, nativeFocusRequestRevision == revision else { return nil }
        allRegions = host.renderer.navigationFocusRegions()
        let visible = allowedRegions(host.renderer.inputFocusRegions())
        host.entityFocus.update(visible)
        nativeFocusDidChange()
        // Reveal's result alone cannot prove a usable activation witness. A
        // callback may also remove, replace, disable or move the requested item.
        guard self.host === host, nativeFocusRequestRevision == revision,
              selectionIsValid(saved, key: key, host: host) else { return nil }
        return saved
    }

    private func selectionIsValid(_ saved: SavedFocus, key: EntityFocusSession.Key, host: GameHost) -> Bool {
        guard self.host === host, restoreIsValid(saved), permitsNativeFocus(key),
              host.entityFocus.isEligible(key), let entity = saved.entity else { return false }
        return allowedRegions(host.renderer.inputFocusRegions()).contains {
            $0.entity === entity && $0.viewportID == key.viewportID
        }
    }
    private func key(for region: InputFocusRegion) -> EntityFocusSession.Key { .init(entityID: region.entity.id, viewportID: region.viewportID) }
    private func isWithin(_ entity: Entity, group: Entity) -> Bool { entity === group || entity.isDescendant(of: group) }
    private func isRemoving(_ entity: Entity) -> Bool {
        var current: Entity? = entity
        while let item = current {
            if removing[item.id] == ObjectIdentifier(item) { return true }
            current = item.parent
        }
        return false
    }
    private func groupsAreEnabled(_ entity: Entity) -> Bool {
        var current: Entity? = entity
        while let item = current {
            if item.components[FocusGroupComponent.self]?.isEnabled == false { return false }
            current = item.parent
        }
        return true
    }
    private func nearestGroup(of entity: Entity?) -> Entity? {
        var current = entity
        while let item = current {
            if item.components.has(FocusGroupComponent.self) { return item }
            current = item.parent
        }
        return nil
    }
    private func modalGroup() -> Entity? {
        guard let host else { return nil }
        let groups = ([host.world.root] + Array(host.world.allEntities)).filter { entity in
            guard let group = entity.components[FocusGroupComponent.self], group.isModal,
                  entity.isActive, groupsAreEnabled(entity), !isRemoving(entity) else { return false }
            return host.renderer.resolvedViewports.contains { $0.isInteractive && host.renderer.isVisible(entity, inViewport: $0.id) }
        }
        func depth(_ entity: Entity) -> Int { var n = 0; var parent = entity.parent; while let p = parent { n += 1; parent = p.parent }; return n }
        return groups.max {
            let a = $0.components[FocusGroupComponent.self]!.priority, b = $1.components[FocusGroupComponent.self]!.priority
            if a != b { return a < b }
            let ad = depth($0), bd = depth($1)
            return ad == bd ? $0.id < $1.id : ad < bd
        }
    }
    private func savedFocus() -> SavedFocus? {
        guard let host, let entity = host.entityFocus.focusedEntity, let key = host.entityFocus.focusedKey else { return nil }
        return .init(entity: entity, viewport: key.viewportID, activation: entity.activationRevision,
                     hierarchy: hierarchy(entity), targetRevision: host.renderer.inputTargetRevision(of: entity))
    }
    private func hierarchy(_ entity: Entity) -> [ObjectIdentifier] {
        var result: [ObjectIdentifier] = []; var current: Entity? = entity
        while let item = current { result.append(ObjectIdentifier(item)); current = item.parent }; return result
    }
    private func restoreIsValid(_ saved: SavedFocus) -> Bool {
        guard let entity = saved.entity, let host, entity.world === host.world,
              host.world.entity(withID: entity.id) === entity, entity.activationRevision == saved.activation,
              hierarchy(entity) == saved.hierarchy, host.renderer.inputTargetRevision(of: entity) == saved.targetRevision else { return false }
        return allowedRegions(allRegions).contains { $0.entity === entity && $0.viewportID == saved.viewport }
    }
}
