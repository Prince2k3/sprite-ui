@_spi(Backend) import ECSCore
import Foundation
@testable import GameUI
@_spi(Backend) import SpriteBackend
import Testing

@MainActor @Suite struct EntityAccessibilityTests {
    private func item(_ name: String, role: AccessibilityComponent.Role = .button) -> Entity {
        Entity(name: name, components:
            SpriteComponent(color: .white, size: [60, 60]),
            AccessibilityComponent(label: name, value: "1", role: role,
                actions: [.init(id: "inspect", label: "Inspect")]))
    }

    private func fixture(_ role: AccessibilityComponent.Role = .button) -> (GameHost, Entity) {
        let host = GameHost()
        host.updateSurfaceGeometry(GameSurfaceGeometry(size: CGSize(width: 400, height: 300)))
        let entity = item("A", role: role)
        host.world.addEntity(entity)
        refresh(host)
        return (host, entity)
    }

    private func refresh(_ host: GameHost) {
        host.renderer.flush()
        host.entityAccessibility.refresh()
    }

    private func entry(_ entity: Entity, in host: GameHost) throws -> EntityAccessibilitySession.Entry {
        try #require(host.entityAccessibility.entries.first { $0.region.entity === entity })
    }

    @Test(arguments: [AccessibilityComponent.Role.text, .image, .button, .adjustable])
    func rolesRouteOnlyTheirSupportedActionsWithoutPointerTargets(_ role: AccessibilityComponent.Role) throws {
        let (host, entity) = fixture(role)
        let session = host.entityAccessibility
        let key = try entry(entity, in: host).id
        var activations: [InputEvents.Activated] = []
        var requests: [AccessibilityEvents.ActionRequested] = []
        var scopedActivations = 0
        var scopedRequests = 0
        let tokens = [
            host.world.subscribe(to: InputEvents.Activated.self) { activations.append($0) },
            host.world.subscribe(to: AccessibilityEvents.ActionRequested.self) { requests.append($0) },
            host.world.subscribe(to: InputEvents.Activated.self, on: entity) { _ in scopedActivations += 1 },
            host.world.subscribe(to: AccessibilityEvents.ActionRequested.self, on: entity) { _ in scopedRequests += 1 }
        ]
        defer { tokens.forEach { $0.cancel() } }

        #expect(entity.components[InputTargetComponent.self] == nil)
        #expect(session.canPerform(key))
        #expect(session.activate(key) == (role == .button))
        #expect(session.perform(.increment, on: key) == (role == .adjustable))
        #expect(session.perform(.decrement, on: key) == (role == .adjustable))
        #expect(session.perform(.custom("inspect"), on: key))
        #expect(!session.perform(.custom("missing"), on: key))

        #expect(activations.count == (role == .button ? 1 : 0))
        let expected: [AccessibilityEvents.ActionRequested.Action] = role == .adjustable
            ? [.increment, .decrement, .custom("inspect")] : [.custom("inspect")]
        #expect(requests.map(\.action) == expected)
        #expect(scopedActivations == activations.count)
        #expect(scopedRequests == requests.count)
        #expect(activations.allSatisfy { $0.entity === entity && $0.viewportID == "main" })
        #expect(requests.allSatisfy { $0.entity === entity && $0.viewportID == "main" })
        #expect(host.contact(startingAt: CGPoint(x: 200, y: 150)) == nil)
    }

    @Test(arguments: [AccessibilityComponent.Role.button, .adjustable], [false, true])
    func pausedOrZeroSpeedItemsRemainReadableAndFocusedButCannotAct(
        _ role: AccessibilityComponent.Role, zeroSpeed: Bool
    ) throws {
        let (host, entity) = fixture(role)
        let session = host.entityAccessibility
        let key = try entry(entity, in: host).id
        session.focus(key)
        var events = 0
        let tokens = [
            host.world.subscribe(to: InputEvents.Activated.self) { _ in events += 1 },
            host.world.subscribe(to: AccessibilityEvents.ActionRequested.self) { _ in events += 1 }
        ]
        defer { tokens.forEach { $0.cancel() } }
        #expect(session.perform(.custom("inspect"), on: key))
        #expect(events == 1)
        events = 0

        if zeroSpeed { host.world.timeScale = 0 } else { host.world.isPaused = true }
        refresh(host)
        let readable = try entry(entity, in: host)
        #expect(readable.id == key)
        #expect(readable.region.component.label == "A")
        #expect(readable.region.component.value == "1")
        #expect(session.focused == key)
        #expect(!session.canPerform(key))
        #expect(!session.activate(key))
        #expect(!session.perform(.increment, on: key))
        #expect(!session.perform(.decrement, on: key))
        #expect(!session.perform(.custom("inspect"), on: key))
        #expect(events == 0)

        host.world.timeScale = 1
        host.world.isPaused = false
        refresh(host)
        #expect(try entry(entity, in: host).id == key)
        #expect(session.canPerform(key))
        if role == .button { #expect(session.activate(key)) }
        else { #expect(session.perform(.increment, on: key)) }
        #expect(events == 1)
    }

    @Test(arguments: [false, true])
    func disableThenReenableCannotReviveRetainedKeys(semanticDisable: Bool) throws {
        let (host, entity) = fixture()
        let session = host.entityAccessibility
        let old = try entry(entity, in: host).id
        session.focus(old)
        var activations = 0
        let token = host.world.subscribe(to: InputEvents.Activated.self) { _ in activations += 1 }
        defer { token.cancel() }

        if semanticDisable {
            entity.components[AccessibilityComponent.self]?.isEnabled = false
            // Disabled semantics are still exposed to assistive reading.
            refresh(host)
            let disabled = try entry(entity, in: host)
            #expect(!disabled.region.component.isEnabled)
            #expect(!session.canPerform(disabled.id))
            #expect(!session.activate(disabled.id))
            entity.components[AccessibilityComponent.self]?.isEnabled = true
        } else {
            entity.isEnabled = false
            #expect(session.entries.isEmpty)
            entity.isEnabled = true
        }
        #expect(!session.activate(old))
        refresh(host)
        let fresh = try entry(entity, in: host).id
        #expect(fresh.entityID == old.entityID)
        #expect(fresh.generation != old.generation)
        #expect(session.focused == nil)
        #expect(!session.activate(old))
        #expect(activations == 0)
        #expect(session.activate(fresh))
        #expect(activations == 1)
    }

    @Test func semanticDisableAndReenableBetweenRefreshesStillInvalidatesTheKey() throws {
        let (host, entity) = fixture()
        let session = host.entityAccessibility
        let old = try entry(entity, in: host).id
        entity.components[AccessibilityComponent.self]?.isEnabled = false
        entity.components[AccessibilityComponent.self]?.isEnabled = true
        #expect(!session.canPerform(old))
        #expect(!session.activate(old))
        refresh(host)
        let fresh = try entry(entity, in: host).id
        #expect(fresh != old)
        #expect(session.activate(fresh))
    }

    @Test func pooledReuseKeepsTheObjectButRequiresANewAccessibilityKey() throws {
        let host = GameHost()
        host.updateSurfaceGeometry(GameSurfaceGeometry(size: CGSize(width: 400, height: 300)))
        let pool = try EntityPool(prefab: PrefabResource(root: item("Pooled")), scene: host.world, capacity: 1)
        let entity = try #require(try pool.acquire())
        refresh(host)
        let session = host.entityAccessibility
        let old = try entry(entity, in: host).id
        let node = try #require(host.renderer.node(for: entity))
        session.focus(old)
        #expect(try pool.release(entity))
        #expect(session.entries.isEmpty)
        #expect(session.focused == nil)
        let reused = try #require(try pool.acquire())
        #expect(reused === entity)
        #expect(host.renderer.node(for: reused) === node)
        #expect(!session.activate(old))
        refresh(host)
        let fresh = try entry(reused, in: host).id
        #expect(fresh.entityID == old.entityID && fresh.generation != old.generation)
        #expect(!session.activate(old))
        var recipients: [Entity] = []
        let token = host.world.subscribe(to: InputEvents.Activated.self) { recipients.append($0.entity) }
        defer { token.cancel() }
        #expect(session.activate(fresh))
        #expect(recipients.count == 1 && recipients.first === reused)
    }

    @Test func snapshotRestoreWithTheSameIDCannotRetargetAnOldKeyToANewObject() throws {
        let (host, entity) = fixture()
        let session = host.entityAccessibility
        let old = try entry(entity, in: host).id
        session.focus(old)
        let snapshot = try WorldSnapshot(data: host.world.snapshot().jsonData())
        host.world.restore(snapshot)
        let restored = try #require(host.world.entity(withID: entity.id))
        #expect(restored !== entity)
        #expect(entity.world == nil)
        #expect(restored.components[AccessibilityComponent.self] == entity.components[AccessibilityComponent.self])
        #expect(!session.activate(old))
        refresh(host)
        let fresh = try entry(restored, in: host).id
        #expect(fresh.entityID == old.entityID && fresh.generation != old.generation)
        #expect(session.focused == nil)
        var recipients: [Entity] = []
        let token = host.world.subscribe(to: InputEvents.Activated.self) { recipients.append($0.entity) }
        defer { token.cancel() }
        #expect(!session.activate(old))
        #expect(session.activate(fresh))
        #expect(recipients.count == 1 && recipients.first === restored)
    }

    @Test(arguments: ["visibility", "mask", "offscreen", "viewport-frame"])
    func retainedActionsRevalidatePresentationBeforeTheNextSessionRefresh(_ change: String) throws {
        let (host, entity) = fixture()
        let session = host.entityAccessibility
        let old = try entry(entity, in: host).id
        var events = 0
        let tokens = [
            host.world.subscribe(to: InputEvents.Activated.self) { _ in events += 1 },
            host.world.subscribe(to: AccessibilityEvents.ActionRequested.self) { _ in events += 1 }
        ]
        defer { tokens.forEach { $0.cancel() } }
        switch change {
        case "visibility": entity.components.set(VisibilityComponent(isVisible: false))
        case "mask": entity.components.set(MaskComponent(.empty))
        case "offscreen": entity.position = [1000, 1000]
        default: host.renderer.viewports = [.init(id: "main", frame: .init(x: 0, y: 0, width: 0.5, height: 1))]
        }
        // Flush displayed geometry, deliberately leave the proxy's retained key alone.
        host.renderer.flush()
        #expect(!session.canPerform(old))
        #expect(!session.activate(old))
        #expect(!session.perform(.custom("inspect"), on: old))
        #expect(events == 0)
        session.refresh()
        if change == "viewport-frame" {
            let fresh = try entry(entity, in: host).id
            #expect(fresh != old)
            #expect(session.activate(fresh))
            #expect(events == 1)
        } else { #expect(session.entries.isEmpty) }
    }

    @Test func visibleMovementUsesCurrentGeometryWithoutReplacingSemanticIdentity() throws {
        let (host, entity) = fixture()
        let session = host.entityAccessibility
        let old = try entry(entity, in: host)
        entity.position = [100, 50]
        host.renderer.flush()
        // A moved but still visible entity remains actionable before proxy refresh.
        #expect(session.activate(old.id))
        session.refresh()
        let moved = try entry(entity, in: host)
        #expect(moved.id == old.id)
        #expect(moved.region.frame != old.region.frame)
        #expect(moved.region.frame.contains(moved.region.activationPoint))
    }

    @Test func replacingCustomActionsRejectsOldIDsAndOldKeys() throws {
        let (host, entity) = fixture(.adjustable)
        let session = host.entityAccessibility
        let old = try entry(entity, in: host).id
        var requests: [AccessibilityEvents.ActionRequested.Action] = []
        let token = host.world.subscribe(to: AccessibilityEvents.ActionRequested.self) { requests.append($0.action) }
        defer { token.cancel() }
        #expect(session.perform(.custom("inspect"), on: old))
        entity.components[AccessibilityComponent.self]?.actions = [.init(id: "reset", label: "Reset")]
        #expect(!session.perform(.custom("inspect"), on: old))
        #expect(!session.perform(.custom("reset"), on: old))
        refresh(host)
        let fresh = try entry(entity, in: host).id
        #expect(fresh != old)
        #expect(!session.perform(.custom("inspect"), on: fresh))
        #expect(session.perform(.custom("reset"), on: fresh))
        #expect(session.perform(.increment, on: fresh))
        #expect(requests == [.custom("inspect"), .custom("reset"), .increment])
    }

    @Test func valueAndReadingMetadataUpdatesPreserveGenerationAndFocus() throws {
        let (host, entity) = fixture(.adjustable)
        let session = host.entityAccessibility
        let old = try entry(entity, in: host)
        var focusChanges: [Bool] = []
        let token = host.world.subscribe(to: AccessibilityEvents.FocusChanged.self) { focusChanges.append($0.isFocused) }
        defer { token.cancel() }
        session.focus(old.id)
        entity.components[AccessibilityComponent.self]?.label = "Volume"
        entity.components[AccessibilityComponent.self]?.value = "2"
        entity.components[AccessibilityComponent.self]?.hint = "Swipe to adjust"
        entity.components[AccessibilityComponent.self]?.isSelected = true
        entity.components[AccessibilityComponent.self]?.sortPriority = 10
        refresh(host)
        let updated = try entry(entity, in: host)
        #expect(updated.id == old.id)
        #expect(updated != old)
        #expect(updated.region.component.label == "Volume")
        #expect(updated.region.component.value == "2")
        #expect(updated.region.component.hint == "Swipe to adjust")
        #expect(updated.region.component.isSelected)
        #expect(updated.region.component.sortPriority == 10)
        session.focus(updated.id)
        refresh(host)
        #expect(session.focused == old.id)
        #expect(focusChanges == [true])
        #expect(session.perform(.increment, on: old.id))
    }

    @Test func hidingASemanticAncestorPrunesNestedItemsAndInvalidatesTheirKeys() throws {
        let (host, parent) = fixture()
        let child = item("Child")
        child.position = [90, 0]
        parent.addChild(child)
        refresh(host)
        let session = host.entityAccessibility
        let parentKey = try entry(parent, in: host).id
        let childKey = try entry(child, in: host).id
        session.focus(childKey)
        parent.components[AccessibilityComponent.self]?.isHidden = true
        #expect(!session.activate(parentKey))
        #expect(!session.activate(childKey))
        refresh(host)
        #expect(session.entries.isEmpty)
        #expect(session.focused == nil)
        parent.components[AccessibilityComponent.self]?.isHidden = false
        refresh(host)
        #expect(session.entries.count == 2)
        #expect(try entry(parent, in: host).id != parentKey)
        #expect(try entry(child, in: host).id != childKey)
        #expect(!session.activate(childKey))
        #expect(session.activate(try entry(child, in: host).id))
    }

    @Test func reentrantRefocusDuringLossDoesNotPublishDuplicateFocusGains() throws {
        let (host, a) = fixture()
        let b = item("B"); b.position = [90, 0]
        host.world.addEntity(b); refresh(host)
        let session = host.entityAccessibility
        let aKey = try entry(a, in: host).id, bKey = try entry(b, in: host).id
        var changes: [String] = []
        let token = host.world.subscribe(to: AccessibilityEvents.FocusChanged.self) { event in
            #expect(event.viewportID == "main")
            changes.append("\(event.entity.name):\(event.isFocused)")
            if event.entity === a && !event.isFocused { session.focus(bKey) }
        }
        defer { token.cancel() }
        session.focus(aKey); session.focus(aKey)
        session.focus(bKey); session.focus(bKey)
        #expect(changes == ["A:true", "A:false", "B:true"])
        #expect(session.focused == bKey)
    }

    @Test func removingTheNextEntityDuringFocusLossPreventsAStaleGain() throws {
        let (host, a) = fixture()
        let b = item("B"); b.position = [90, 0]
        host.world.addEntity(b); refresh(host)
        let session = host.entityAccessibility
        let aKey = try entry(a, in: host).id, bKey = try entry(b, in: host).id
        var changes: [String] = []
        let token = host.world.subscribe(to: AccessibilityEvents.FocusChanged.self) { event in
            changes.append("\(event.entity.name):\(event.isFocused)")
            if event.entity === a && !event.isFocused { b.removeFromParent() }
        }
        defer { token.cancel() }
        session.focus(aKey)
        session.focus(bKey)
        session.focus(bKey)
        #expect(changes == ["A:true", "A:false"])
        #expect(session.focused == nil)
        #expect(!session.entries.contains { $0.region.entity === b })
        #expect(!session.activate(bKey))
    }

    @Test(arguments: [false, true], [false, true])
    func removingFocusedItemsPublishesExactlyOneLoss(
        removeAncestor: Bool, duringFocusGain: Bool
    ) throws {
        let (host, entity) = fixture()
        let parent = Entity(name: "Container")
        host.world.addEntity(parent); parent.addChild(entity); refresh(host)
        let session = host.entityAccessibility
        let key = try entry(entity, in: host).id
        var changes: [Bool] = []
        let token = host.world.subscribe(to: AccessibilityEvents.FocusChanged.self) { event in
            #expect(event.entity === entity)
            #expect(event.viewportID == "main")
            changes.append(event.isFocused)
            if event.isFocused && duringFocusGain {
                if removeAncestor { parent.removeFromParent() } else { entity.removeFromParent() }
            }
        }
        defer { token.cancel() }
        session.focus(key)
        if !duringFocusGain {
            session.focus(key)
            if removeAncestor { parent.removeFromParent() } else { entity.removeFromParent() }
        }
        #expect(changes == [true, false])
        #expect(entity.world == nil)
        #expect(session.focused == nil)
        #expect(session.entries.isEmpty)
        #expect(!session.activate(key))
        // Retained proxy callbacks and repeated refreshes must not emit another loss or gain.
        session.focus(key); session.focus(nil)
        refresh(host); refresh(host); session.cancel()
        #expect(changes == [true, false])
    }
}
