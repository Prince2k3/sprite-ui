@_spi(Backend) import ECSCore
import Foundation
@testable import GameUI
@_spi(Backend) import SpriteBackend
import Testing

@MainActor @Suite struct EntityFocusTests {
    func fixture() -> (GameHost, Entity, Entity) {
        let host = GameHost()
        host.updateSurfaceGeometry(GameSurfaceGeometry(size: CGSize(width: 400, height: 300)))
        let a = Entity(name: "A", components: SpriteComponent(color: .cyan, size: [60, 60]), InputTargetComponent())
        let b = Entity(name: "B", components: SpriteComponent(color: .yellow, size: [60, 60]), InputTargetComponent())
        a.position.x = -60; b.position.x = 60
        host.world.addEntity(a); host.world.addEntity(b)
        return (host, a, b)
    }
    func key(_ entity: Entity) -> EntityFocusSession.Key { .init(entityID: entity.id, viewportID: "main") }
    func update(_ host: GameHost) { host.renderer.flush(); host.entityFocus.update(host.renderer.inputFocusRegions()) }

    @Test func focusEventsAreScopedAndActivationRequiresAPressReleasePair() {
        let (host, a, b) = fixture(); update(host)
        var changes: [String] = []; var activations = 0; var scoped = 0
        let focus = host.world.subscribe(to: InputEvents.FocusChanged.self) { changes.append("\($0.entity.name):\($0.isFocused)") }
        let activated = host.world.subscribe(to: InputEvents.Activated.self) { _ in activations += 1 }
        let entityOnly = host.world.subscribe(to: InputEvents.Activated.self, on: a) { _ in scoped += 1 }
        host.entityFocus.focus(key(a)); host.entityFocus.focus(key(a))
        #expect(!host.entityFocus.endActivation(key(a)))
        host.entityFocus.beginActivation(key(a)); #expect(host.entityFocus.endActivation(key(a)))
        #expect(!host.entityFocus.endActivation(key(a)))
        host.entityFocus.focus(key(b))
        host.entityFocus.beginActivation(key(b)); #expect(host.entityFocus.endActivation(key(b)))
        #expect(changes == ["A:true", "A:false", "B:true"])
        #expect(activations == 2 && scoped == 1)
        withExtendedLifetime([focus, activated, entityOnly]) {}
    }

    @Test func heldSelectNeverActivatesTheNewFocus() {
        let (host, a, b) = fixture(); update(host)
        host.entityFocus.focus(key(a)); host.entityFocus.beginActivation(key(a))
        host.entityFocus.focus(key(b))
        #expect(!host.entityFocus.endActivation(key(b)))
        #expect(!host.entityFocus.endActivation(key(a)))
    }

    @Test func cancellingAnUnrelatedProxyPreservesTheHeldActivation() {
        let (host, a, b) = fixture(); update(host)
        host.entityFocus.focus(key(a)); host.entityFocus.beginActivation(key(a))
        host.entityFocus.cancelActivation(for: key(b))
        #expect(host.entityFocus.endActivation(key(a)))
    }

    @Test func inputCancellationDuringFocusAcquisitionCannotPublishAStaleGain() {
        let (host, a, _) = fixture(); update(host)
        var changes: [Bool] = []
        let subscription = host.world.subscribe(to: InputEvents.FocusChanged.self) { changes.append($0.isFocused) }
        host.entityFocus.didChange = { if host.entityFocus.focusedEntity === a { a.removeFromParent() } }
        host.entityFocus.focus(key(a))
        #expect(changes.isEmpty)
        #expect(host.entityFocus.focusedEntity == nil)
        withExtendedLifetime(subscription) {}
    }

    @Test func cancellationPauseAndConfigurationChangesRejectHeldSelect() {
        let (host, a, _) = fixture(); update(host)
        host.entityFocus.focus(key(a)); host.entityFocus.beginActivation(key(a))
        host.entityFocus.cancelActivation(); #expect(!host.entityFocus.endActivation(key(a)))
        host.entityFocus.beginActivation(key(a)); host.world.isPaused = true
        #expect(!host.entityFocus.endActivation(key(a)))
        update(host); #expect(host.entityFocus.focusedEntity == nil)
        host.world.isPaused = false; update(host)
        host.entityFocus.focus(key(a)); host.entityFocus.beginActivation(key(a))
        a.components.set(InputTargetComponent(isEnabled: false))
        a.components.set(InputTargetComponent()) // Re-enabled before the next frame.
        #expect(!host.entityFocus.endActivation(key(a)))
        update(host); #expect(host.entityFocus.focusedEntity == nil)
    }

    @Test func activationLossReparentingAndReplacementInvalidateFocus() {
        let (host, a, _) = fixture(); update(host)
        host.entityFocus.focus(key(a)); host.entityFocus.beginActivation(key(a))
        a.isEnabled = false; a.isEnabled = true
        #expect(!host.entityFocus.endActivation(key(a)))
        update(host); host.entityFocus.focus(key(a)); host.entityFocus.beginActivation(key(a))
        let parent = Entity(); host.world.addEntity(parent); parent.addChild(a)
        #expect(!host.entityFocus.endActivation(key(a)))
        update(host); host.entityFocus.focus(key(a)); host.entityFocus.beginActivation(key(a))
        let snapshot = host.world.snapshot(); host.world.restore(snapshot); update(host)
        #expect(!host.entityFocus.endActivation(key(a)))
        #expect(host.entityFocus.focusedEntity == nil)
    }

    @Test func handlersMayRemoveOrRefocusTargetsWithoutDeliveringStaleGains() {
        let (host, a, b) = fixture(); update(host)
        var gains: [String] = []
        let token = host.world.subscribe(to: InputEvents.FocusChanged.self) { event in
            if event.isFocused { gains.append(event.entity.name) }
            else if event.entity === a { b.removeFromParent(); host.entityFocus.cancel() }
        }
        host.entityFocus.focus(key(a)); host.entityFocus.focus(key(b))
        #expect(gains == ["A"])
        #expect(host.entityFocus.focusedEntity == nil)
        withExtendedLifetime(token) {}
    }

    @Test func displayedGeometryIsRecheckedWhenSelectIsReleased() {
        let (host, a, _) = fixture(); update(host)
        host.entityFocus.focus(key(a)); host.entityFocus.beginActivation(key(a))
        a.position = [1000, 1000]; host.renderer.flush()
        #expect(!host.entityFocus.endActivation(key(a)))
    }

    @Test func invisibleExplicitCollidersCannotActivateBeforeTheNextFocusRefresh() {
        let (host, a, _) = fixture()
        a.components.set(CollisionComponent(shape: .rectangle(size: [60, 60])))
        update(host)
        host.entityFocus.focus(key(a)); host.entityFocus.beginActivation(key(a))
        a.components.set(RenderGroupComponent(opacity: 0)); host.renderer.flush()
        #expect(!host.entityFocus.endActivation(key(a)))
    }

    @Test func unavailablePresentationAndFocusOptOutCannotReceiveFocus() {
        let (host, a, _) = fixture(); update(host)
        a.components.set(InputTargetComponent(isFocusEnabled: false))
        host.entityFocus.focus(key(a)); #expect(host.entityFocus.focusedEntity == nil)
        a.components.set(InputTargetComponent()); update(host)
        host.stopPresentation(); host.entityFocus.focus(key(a))
        #expect(host.entityFocus.focusedEntity == nil)
    }
}
