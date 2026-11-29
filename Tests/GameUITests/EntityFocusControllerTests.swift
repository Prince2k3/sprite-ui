@_spi(Backend) import ECSCore
import Foundation
@testable import GameUI
@_spi(Backend) import SpriteBackend
import Testing

// TV selection requires UIKit focus proxies; these exercise the shared controller
// through its headless selection path on the other supported platforms.
#if !os(tvOS)
@MainActor @Suite struct EntityFocusControllerTests {
    private func fixture() -> GameHost {
        let host = GameHost()
        host.updateSurfaceGeometry(.init(size: CGSize(width: 400, height: 300)))
        return host
    }

    @discardableResult
    private func addSprite(_ name: String, to host: GameHost,
                           at position: SIMD2<Float> = .zero,
                           target: InputTargetComponent = .init(), parent: Entity? = nil) -> Entity {
        let entity = Entity(name: name, components:
            SpriteComponent(color: .cyan, size: [40, 40]), target)
        entity.position = position
        if let parent { parent.addChild(entity) } else { host.world.addEntity(entity) }
        return entity
    }

    @discardableResult
    private func group(_ id: String, in host: GameHost, modal: Bool = false,
                       wraps: Bool = false, parent: Entity? = nil) -> Entity {
        let entity = Entity(name: id, components:
            FocusGroupComponent(id: id, isModal: modal, wrapsNavigation: wraps))
        if let parent { parent.addChild(entity) } else { host.world.addEntity(entity) }
        return entity
    }

    private func refresh(_ host: GameHost, _ controller: EntityFocusController) {
        host.renderer.flush()
        controller.refresh()
    }

    @Test func nonwrappingSubgroupsDoNotTrapNavigationInsideAModal() throws {
        let host = fixture(), controller = EntityFocusController()
        let modal = group("modal", in: host, modal: true)
        let firstGroup = group("first", in: host, parent: modal)
        let secondGroup = group("second", in: host, parent: modal)
        let first = addSprite("First", to: host, at: [-70, 0], parent: firstGroup)
        let second = addSprite("Second", to: host, at: [70, 0], parent: secondGroup)
        host.renderer.flush()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        #expect(controller.requestFocus(on: first))
        #expect(controller.move(.next))
        #expect(controller.focusedEntity === second)
        #expect(controller.move(.next))
        #expect(controller.focusedEntity === first)
    }

    @Test func attachingToAnEmptyHostSelectsALaterAsynchronouslyAddedDefault() async throws {
        let host = fixture(), controller = EntityFocusController()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        #expect(controller.focusedEntity == nil)
        controller.refresh()
        let addition = Task { @MainActor in
            addSprite("Late default", to: host, target: .init(isDefaultFocus: true))
        }
        let target = await addition.value
        refresh(host, controller)
        #expect(controller.focusedEntity === target)
        #expect(controller.focusedViewportID == "main")
    }

    @Test func closingNestedModalsRestoresNondefaultItemFourThenThePreviousBackgroundItem() throws {
        let host = fixture(), controller = EntityFocusController()
        let first = addSprite("Default", to: host, at: [-140, 80], target: .init(isDefaultFocus: true))
        let previous = addSprite("Previous", to: host, at: [140, 80])
        host.renderer.flush()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        #expect(controller.focusedEntity === first)
        try #require(controller.requestFocus(on: previous))

        let outer = group("outer", in: host, modal: true)
        let outerDefault = addSprite("Item 1", to: host, at: [-120, 0],
                                     target: .init(focusOrder: 1, isDefaultFocus: true), parent: outer)
        let itemFour = addSprite("Item 4", to: host, at: [120, 0],
                                target: .init(focusOrder: 4), parent: outer)
        refresh(host, controller)
        #expect(controller.focusedEntity === outerDefault)
        #expect(!controller.requestFocus(on: previous))
        try #require(controller.requestFocus(on: itemFour))

        let inner = group("inner", in: host, modal: true, parent: outer)
        let innerDefault = addSprite("Confirm", to: host, at: [0, -80],
                                    target: .init(isDefaultFocus: true), parent: inner)
        refresh(host, controller)
        #expect(controller.focusedEntity === innerDefault)
        #expect(!controller.requestFocus(on: itemFour))
        inner.isEnabled = false
        refresh(host, controller)
        #expect(controller.focusedEntity === itemFour)
        outer.isEnabled = false
        refresh(host, controller)
        #expect(controller.focusedEntity === previous)
    }

    @Test func sameIDSnapshotReplacementCannotRestoreStaleNestedModalHistory() throws {
        let host = fixture(), controller = EntityFocusController()
        let fallback = addSprite("Default", to: host, at: [-140, 80], target: .init(isDefaultFocus: true))
        let previous = addSprite("Previous", to: host, at: [140, 80])
        host.renderer.flush()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        try #require(controller.requestFocus(on: previous))
        let outer = group("outer", in: host, modal: true)
        let outerDefault = addSprite("Item 1", to: host, at: [-120, 0],
                                     target: .init(isDefaultFocus: true), parent: outer)
        let itemFour = addSprite("Item 4", to: host, at: [120, 0], parent: outer)
        refresh(host, controller)
        try #require(controller.requestFocus(on: itemFour))
        let inner = group("inner", in: host, modal: true, parent: outer)
        addSprite("Confirm", to: host, at: [0, -80], parent: inner)
        refresh(host, controller)

        let snapshot = host.world.snapshot()
        host.world.restore(snapshot)
        let newOuter = try #require(host.world.entity(withID: outer.id))
        let newInner = try #require(host.world.entity(withID: inner.id))
        let newDefault = try #require(host.world.entity(withID: outerDefault.id))
        let newFallback = try #require(host.world.entity(withID: fallback.id))
        #expect(newOuter !== outer && newInner !== inner)
        #expect(newDefault !== outerDefault && newFallback !== fallback)
        refresh(host, controller)
        newInner.isEnabled = false
        refresh(host, controller)
        #expect(controller.focusedEntity === newDefault)
        #expect(controller.focusedEntity !== itemFour)
        newOuter.isEnabled = false
        refresh(host, controller)
        #expect(controller.focusedEntity === newFallback)
        #expect(controller.focusedEntity !== previous)
    }

    @Test func detachRejectsReentrantFocusRequestsFromTheFocusLossHandler() throws {
        let host = fixture(), controller = EntityFocusController()
        let a = addSprite("A", to: host, at: [-80, 0])
        let b = addSprite("B", to: host, at: [80, 0])
        host.renderer.flush()
        try #require(controller.attach(to: host))
        try #require(controller.requestFocus(on: a))
        var requests: [Bool] = []
        let token = host.world.subscribe(to: InputEvents.FocusChanged.self) { event in
            if !event.isFocused { requests.append(controller.requestFocus(on: b)) }
        }
        defer { token.cancel() }
        controller.detach(from: host)
        #expect(requests == [false])
        #expect(host.entityFocus.focusedKey == nil)
        #expect(host.entityFocus.focusedEntity == nil)
        #expect(controller.focusedEntity == nil)
        #expect(controller.focusedViewportID == nil)
        #expect(controller.focusFrame == nil)
        #expect(host.focusNavigation == nil)
        #expect(host.focusNavigationState.controller == nil)
    }

    @Test func heldActivationCannotActivateASameIDSnapshotReplacement() throws {
        let host = fixture(), controller = EntityFocusController()
        let original = addSprite("Target", to: host)
        host.renderer.flush()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        try #require(controller.requestFocus(on: original))
        var activations: [InputEvents.Activated] = []
        let token = host.world.subscribe(to: InputEvents.Activated.self) { activations.append($0) }
        defer { token.cancel() }
        controller.beginNativeActivation()
        let snapshot = host.world.snapshot()
        host.world.restore(snapshot)
        let replacement = try #require(host.world.entity(withID: original.id))
        #expect(replacement !== original && replacement.id == original.id)
        refresh(host, controller)
        try #require(controller.requestFocus(on: replacement))
        #expect(!controller.endNativeActivation())
        #expect(activations.isEmpty)
        #expect(controller.activateFocusedEntity())
        #expect(activations.count == 1)
        #expect(activations.first?.entity === replacement)
        #expect(activations.first?.viewportID == "main")
    }

    @Test func disablingAndReenablingAGroupBetweenFramesInvalidatesHeldActivation() throws {
        let host = fixture(), controller = EntityFocusController()
        let menu = group("menu", in: host)
        let target = addSprite("Target", to: host, parent: menu)
        host.renderer.flush()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        try #require(controller.requestFocus(on: target))
        var activations = 0
        let token = host.world.subscribe(to: InputEvents.Activated.self) { _ in activations += 1 }
        defer { token.cancel() }
        controller.beginNativeActivation()
        // No controller refresh between these edits: revision stamps must catch it.
        menu.components[FocusGroupComponent.self]?.isEnabled = false
        menu.components[FocusGroupComponent.self]?.isEnabled = true
        #expect(!controller.endNativeActivation())
        #expect(activations == 0)
        refresh(host, controller)
        try #require(controller.requestFocus(on: target))
        #expect(controller.activateFocusedEntity())
        #expect(activations == 1)
    }

    @Test func requestsDefaultsAndMovesUseLiveTargetsAndExplicitOrder() throws {
        let host = fixture(), controller = EntityFocusController()
        let left = addSprite("Left", to: host, at: [-100, 0], target: .init(focusOrder: 2))
        let right = addSprite("Right", to: host, at: [100, 0], target: .init(focusOrder: 1))
        let preferred = addSprite("Default", to: host, at: [0, 80],
                                  target: .init(focusOrder: 3, isDefaultFocus: true))
        #expect(!controller.requestFocus(on: left))
        host.renderer.flush()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        #expect(controller.focusedEntity === preferred)
        controller.clearFocus()
        controller.refresh()
        #expect(controller.focusedEntity == nil)
        var changes: [String] = []
        let token = host.world.subscribe(to: InputEvents.FocusChanged.self) {
            changes.append("\($0.entity.name):\($0.isFocused)")
        }
        defer { token.cancel() }
        try #require(controller.requestFocus(on: right))
        #expect(controller.requestFocus(on: right))
        #expect(changes == ["Right:true"])
        #expect(controller.move(.next))
        #expect(controller.focusedEntity === left)
        #expect(changes == ["Right:true", "Right:false", "Left:true"])
        #expect(controller.move(.previous))
        #expect(controller.focusedEntity === right)
        #expect(!controller.move(.previous))
        try #require(controller.requestFocus(on: left))
        #expect(controller.move(.right))
        #expect(controller.focusedEntity === right)
        #expect(controller.requestDefaultFocus())
        #expect(controller.focusedEntity === preferred)
        #expect(!controller.requestFocus(on: Entity()))
        #expect(!controller.requestFocus(on: left, inViewport: "missing"))
        #expect(controller.focusedEntity === preferred)
    }

    @Test(arguments: [false, true])
    func groupDefaultsAndWrappingStayWithinTheirConfiguredBoundary(wraps: Bool) throws {
        let host = fixture(), controller = EntityFocusController()
        let menu = group("menu", in: host, wraps: wraps)
        let first = addSprite("First", to: host, at: [-100, 0],
                              target: .init(focusOrder: 1), parent: menu)
        let last = addSprite("Last", to: host, at: [0, 0],
                             target: .init(focusOrder: 2, isDefaultFocus: true), parent: menu)
        let outside = addSprite("Outside", to: host, at: [100, 0], target: .init(focusOrder: 3))
        host.renderer.flush()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        try #require(controller.requestDefaultFocus(inGroup: "menu"))
        #expect(controller.focusedEntity === last)
        #expect(controller.move(.next))
        #expect(controller.focusedEntity === (wraps ? first : outside))
        try #require(controller.requestFocus(on: first))
        #expect(controller.move(.previous) == wraps)
        #expect(controller.focusedEntity === (wraps ? last : first))
        #expect(!controller.requestDefaultFocus(inGroup: "missing"))
        group("menu", in: host)
        refresh(host, controller)
        #expect(!controller.requestDefaultFocus(inGroup: "menu"))
    }

    @Test func disabledAncestorGroupsAndFocusOptOutPruneNavigationButPreservePointerTargets() throws {
        let host = fixture(), controller = EntityFocusController()
        let menu = group("menu", in: host)
        let nested = group("nested", in: host, parent: menu)
        let target = addSprite("Target", to: host, at: [-100, 0], parent: nested)
        let pointerOnly = addSprite("Pointer only", to: host,
                                    target: .init(isFocusEnabled: false, focusOrder: -10, isDefaultFocus: true))
        let fallback = addSprite("Fallback", to: host, at: [100, 0])
        target.components.set(AccessibilityComponent(label: "Target", role: .button))
        host.renderer.flush()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        try #require(controller.requestFocus(on: target))
        #expect(!controller.requestFocus(on: pointerOnly))
        menu.components[FocusGroupComponent.self]?.isEnabled = false
        refresh(host, controller)
        #expect(controller.focusedEntity === fallback)
        #expect(!controller.requestFocus(on: target))
        #expect(!controller.requestDefaultFocus(inGroup: "nested"))
        #expect(!controller.move(.next))
        #expect(host.renderer.inputTarget(at: CGPoint(x: -100, y: 0)) === target)
        #expect(host.renderer.inputTarget(at: .zero) === pointerOnly)
        host.entityAccessibility.refresh()
        let key = try #require(host.entityAccessibility.entries.first { $0.region.entity === target }?.id)
        #expect(host.entityAccessibility.canPerform(key))
        menu.components[FocusGroupComponent.self]?.isEnabled = true
        refresh(host, controller)
        #expect(controller.requestFocus(on: target))
    }

    @Test func emptyModalBlocksUnderlyingFocusAndRoutesCancellationToItsGroup() throws {
        let host = fixture(), controller = EntityFocusController()
        let background = addSprite("Background", to: host)
        host.renderer.flush()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        let modal = group("empty-dialog", in: host, modal: true)
        refresh(host, controller)
        #expect(controller.focusedEntity == nil)
        #expect(!controller.requestFocus(on: background))
        #expect(!controller.requestDefaultFocus())
        #expect(!controller.move(.next))
        #expect(!controller.activateFocusedEntity())
        var requests: [InputEvents.CancelRequested] = []
        var scoped = 0
        var backgroundRequests = 0
        let tokens = [
            host.world.subscribe(to: InputEvents.CancelRequested.self) { requests.append($0) },
            host.world.subscribe(to: InputEvents.CancelRequested.self, on: modal) { _ in scoped += 1 },
            host.world.subscribe(to: InputEvents.CancelRequested.self, on: background) { _ in backgroundRequests += 1 }
        ]
        defer { tokens.forEach { $0.cancel() } }
        #expect(controller.cancel())
        #expect(requests.count == 1 && scoped == 1 && backgroundRequests == 0)
        #expect(requests.first?.entity == nil)
        #expect(requests.first?.group === modal)
        #expect(requests.first?.viewportID == nil)
        #expect(modal.isEnabled && modal.components[FocusGroupComponent.self]?.isModal == true)
        #expect(!controller.requestFocus(on: background))
        modal.isEnabled = false
        refresh(host, controller)
        #expect(controller.focusedEntity === background)
    }

    @Test func cancelHandlerReceivesTheFocusedModalContextWithoutAutomaticDismissal() throws {
        let host = fixture(), controller = EntityFocusController()
        let background = addSprite("Background", to: host, at: [-100, 0])
        host.renderer.flush()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        let modal = group("dialog", in: host, modal: true)
        let button = addSprite("Close", to: host, at: [100, 0], parent: modal)
        refresh(host, controller)
        var requests: [InputEvents.CancelRequested] = []
        let token = host.world.subscribe(to: InputEvents.CancelRequested.self, on: button) { requests.append($0) }
        defer { token.cancel() }
        #expect(controller.cancel())
        #expect(requests.count == 1)
        #expect(requests.first?.entity === button)
        #expect(requests.first?.group === modal)
        #expect(requests.first?.viewportID == "main")
        #expect(modal.isActive && controller.focusedEntity === button)
        #expect(!controller.requestFocus(on: background))
        modal.components[FocusGroupComponent.self]?.isModal = false
        refresh(host, controller)
        #expect(controller.focusedEntity === background)
    }

    @Test func programmaticNavigationDoesNotRequireNativeFocusButHonorsPresentationState() throws {
        let host = fixture(), controller = EntityFocusController()
        let target = addSprite("Target", to: host)
        host.renderer.flush()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        controller.setNativeFocus(false)
        #expect(!controller.acceptsNativeInput)
        #expect(controller.requestFocus(on: target))
        #expect(controller.activateFocusedEntity())
        controller.setPresentationActive(false)
        #expect(controller.focusedEntity == nil)
        #expect(!controller.requestFocus(on: target))
        #expect(!controller.activateFocusedEntity())
        controller.setPresentationActive(true)
        #expect(controller.requestFocus(on: target))
        host.setPresentationAppActive(false)
        #expect(!controller.requestDefaultFocus())
        #expect(!controller.cancel())
        host.setPresentationAppActive(true)
        #expect(controller.requestFocus(on: target))
        controller.isEnabled = false
        #expect(controller.focusedEntity == nil)
        #expect(!controller.move(.next))
        controller.isEnabled = true
        #expect(controller.requestFocus(on: target))
    }

    @Test func assistiveFocusRemainsIndependentAndInteractiveAssistiveFocusBlocksControllerActions() throws {
        let host = fixture(), controller = EntityFocusController()
        let a = addSprite("A", to: host, at: [-100, 0])
        let b = addSprite("B", to: host, at: [100, 0])
        a.components.set(AccessibilityComponent(label: "Status", role: .text))
        b.components.set(AccessibilityComponent(label: "Button", role: .button))
        host.renderer.flush()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        host.entityAccessibility.refresh()
        let textKey = try #require(host.entityAccessibility.entries.first { $0.region.entity === a }?.id)
        let buttonKey = try #require(host.entityAccessibility.entries.first { $0.region.entity === b }?.id)
        host.entityAccessibility.focus(textKey)
        #expect(!host.entityAccessibility.ownsInteraction)
        try #require(controller.requestFocus(on: b))
        #expect(host.entityAccessibility.focused == textKey)
        controller.clearFocus()
        #expect(host.entityAccessibility.focused == textKey)
        host.entityAccessibility.focus(buttonKey)
        #expect(host.entityAccessibility.ownsInteraction)
        #expect(!controller.requestFocus(on: a))
        #expect(!controller.requestDefaultFocus())
        #expect(!controller.move(.next))
        #expect(!controller.activateFocusedEntity())
        #expect(!controller.cancel())
        #expect(host.entityAccessibility.focused == buttonKey)
        #expect(host.entityAccessibility.activate(buttonKey))
        host.entityAccessibility.focus(nil)
        #expect(controller.requestFocus(on: a))
        #expect(controller.activateFocusedEntity())
    }

    @Test func oneControllerAndOneHostRejectConflictingAttachmentsAndIgnoreUnrelatedDetach() throws {
        let first = fixture(), second = fixture()
        let controller = EntityFocusController(), competitor = EntityFocusController()
        let target = addSprite("Target", to: first)
        first.renderer.flush()
        try #require(controller.attach(to: first))
        defer { controller.detach(from: first); controller.detach(from: second) }
        #expect(first.focusNavigation === controller)
        #expect(first.focusNavigationState.controller === controller)
        #expect(controller.attach(to: first))
        #expect(!controller.attach(to: second))
        #expect(!competitor.attach(to: first))
        controller.detach(from: second)
        #expect(first.focusNavigation === controller)
        #expect(controller.requestFocus(on: target))
        #expect(second.focusNavigation == nil)
        controller.detach(from: first)
        #expect(first.focusNavigationState.controller == nil)
        try #require(controller.attach(to: second))
        controller.setPresentationActive(true)
        #expect(second.focusNavigation === controller)
    }

#if !os(watchOS)
    @Test func viewportRequestsStayInTheirPaneAndSurfaceResizeInvalidatesHeldActivation() throws {
        let host = fixture(), controller = EntityFocusController()
        let camera = Entity(components: CameraComponent())
        host.world.addEntity(camera)
        let target = addSprite("Shared", to: host)
        host.configureViewports([
            .init(id: "left", camera: camera.id, frame: .init(x: 0, y: 0, width: 0.5, height: 1)),
            .init(id: "right", camera: camera.id, frame: .init(x: 0.5, y: 0, width: 0.5, height: 1))
        ])
        host.renderer.flush()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        try #require(controller.requestFocus(on: target, inViewport: "right"))
        let oldFrame = try #require(controller.focusFrame)
        #expect(controller.focusedViewportID == "right")
        #expect(oldFrame.midX > 200)
        #expect(!controller.move(.next))
        #expect(controller.focusedViewportID == "right")
        controller.beginNativeActivation()
        host.updateSurfaceGeometry(.init(size: CGSize(width: 800, height: 400)))
        refresh(host, controller)
        try #require(controller.requestFocus(on: target, inViewport: "right"))
        #expect(!controller.endNativeActivation())
        let resizedFrame = try #require(controller.focusFrame)
        #expect(resizedFrame != oldFrame && resizedFrame.midX > 400)
        let region = try #require(host.renderer.inputFocusRegions().first {
            $0.entity === target && $0.viewportID == "right"
        })
        #expect(resizedFrame == region.frame)
        #expect(controller.activateFocusedEntity())
        #expect(controller.requestFocus(on: target, inViewport: "left"))
        #expect(controller.focusedViewportID == "left")
    }

    @Test func detachingReleasesTheNativeInputLeaseAndRestoresGameplay() throws {
        let host = fixture(), controller = EntityFocusController()
        let target = addSprite("Target", to: host)
        host.renderer.flush()
        let fire = InputAction("fire")
        let gameplay = InputController(contexts: [.init(name: "Play", bindings: [
            .init(fire, control: .key("space"))
        ])])
        let native = GameInputSession()
        native.configure(gameplay, hub: nil)
        native.bind([.init(id: host.inputHostID, host: host)])
        native.availability = .init(visible: true, focused: true, sceneActive: true,
                                    scopeActive: true, windowActive: true)
        native.refresh()
        defer { controller.detach(from: host); native.stop() }
        try #require(native.router.key("space", pressed: true))
        #expect(gameplay.value(for: fire).isPressed)
        controller.setNativeFocus(true)
        try #require(controller.attach(to: host))
        #expect(controller.requestFocus(on: target))
        #expect(controller.ownsInteraction)
        #expect(!native.router.isActive)
        #expect(!gameplay.value(for: fire).isPressed)
        #expect(!native.router.key("space", pressed: true))
        controller.detach(from: host)
        #expect(host.focusNavigationState.controller == nil)
        #expect(host.entityFocus.focusedKey == nil)
        #expect(!controller.ownsInteraction)
        #expect(native.router.isActive)
        _ = native.router.key("space", pressed: false)
        #expect(native.router.key("space", pressed: true))
        #expect(gameplay.value(for: fire).isPressed)
    }
#endif

    @Test func modalPolicyRejectsRetainedBackgroundAccessibilityActionsBeforeRefresh() throws {
        let host = fixture(), controller = EntityFocusController()
        let background = addSprite("Background", to: host, at: [-100, 0])
        background.components.set(AccessibilityComponent(label: "Background", role: .button,
            actions: [.init(id: "inspect", label: "Inspect")]))
        host.renderer.flush()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        host.entityAccessibility.refresh()
        let oldKey = try #require(host.entityAccessibility.entries.first { $0.region.entity === background }?.id)
        var activated: [Entity] = []
        var customActions = 0
        let tokens = [
            host.world.subscribe(to: InputEvents.Activated.self) { activated.append($0.entity) },
            host.world.subscribe(to: AccessibilityEvents.ActionRequested.self) { _ in customActions += 1 }
        ]
        defer { tokens.forEach { $0.cancel() } }
        #expect(host.entityAccessibility.activate(oldKey))
        #expect(activated.count == 1)
        activated.removeAll()
        let modal = group("dialog", in: host, modal: true)
        let button = addSprite("Confirm", to: host, at: [100, 0], parent: modal)
        button.components.set(AccessibilityComponent(label: "Confirm", role: .button))
        host.renderer.flush()
        // Retained callbacks must consult live modal policy, even before AX refresh.
        #expect(!host.entityAccessibility.canPerform(oldKey))
        #expect(!host.entityAccessibility.activate(oldKey))
        #expect(!host.entityAccessibility.perform(.custom("inspect"), on: oldKey))
        host.entityAccessibility.refresh()
        #expect(!host.entityAccessibility.entries.contains { $0.region.entity === background })
        let modalKey = try #require(host.entityAccessibility.entries.first { $0.region.entity === button }?.id)
        host.entityAccessibility.focus(modalKey)
        #expect(host.entityAccessibility.ownsInteraction)
        #expect(host.entityAccessibility.activate(modalKey))
        #expect(!controller.activateFocusedEntity())
        #expect(activated.count == 1 && activated.first === button)
        #expect(customActions == 0)
        host.entityAccessibility.focus(nil)
        refresh(host, controller)
        try #require(controller.requestFocus(on: button))
        #expect(controller.activateFocusedEntity())
        #expect(activated.count == 2)
        modal.isEnabled = false
        refresh(host, controller)
        host.entityAccessibility.refresh()
        let restoredKey = try #require(host.entityAccessibility.entries.first { $0.region.entity === background }?.id)
        #expect(host.entityAccessibility.activate(restoredKey))
        #expect(activated.last === background)
    }
}
#endif
