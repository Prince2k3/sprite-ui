@_spi(Backend) import ECSCore
import Foundation
@_spi(Backend) import SpriteBackend
import Observation

/// A presentation-only adapter. It never advances simulation or manufactures a
/// pointer contact. Every retained action revalidates its entity incarnation.
@MainActor @Observable
final class EntityAccessibilitySession {
    struct Key: Hashable { let entityID: Entity.ID; let viewportID: String; let generation: UInt64 }
    struct Entry: Identifiable, Equatable {
        let id: Key
        let region: EntityAccessibilityRegion
        fileprivate let stamp: Stamp
        static func == (a: Self, b: Self) -> Bool {
            a.id == b.id && a.region.frame == b.region.frame && a.region.component == b.region.component
        }
    }
    fileprivate struct Stamp: Equatable {
        let hierarchy: [ObjectIdentifier]
        let activation: UInt64
        let semantics: [UInt64?]
        let visibility: UInt64?
        let viewport: GameViewport?
        let viewportRect: CGRect?
        let camera: ObjectIdentifier?
        let cameraActivation: UInt64?
    }
    private(set) var entries: [Entry] = []
    private(set) var focused: Key?
    private(set) var actionsEnabled = true
    @ObservationIgnored private weak var host: GameHost?
    @ObservationIgnored private var subscriptions: [EventSubscription] = []
    @ObservationIgnored private var generation: UInt64 = 0
    @ObservationIgnored private var focusRevision: UInt64 = 0
    @ObservationIgnored private var notifiedFocus = false
    @ObservationIgnored private var refreshing = false

    init(host: GameHost) {
        self.host = host
        subscriptions = [
            host.world.subscribe(to: RenderingEvents.DidUpdate.self) { [weak self] _ in self?.refresh() },
            host.world.subscribe(to: WorldEvents.DidChangeEntityActivation.self) { [weak self] _ in self?.refresh() },
            host.world.subscribe(to: VisibilityEvents.DidChange.self) { [weak self] _ in self?.refresh() },
            host.world.subscribe(to: WorldEvents.SimulationDidChange.self) { [weak self] _ in self?.refresh() },
            host.world.subscribe(to: WorldEvents.WillRemoveEntity.self) { [weak self] event in
                guard let self else { return }
                let old = entries
                entries.removeAll { $0.region.entity === event.entity || $0.region.entity.isDescendant(of: event.entity) }
                if let focused, !entries.contains(where: { $0.id == focused }) { focus(nil, previous: old) }
            }
        ]
    }

    var ownsInteraction: Bool {
        guard let focused, let item = entries.first(where: { $0.id == focused })?.region.component else { return false }
        return item.role == .button || item.role == .adjustable || !item.actions.isEmpty
    }

    private var isAvailable: Bool {
        guard let host else { return false }
        return host.isPresentationActive && !host.levelInputBlocked && host.attachmentStore.acceptsInput
            && !host.isDebugPicking && host.debugInput.isActive
    }

    func refresh() {
        guard !refreshing, let host else { return }
        refreshing = true
        defer { refreshing = false }
        let old = entries
        actionsEnabled = isAvailable && !host.world.isPaused && host.world.timeScale > 0
        let next: [Entry] = (isAvailable ? host.renderer.accessibilityRegions() : []).compactMap { region in
            guard host.focusNavigation?.permitsAccessibility(of: region.entity) != false,
                  !host.attachmentStore.blocksInput(at: region.activationPoint),
                  !host.debugBlocksInput(at: region.activationPoint) else { return nil }
            let stamp = stamp(for: region)
            let previous = old.first { $0.region.entity === region.entity && $0.id.viewportID == region.viewportID && $0.stamp == stamp }
            let key: Key
            if let previous { key = previous.id }
            else { generation &+= 1; key = .init(entityID: region.entity.id, viewportID: region.viewportID, generation: generation) }
            return Entry(id: key, region: region, stamp: stamp)
        }
        if entries != next { entries = next }
        if let focused, !next.contains(where: { $0.id == focused }) { focus(nil, previous: old) }
    }

    /// Readable status remains available while paused; game actions do not.
    func canPerform(_ key: Key) -> Bool {
        guard actionsEnabled, let host, !host.world.isPaused, host.world.timeScale > 0,
              let region = current(key) else { return false }
        return region.component.isEnabled
    }

    @discardableResult func activate(_ key: Key) -> Bool {
        guard canPerform(key), let region = current(key), region.component.role == .button, let host else { return false }
        host.world.publish(InputEvents.Activated(entity: region.entity, viewportID: key.viewportID), from: region.entity)
        return true
    }

    @discardableResult func perform(_ action: AccessibilityEvents.ActionRequested.Action, on key: Key) -> Bool {
        guard canPerform(key), let region = current(key), let host else { return false }
        switch action {
        case .increment, .decrement: guard region.component.role == .adjustable else { return false }
        case .custom(let id): guard region.component.actions.contains(where: { $0.id == id }) else { return false }
        }
        host.world.publish(AccessibilityEvents.ActionRequested(entity: region.entity, action: action, viewportID: key.viewportID), from: region.entity)
        return true
    }

    func focus(_ key: Key?, previous: [Entry]? = nil) {
        let next = key.flatMap { current($0) != nil ? $0 : nil }
        guard focused != next else { return }
        focusRevision &+= 1
        let revision = focusRevision
        let old = (previous ?? entries).first { $0.id == focused }
        let notifyLoss = notifiedFocus
        notifiedFocus = false
        focused = nil
        if notifyLoss, let old, let host {
            host.world.publish(AccessibilityEvents.FocusChanged(entity: old.region.entity, isFocused: false, viewportID: old.id.viewportID), from: old.region.entity)
        }
        guard focusRevision == revision else { return }
        guard let next, let region = current(next), let host else {
            host?.nativeInputSession?.refresh()
            return
        }
        focused = next
        host.nativeInputSession?.refresh()
        guard focusRevision == revision, focused == next, current(next) != nil else {
            if focusRevision == revision { focus(nil) }
            return
        }
        notifiedFocus = true
        host.world.publish(AccessibilityEvents.FocusChanged(entity: region.entity, isFocused: true, viewportID: next.viewportID), from: region.entity)
    }

    func cancel() {
        let old = entries
        entries = []
        focus(nil, previous: old)
    }

    private func current(_ key: Key) -> EntityAccessibilityRegion? {
        guard isAvailable, let host, let entry = entries.first(where: { $0.id == key }),
              host.focusNavigation?.permitsAccessibility(of: entry.region.entity) != false,
              entry.region.entity.world === host.world,
              host.world.entity(withID: key.entityID) === entry.region.entity,
              entry.stamp == stamp(for: entry.region),
              let latest = host.renderer.accessibilityRegions().first(where: {
                  $0.entity === entry.region.entity && $0.viewportID == key.viewportID
              }), !host.attachmentStore.blocksInput(at: latest.activationPoint),
              !host.debugBlocksInput(at: latest.activationPoint) else { return nil }
        return latest
    }

    private func stamp(for region: EntityAccessibilityRegion) -> Stamp {
        guard let host else { preconditionFailure("Accessibility host must exist") }
        var chain: [Entity] = []; var current: Entity? = region.entity
        while let item = current { chain.append(item); current = item.parent }
        let viewport = host.renderer.resolvedViewports.first { $0.id == region.viewportID }
        let camera = viewport?.camera.flatMap { host.world.entity(withID: $0) } ?? host.renderer.activeCamera
        return Stamp(hierarchy: chain.map(ObjectIdentifier.init), activation: region.entity.activationRevision,
            semantics: chain.map { host.renderer.accessibilityRevision(of: $0) },
            visibility: host.renderer.visibilityRevision(of: region.entity, inViewport: region.viewportID),
            viewport: viewport, viewportRect: host.renderer.viewportRect(id: region.viewportID),
            camera: camera.map(ObjectIdentifier.init), cameraActivation: camera?.activationRevision)
    }
}
