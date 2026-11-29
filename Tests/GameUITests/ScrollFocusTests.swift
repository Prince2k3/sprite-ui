@_spi(Backend) import ECSCore
import Foundation
@testable import GameUI
@_spi(Backend) import SpriteBackend
import Testing

// Native TV acquisition is covered by the proxy adapter. These tests exercise
// the shared selection and activation policy without a UIKit focus environment.
#if !os(tvOS)
@MainActor @Suite struct ScrollFocusTests {
    private func fixture(scrollsToFocus: Bool = true) -> (GameHost, Entity, Entity, Entity) {
        let host = GameHost()
        host.updateSurfaceGeometry(.init(size: CGSize(width: 400, height: 300)))
        let container = Entity(name: "List", components:
            FocusGroupComponent(id: "list"),
            ScrollContainerComponent(size: [120, 60], contentSize: [120, 220],
                                     scrollsToFocusedEntity: scrollsToFocus))
        let first = Entity(name: "First", components:
            SpriteComponent(color: .cyan, size: [40, 40]),
            InputTargetComponent(focusOrder: 0, isDefaultFocus: true))
        let next = Entity(name: "Next", components:
            SpriteComponent(color: .cyan, size: [40, 40]),
            InputTargetComponent(focusOrder: 1))
        // Explicit content is centered in its 220-point bounds; the renderer
        // aligns its top with the 60-point viewport at offset zero.
        first.position = [0, 80]
        next.position = [0, -40]
        container.addChild(first)
        container.addChild(next)
        host.world.addEntity(container)
        host.renderer.flush()
        return (host, container, first, next)
    }

    private func isVisible(_ entity: Entity, in host: GameHost) -> Bool {
        host.renderer.inputFocusRegions().contains { $0.entity === entity && $0.viewportID == "main" }
    }

    private func offset(of container: Entity) -> SIMD2<Float> {
        container.components[ScrollContainerComponent.self]?.offset ?? .zero
    }

    private func addModal(to host: GameHost) -> (Entity, Entity) {
        let modal = Entity(name: "Dialog", components: FocusGroupComponent(id: "dialog", isModal: true))
        let confirm = Entity(name: "Confirm", components:
            SpriteComponent(color: .cyan, size: [40, 40]), InputTargetComponent(isDefaultFocus: true))
        confirm.position = [100, 80]
        modal.addChild(confirm)
        host.world.addEntity(modal)
        host.renderer.flush()
        return (modal, confirm)
    }

    @Test func nextRevealsBeforeFocusAndOnlyVisibleTargetsCanActivate() throws {
        let (host, container, first, next) = fixture()
        let controller = EntityFocusController()
        try #require(isVisible(first, in: host))
        try #require(!isVisible(next, in: host))
        try #require(host.renderer.navigationFocusRegions().contains { $0.entity === next })
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        let nextKey = EntityFocusSession.Key(entityID: next.id, viewportID: "main")
        #expect(!host.entityFocus.isEligible(nextKey))
        host.entityFocus.focus(nextKey)
        #expect(host.entityFocus.focusedEntity == nil)
        host.entityFocus.beginActivation(nextKey)
        #expect(!host.entityFocus.endActivation(nextKey))
        try #require(controller.requestFocus(on: first))
        var activated: [Entity] = []
        var gainedWhileVisible = false
        let tokens = [
            host.world.subscribe(to: InputEvents.Activated.self) { activated.append($0.entity) },
            host.world.subscribe(to: InputEvents.FocusChanged.self) { event in
                if event.entity === next && event.isFocused {
                    gainedWhileVisible = isVisible(next, in: host) && host.entityFocus.isEligible(nextKey)
                }
            }
        ]
        defer { tokens.forEach { $0.cancel() } }
        let modelPosition = next.position
        try #require(controller.move(.next))
        #expect(offset(of: container).y > 0)
        #expect(next.position == modelPosition)
        #expect(gainedWhileVisible && isVisible(next, in: host))
        #expect(controller.focusedEntity === next)
        #expect(activated.isEmpty)
        #expect(controller.activateFocusedEntity())
        #expect(activated.count == 1 && activated.first === next)
    }

    @Test(arguments: [false, true])
    func explicitAndDefaultRequestsRevealOffscreenTargets(useDefault: Bool) throws {
        let (host, container, _, next) = fixture()
        let controller = EntityFocusController()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        if useDefault {
            // Give the offscreen item precedence over the initial default.
            next.components.set(InputTargetComponent(focusOrder: -1, isDefaultFocus: true))
            host.renderer.flush()
            #expect(controller.requestDefaultFocus(inGroup: "list"))
        } else {
            #expect(controller.requestFocus(on: next))
        }
        #expect(offset(of: container).y > 0)
        #expect(controller.focusedEntity === next && isVisible(next, in: host))
    }

    @Test func modalRejectsBackgroundRevealWithoutChangingScroll() throws {
        let (host, container, _, next) = fixture()
        let controller = EntityFocusController()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        let (_, confirm) = addModal(to: host)
        controller.refresh()
        try #require(controller.focusedEntity === confirm)
        let before = offset(of: container)
        #expect(!controller.requestFocus(on: next))
        #expect(!controller.requestDefaultFocus(inGroup: "list"))
        #expect(!controller.requestNavigationFocus(.init(entityID: next.id, viewportID: "main")))
        _ = controller.move(.down)
        #expect(offset(of: container) == before)
        #expect(!isVisible(next, in: host))
        #expect(controller.focusedEntity === confirm)
    }

    @Test func removedAndDisabledNavigationRequestsCannotScrollOrAcquireFocus() throws {
        let (host, container, first, next) = fixture()
        let controller = EntityFocusController()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        try #require(controller.requestFocus(on: first))
        let stale = try #require(controller.navigationDestination(from: host.entityFocus.focusedKey, direction: .next))
        let before = offset(of: container)
        next.components.set(InputTargetComponent(isEnabled: false))
        #expect(!controller.requestNavigationFocus(stale))
        #expect(offset(of: container) == before)
        next.components.set(InputTargetComponent(focusOrder: 1))
        host.renderer.flush()
        host.world.removeEntity(next)
        #expect(!controller.requestNavigationFocus(stale))
        #expect(!controller.requestFocus(on: next))
        #expect(offset(of: container) == before)
        #expect(controller.focusedEntity === first)
    }

    @Test func revealOptOutKeepsOffscreenNavigationIneligibleForActivation() throws {
        let (host, container, first, next) = fixture(scrollsToFocus: false)
        let controller = EntityFocusController()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        try #require(controller.requestFocus(on: first))
        #expect(!controller.move(.next))
        #expect(!controller.requestFocus(on: next))
        #expect(offset(of: container) == .zero)
        #expect(controller.focusedEntity === first)
        #expect(!host.entityFocus.isEligible(.init(entityID: next.id, viewportID: "main")))
    }

    @Test func clearingFocusFromScrollInducedLossRejectsTheInFlightReveal() throws {
        let (host, _, first, next) = fixture()
        let controller = EntityFocusController()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        try #require(controller.requestFocus(on: first))
        let token = host.world.subscribe(to: InputEvents.FocusChanged.self) { event in
            if event.entity === first && !event.isFocused { controller.clearFocus() }
        }
        defer { token.cancel() }
        #expect(!controller.requestFocus(on: next))
        #expect(controller.focusedEntity == nil)
        #expect(!controller.activateFocusedEntity())
        token.cancel()
        #expect(controller.requestFocus(on: next))
    }

    @Test(arguments: [false, true])
    func nativeFocusCallbackRevalidatesRemovedOrReclippedTargets(remove: Bool) throws {
        let (host, container, first, next) = fixture()
        let controller = EntityFocusController()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        try #require(controller.requestFocus(on: first))
        controller.requestKeyboardFocus = {
            controller.requestKeyboardFocus = nil
            if remove { host.world.removeEntity(next) }
            else { _ = host.renderer.scroll(container, by: [0, -220]) }
        }
        #expect(!controller.requestFocus(on: next))
        #expect(controller.focusedEntity !== next)
        #expect(!host.entityFocus.isEligible(.init(entityID: next.id, viewportID: "main")))
    }

    @Test func scrollingASelectedTargetOutOfTheClipCancelsHeldActivation() throws {
        let (host, container, first, next) = fixture()
        let controller = EntityFocusController()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        try #require(controller.requestFocus(on: first))
        var activations = 0
        let token = host.world.subscribe(to: InputEvents.Activated.self) { _ in activations += 1 }
        defer { token.cancel() }
        controller.beginNativeActivation()
        try #require(host.renderer.scroll(container, by: [0, 120]))
        try #require(!isVisible(first, in: host))
        controller.refresh()
        #expect(!controller.endNativeActivation())
        #expect(activations == 0)
        #expect(!isVisible(first, in: host))
        try #require(controller.requestFocus(on: next))
        #expect(!controller.endNativeActivation())
        #expect(controller.activateFocusedEntity())
        #expect(activations == 1)
    }

    @Test func scrollingBehindAModalPreservesTheSavedNondefaultTarget() throws {
        let (host, container, _, next) = fixture()
        let controller = EntityFocusController()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        try #require(controller.requestFocus(on: next))
        let (modal, confirm) = addModal(to: host)
        controller.refresh()
        try #require(controller.focusedEntity === confirm)
        try #require(host.renderer.scroll(container, by: [0, -220]))
        controller.refresh()
        try #require(!isVisible(next, in: host))
        #expect(controller.focusedEntity === confirm)
        modal.isEnabled = false
        host.renderer.flush()
        controller.refresh()
        #expect(controller.focusedEntity === next)
        #expect(isVisible(next, in: host))
        #expect(offset(of: container).y > 0)
    }
}
#endif
