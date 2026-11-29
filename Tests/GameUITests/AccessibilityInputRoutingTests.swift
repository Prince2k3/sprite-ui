import ECSCore
import Foundation
@testable import GameUI
import SpriteBackend
import Testing

@MainActor @Suite struct AccessibilityInputRoutingTests {
    func fixture() -> (GameHost, Entity, InputController, GameInputSession, InputAction) {
        let host = GameHost()
        host.updateSurfaceGeometry(.init(size: CGSize(width: 400, height: 300)))
        let entity = Entity(components: SpriteComponent(color: .cyan, size: [60, 60]),
            AccessibilityComponent(label: "Launch", role: .button))
        host.world.addEntity(entity); host.renderer.flush(); host.entityAccessibility.refresh()
        let fire = InputAction("fire")
        let input = InputController(contexts: [.init(name: "Play", bindings: [.init(fire, control: .key("space"))])])
        let native = GameInputSession()
        native.configure(input, hub: nil)
        native.bind([.init(id: host.inputHostID, host: host)])
        native.availability = .init(visible: true, focused: true, sceneActive: true, scopeActive: true, windowActive: true)
        native.refresh()
        return (host, entity, input, native, fire)
    }

    @Test func assistiveControlFocusCancelsGameplayBindingsWithoutSynthesizingAPointer() throws {
        let (host, entity, input, native, fire) = fixture()
        defer { native.stop() }
        let key = try #require(host.entityAccessibility.entries.first?.id)
        #expect(native.router.key("space", pressed: true))
        #expect(input.value(for: fire).isPressed)
        host.entityAccessibility.focus(key)
        #expect(host.entityAccessibility.ownsInteraction)
        #expect(!native.router.isActive && !input.value(for: fire).isPressed)
        #expect(!native.router.key("space", pressed: true))
        var activations = 0
        let token = host.world.subscribe(to: InputEvents.Activated.self, on: entity) { _ in activations += 1 }
        #expect(host.entityAccessibility.activate(key))
        #expect(activations == 1 && host.inputContacts.isEmpty)
        host.entityAccessibility.focus(nil)
        #expect(native.router.isActive)
        withExtendedLifetime(token) {}
    }

    @Test func cancellationCallbacksCannotPublishAnUnannouncedFocusGain() throws {
        let (host, entity, input, native, fire) = fixture()
        defer { native.stop() }
        let key = try #require(host.entityAccessibility.entries.first?.id)
        var focusChanges: [Bool] = []
        let focus = host.world.subscribe(to: AccessibilityEvents.FocusChanged.self) { focusChanges.append($0.isFocused) }
        let action = input.observe(action: fire) { event in
            if event.phase == .cancelled { entity.removeFromParent() }
        }
        #expect(native.router.key("space", pressed: true))
        host.entityAccessibility.focus(key)
        #expect(entity.world == nil)
        #expect(host.entityAccessibility.focused == nil)
        #expect(focusChanges.isEmpty)
        withExtendedLifetime((focus, action)) {}
    }
}
