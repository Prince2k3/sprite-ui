@_spi(Backend) import ECSCore
import Foundation
@_spi(Backend) import SpriteBackend

/// Shared validation/state, separate from UIKit so cancellation can be tested headlessly.
@MainActor
final class EntityFocusSession {
    struct Key: Hashable {
        let entityID: Entity.ID
        let viewportID: String
    }
    private struct Stamp: Equatable {
        let instance: ObjectIdentifier
        let activation: UInt64
        let hierarchy: [ObjectIdentifier]
        let visibility: UInt64?
        let inputTarget: UInt64?
        let groups: [UInt64?]
        let viewport: InputViewportStamp
    }
    private struct InputViewportStamp: Equatable {
        let viewport: GameViewport?
        let rect: CGRect?
        let camera: ObjectIdentifier?
        let cameraActivation: UInt64?
    }
    private weak var host: GameHost?
    private(set) weak var focusedEntity: Entity?
    private(set) var focusedKey: Key?
    private var regions: [Key: InputFocusRegion] = [:]
    private var focusStamp: Stamp?
    private var pressedStamp: Stamp?
    private var pressedKey: Key?
    private var revision: UInt64 = 0
    private var notifiedFocus = false
    var didChange: (@MainActor () -> Void)?
    var acceptsInput: Bool {
        guard let host else { return false }
        return host.isPresentationActive && !host.world.isPaused && host.world.timeScale > 0
            && !host.levelInputBlocked && host.attachmentStore.acceptsInput
            && !host.isDebugPicking && host.debugInput.isActive
    }

    init(host: GameHost) { self.host = host }

    func update(_ regions: [InputFocusRegion]) {
        self.regions = Dictionary(regions.map { (Key(entityID: $0.entity.id, viewportID: $0.viewportID), $0) }, uniquingKeysWith: { first, _ in first })
        if let key = focusedKey, !isEligible(key) || stamp(for: key) != focusStamp { focus(nil) }
    }

    func isEligible(_ key: Key) -> Bool {
        guard acceptsInput, let host, host.focusNavigation?.permitsNativeFocus(key) != false,
              let region = regions[key], region.entity.world === host.world,
              host.world.entity(withID: key.entityID) === region.entity,
              region.entity.isActive, let component = region.entity.components[InputTargetComponent.self],
              component.isEnabled, component.isFocusEnabled,
              host.renderer.isVisible(region.entity, inViewport: key.viewportID),
              !host.attachmentStore.blocksInput(at: region.activationPoint),
              !host.debugBlocksInput(at: region.activationPoint) else { return false }
        return true
    }

    /// Publishes loss before gain, tolerating handlers that remove targets or refocus.
    func focus(_ key: Key?) {
        let next = key.flatMap { isEligible($0) ? $0 : nil }
        if focusedKey == next { return }
        revision &+= 1
        let change = revision
        let previous = focusedEntity
        let previousKey = focusedKey
        let notifyLoss = notifiedFocus
        notifiedFocus = false
        focusedEntity = nil; focusedKey = nil; focusStamp = nil
        pressedKey = nil; pressedStamp = nil
        host?.focusNavigation?.nativeFocusDidChange()
        didChange?()
        if notifyLoss, let previous, let host {
            host.world.publish(InputEvents.FocusChanged(entity: previous, isFocused: false, viewportID: previousKey?.viewportID), from: previous)
        }
        guard revision == change, let next, isEligible(next), let entity = regions[next]?.entity, let host else { return }
        focusedKey = next; focusedEntity = entity; focusStamp = stamp(for: next)
        host.focusNavigation?.nativeFocusDidChange()
        didChange?()
        guard revision == change, focusedKey == next, focusedEntity === entity,
              isEligible(next), stamp(for: next) == focusStamp else {
            if revision == change { focus(nil) }
            return
        }
        notifiedFocus = true
        host.world.publish(InputEvents.FocusChanged(entity: entity, isFocused: true, viewportID: next.viewportID), from: entity)
    }

    func isCurrentFocus(_ key: Key) -> Bool {
        focusedKey == key && isEligible(key) && stamp(for: key) == focusStamp
    }

    func beginActivation(_ key: Key) {
        cancelActivation()
        guard focusedKey == key, isEligible(key), stamp(for: key) == focusStamp else { return }
        pressedKey = key; pressedStamp = stamp(for: key)
    }

    @discardableResult
    func endActivation(_ key: Key) -> Bool {
        let accepted = pressedKey == key && focusedKey == key && pressedStamp == stamp(for: key)
        cancelActivation()
        guard accepted, isEligible(key), let region = regions[key], let host else { return false }
        guard let latest = host.renderer.inputFocusRegions().first(where: {
            $0.entity === region.entity && $0.viewportID == key.viewportID
        }), !host.attachmentStore.blocksInput(at: latest.activationPoint),
           !host.debugBlocksInput(at: latest.activationPoint) else { focus(nil); return false }
        // Recheck the displayed witness: clipping, masks or another pane may have changed.
        guard let point = host.renderer.scenePoint(fromView: latest.activationPoint, inViewport: key.viewportID),
              host.renderer.viewport(at: latest.activationPoint)?.id == key.viewportID,
              let hit = host.renderer.inputTarget(at: CGPoint(x: CGFloat(point.x), y: CGFloat(point.y)), inViewport: key.viewportID),
              owner(of: hit) === region.entity else { focus(nil); return false }
        host.world.publish(InputEvents.Activated(entity: region.entity, viewportID: key.viewportID), from: region.entity)
        return true
    }

    func cancelActivation() { pressedKey = nil; pressedStamp = nil }
    func cancelActivation(for key: Key) { if pressedKey == key { cancelActivation() } }
    func cancel() { cancelActivation(); focus(nil) }

    private func owner(of entity: Entity) -> Entity? {
        var current: Entity? = entity
        while let item = current {
            if item.components[InputTargetComponent.self] != nil { return item }
            current = item.parent
        }
        return nil
    }

    private func stamp(for key: Key) -> Stamp? {
        guard let region = regions[key], let host else { return nil }
        let entity = region.entity
        var hierarchy: [ObjectIdentifier] = []
        var parent = entity.parent
        while let item = parent { hierarchy.append(ObjectIdentifier(item)); parent = item.parent }
        var groups: [UInt64?] = [host.renderer.focusGroupRevision(of: entity)]
        var groupParent = entity.parent
        while let item = groupParent { groups.append(host.renderer.focusGroupRevision(of: item)); groupParent = item.parent }
        let viewport = host.renderer.resolvedViewports.first { $0.id == key.viewportID }
        let camera = viewport?.camera.flatMap { host.world.entity(withID: $0) } ?? host.renderer.activeCamera
        return Stamp(instance: ObjectIdentifier(entity), activation: entity.activationRevision, hierarchy: hierarchy,
                     visibility: host.renderer.visibilityRevision(of: entity, inViewport: key.viewportID),
                     inputTarget: host.renderer.inputTargetRevision(of: entity), groups: groups,
                     viewport: .init(viewport: viewport, rect: host.renderer.viewportRect(id: key.viewportID),
                                     camera: camera.map(ObjectIdentifier.init), cameraActivation: camera?.activationRevision))
    }
}
