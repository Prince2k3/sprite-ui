@_spi(Backend) import ECSCore
import Foundation
@testable import GameUI
@_spi(Backend) import SpriteBackend
import SwiftUI
import Testing
#if !os(watchOS)
import GameController
#endif

@MainActor @Suite struct EntityNavigationInputTests {
    private final class Target: EntityNavigationInputTarget {
        var acceptsNativeInput = true
        var focusedEntity: Entity? = Entity()
        var focusedViewportID: String? = "main"
        var movements: [EntityFocusDirection] = []
        var canMove = true
        var canCancel = true
        var begins = 0
        var activations = 0
        var cancellations = 0
        var requests = 0
        var armed = false
        var onMove: (() -> Void)?
        var onCancel: (() -> Void)?

        func move(_ direction: EntityFocusDirection) -> Bool {
            movements.append(direction); onMove?(); return canMove
        }
        func cancel() -> Bool { requests += 1; onCancel?(); return canCancel }
        func beginNativeActivation() { begins += 1; armed = true }
        func endNativeActivation() -> Bool {
            guard armed else { return false }
            armed = false; activations += 1; return true
        }
        func cancelNativeActivation() { armed = false; cancellations += 1 }
    }

#if !os(watchOS)
    @Test func keysNavigateAndYieldAtBoundariesAndForShortcuts() {
        let target = Target()
        let adapter = EntityNavigationInput(controller: target)
        for (name, shift, direction) in [
            ("tab", false, EntityFocusDirection.next), ("tab", true, .previous),
            ("up", false, .up), ("down", false, .down),
            ("left", false, .left), ("right", false, .right)
        ] {
            #expect(adapter.key(name, pressed: true, shift: shift))
            #expect(adapter.key(name, pressed: false, shift: shift))
            #expect(target.movements.last == direction)
        }
        let count = target.movements.count
        #expect(!adapter.key("tab", pressed: true, shortcut: true))
        #expect(!adapter.key("space", pressed: true, shortcut: true))
        #expect(!adapter.key("escape", pressed: true, shortcut: true))
        #expect(!adapter.key("q", pressed: true))
        #expect(target.movements.count == count && target.begins == 0 && target.requests == 0)
        target.canMove = false
        #expect(!adapter.key("tab", pressed: true))
        #expect(!adapter.key("tab", pressed: false))
        #expect(!adapter.key("left", pressed: true))
        #expect(!adapter.key("left", pressed: true, isRepeat: true))
    }

    @Test func activationCommitsOnReleaseWithoutRepeatingOrDoubleHandling() {
        let target = Target(), adapter: EntityNavigationInput
        adapter = EntityNavigationInput(controller: target)
        #expect(!adapter.key("space", pressed: false))
        #expect(adapter.key("space", pressed: true))
        #expect(adapter.key("space", pressed: true))
        #expect(adapter.key("space", pressed: true, isRepeat: true))
        #expect(target.begins == 1 && target.activations == 0)
        #expect(adapter.key("space", pressed: false))
        #expect(!adapter.key("space", pressed: false))
        #expect(target.activations == 1)
        #expect(adapter.key("return", pressed: true))
        #expect(adapter.key("space", pressed: true))
        #expect(adapter.key("return", pressed: false))
        #expect(target.activations == 1)
        #expect(adapter.key("space", pressed: false))
        #expect(target.begins == 2 && target.activations == 2)
    }

    @Test func focusAndViewportChangesInvalidateHeldActivation() {
        let target = Target(), adapter: EntityNavigationInput
        adapter = EntityNavigationInput(controller: target)
        adapter.key("space", pressed: true)
        target.focusedEntity = Entity()
        adapter.key("space", pressed: false)
        #expect(target.activations == 0 && target.cancellations == 1)
        adapter.key("return", pressed: true)
        target.focusedViewportID = "other-pane"
        adapter.key("return", pressed: false)
        #expect(target.activations == 0 && target.cancellations == 2)
        adapter.key("space", pressed: true)
        adapter.focusDidChange() // Even a transition away and back invalidates a press.
        adapter.key("space", pressed: false)
        #expect(target.activations == 0)
    }

    @Test func lifecycleCancellationGatesHeldAndOrphanRepeatKeysUntilRelease() {
        let target = Target(), adapter: EntityNavigationInput
        adapter = EntityNavigationInput(controller: target)
        adapter.key("space", pressed: true)
        target.acceptsNativeInput = false; adapter.refresh()
        target.acceptsNativeInput = true
        adapter.key("space", pressed: true, isRepeat: true)
        adapter.key("return", pressed: true, isRepeat: true)
        adapter.key("return", pressed: true)
        adapter.key("space", pressed: false)
        adapter.key("return", pressed: false)
        #expect(target.begins == 1 && target.activations == 0)
        adapter.key("return", pressed: true); adapter.key("return", pressed: false)
        #expect(target.activations == 1)
        adapter.key("space", pressed: true); adapter.cancel()
        adapter.key("space", pressed: false)
        #expect(target.activations == 1)
    }

    @Test func escapeRequestsCancellationOnceAndMissingReleaseNeverCommits() {
        let target = Target(), adapter: EntityNavigationInput
        adapter = EntityNavigationInput(controller: target)
        adapter.key("space", pressed: true)
        #expect(adapter.key("escape", pressed: true))
        adapter.key("escape", pressed: true, isRepeat: true)
        adapter.key("space", pressed: false); adapter.key("escape", pressed: false)
        #expect(target.requests == 1 && target.activations == 0)
        adapter.key("return", pressed: true); adapter.releaseKeys()
        adapter.key("return", pressed: false)
        #expect(target.activations == 0)
        adapter.key("return", pressed: true); adapter.key("return", pressed: false)
        #expect(target.activations == 1)
    }

    @Test func escapeReleaseRemainsOwnedWhenCancellationDisablesNavigation() {
        let target = Target()
        let adapter = EntityNavigationInput(controller: target)
        target.onCancel = { target.acceptsNativeInput = false }
        defer { target.onCancel = nil }
        #expect(adapter.key("escape", pressed: true))
        #expect(!target.acceptsNativeInput && target.requests == 1)
        #expect(adapter.key("escape", pressed: false))
        #expect(!adapter.key("escape", pressed: false))
    }

    @Test func polledKeyboardNeutralCannotCancelActiveUIActivation() {
        for key in ["return", "space"] {
            let target = Target()
            let adapter = EntityNavigationInput(controller: target)
            #expect(adapter.key(key, pressed: true))
            adapter.reconcileKeyboard(anyKeyPressed: false)
            adapter.reconcileKeyboard(anyKeyPressed: nil)
            adapter.reconcileKeyboard(anyKeyPressed: false)
            #expect(target.begins == 1 && target.cancellations == 0 && target.activations == 0)
            #expect(adapter.key(key, pressed: false))
            #expect(target.activations == 1)
            #expect(!adapter.key(key, pressed: false))
        }
    }

    @Test func polledNeutralPreservesCanceledEscapeReleaseOwnership() {
        let target = Target()
        let adapter = EntityNavigationInput(controller: target)
        target.onCancel = { target.acceptsNativeInput = false }
        defer { target.onCancel = nil }
        #expect(adapter.key("escape", pressed: true))
        adapter.reconcileKeyboard(anyKeyPressed: false)
        adapter.reconcileKeyboard(anyKeyPressed: false)
        #expect(adapter.key("escape", pressed: false, shortcut: true))
        #expect(!adapter.key("escape", pressed: false))
        #expect(target.requests == 1 && target.activations == 0)
    }

    @Test func freshUnownedDownReplacesOwnershipRetainedThroughNeutralReconciliation() {
        for scenario in 0..<3 {
            let target = Target()
            let adapter = EntityNavigationInput(controller: target)
            #expect(adapter.key("tab", pressed: true))
            adapter.cancel()
            adapter.reconcileKeyboard(anyKeyPressed: false)
            if scenario == 1 { target.acceptsNativeInput = false }
            if scenario == 2 { target.canMove = false }
            #expect(!adapter.key("tab", pressed: true, shortcut: scenario == 0))
            #expect(!adapter.key("tab", pressed: false))
        }
    }

    @Test func neutralReconciliationSkipsValidPressAlongsideCanceledGates() {
        let target = Target()
        let adapter = EntityNavigationInput(controller: target)
        #expect(adapter.key("tab", pressed: true))
        adapter.cancel()
        #expect(adapter.key("return", pressed: true))
        adapter.reconcileKeyboard(anyKeyPressed: false)
        #expect(target.begins == 1 && target.cancellations == 0)
        #expect(adapter.key("return", pressed: false))
        #expect(target.activations == 1)
        adapter.reconcileKeyboard(anyKeyPressed: false)
        #expect(adapter.key("tab", pressed: false))
    }

    @Test func resumeRequiresKnownNeutralBeforeClearingKeyboardGates() {
        let target = Target()
        let adapter = EntityNavigationInput(controller: target)
        #expect(adapter.key("return", pressed: true))
        adapter.cancel()
        adapter.reconcileKeyboard(anyKeyPressed: nil)
        adapter.reconcileKeyboard(anyKeyPressed: true)
        #expect(adapter.key("return", pressed: true, isRepeat: true))
        #expect(target.begins == 1 && target.activations == 0)
        adapter.reconcileKeyboard(anyKeyPressed: false)
        #expect(adapter.key("return", pressed: true))
        #expect(adapter.key("return", pressed: false))
        #expect(target.begins == 2 && target.activations == 1)
    }

    @Test func ownedReleasesConsumeChangedShortcutsWithoutCommittingActivation() {
        let target = Target()
        let adapter = EntityNavigationInput(controller: target)
        #expect(adapter.key("space", pressed: true))
        #expect(adapter.key("space", pressed: false, shortcut: true))
        #expect(target.activations == 0 && target.cancellations == 1)
        #expect(adapter.key("tab", pressed: true))
        #expect(adapter.key("tab", pressed: false, shortcut: true))
        #expect(!adapter.key("return", pressed: true, shortcut: true))
        #expect(!adapter.key("return", pressed: false))
        #expect(target.begins == 1 && target.activations == 0)
        #expect(adapter.key("return", pressed: true))
        #expect(adapter.key("return", pressed: false))
        #expect(target.activations == 1)
    }

    @Test func gatedUnownedKeysYieldWhileOwnedReleasesSurviveSuspension() {
        let target = Target()
        let adapter = EntityNavigationInput(controller: target)
        #expect(adapter.key("space", pressed: true))
        target.acceptsNativeInput = false
        #expect(!adapter.key("return", pressed: true))
        #expect(adapter.key("space", pressed: false, shortcut: true))
        target.acceptsNativeInput = true
        #expect(!adapter.key("return", pressed: true))
        #expect(!adapter.key("return", pressed: false))
        #expect(!adapter.key("tab", pressed: true, isRepeat: true))
        #expect(!adapter.key("tab", pressed: true))
        #expect(!adapter.key("tab", pressed: false))
        #expect(target.begins == 1 && target.activations == 0 && target.movements.isEmpty)
    }

    @Test func snapshotsUseThresholdDominantAxisDpadPriorityAndCapturedValues() {
        let id = UUID()
        #expect(EntityNavigationInput.Sample(id: id, dpad: [0.59, -0.59]).direction == nil)
        #expect(EntityNavigationInput.Sample(id: id, dpad: [0.6, 0]).direction == .right)
        #expect(EntityNavigationInput.Sample(id: id, leftStick: [-1, 0.7]).direction == .left)
        #expect(EntityNavigationInput.Sample(id: id, dpad: [0, -1], leftStick: [1, 0]).direction == .down)
        #expect(EntityNavigationInput.Sample(id: id, leftStick: [.nan, 1]).direction == nil)
        let sample = EntityNavigationInput.Sample(id: id, values: [
            (.gamepadAxis(.leftStick), .axis2D([0, 0.8])),
            (.gamepadButton(.south), .button(true)), (.gamepadButton(.east), .button(true))
        ])
        #expect(sample.direction == .up && sample.south && sample.east)
    }

    @Test func devicesRequireNeutralIndividuallyOnEntryAndResume() {
        let target = Target(), adapter: EntityNavigationInput
        adapter = EntityNavigationInput(controller: target)
        let a = UUID(), b = UUID()
        adapter.sample([.init(id: a, dpad: [1, 0], south: true), .init(id: b)], at: 0)
        adapter.sample([.init(id: a, south: true), .init(id: b, south: true)], at: 0.1)
        adapter.sample([.init(id: a), .init(id: b)], at: 0.2)
        #expect(target.movements.isEmpty && target.activations == 1)
        adapter.sample([.init(id: a, south: true), .init(id: b)], at: 0.3)
        adapter.cancel()
        adapter.sample([.init(id: a, south: true), .init(id: b)], at: 0.4)
        adapter.sample([.init(id: a), .init(id: b)], at: 0.5)
        #expect(target.activations == 1)
        adapter.sample([.init(id: a, south: true), .init(id: b)], at: 0.6)
        adapter.sample([.init(id: a), .init(id: b)], at: 0.7)
        #expect(target.activations == 2)
    }

    @Test func navigationRepeatsAtDeterministicDeadlinesWithoutCatchupBursts() {
        let target = Target(), adapter: EntityNavigationInput
        adapter = EntityNavigationInput(controller: target)
        let id = UUID()
        adapter.sample([.init(id: id)], at: 0)
        let right = EntityNavigationInput.Sample(id: id, dpad: [1, 0])
        adapter.sample([right], at: 1)
        adapter.sample([right], at: 1.349)
        #expect(target.movements == [.right])
        adapter.sample([right], at: 1.351)
        adapter.sample([right], at: 1.469)
        #expect(target.movements.count == 2)
        adapter.sample([right], at: 1.471)
        adapter.sample([right], at: 3)
        #expect(target.movements.count == 4)
        adapter.sample([right], at: 3.001)
        #expect(target.movements.count == 4)
        adapter.sample([.init(id: id, leftStick: [0, 1])], at: 3.01)
        #expect(target.movements.last == .up)
    }

    @Test func keyboardAndMultiplePadsShareOneActivationUntilAllRelease() {
        let target = Target(), adapter: EntityNavigationInput
        adapter = EntityNavigationInput(controller: target)
        let a = UUID(), b = UUID()
        adapter.sample([.init(id: a), .init(id: b)], at: 0)
        adapter.key("space", pressed: true)
        adapter.sample([.init(id: a, south: true), .init(id: b, south: true)], at: 0.1)
        adapter.key("space", pressed: false)
        adapter.sample([.init(id: a), .init(id: b, south: true)], at: 0.2)
        #expect(target.begins == 1 && target.activations == 0)
        adapter.sample([.init(id: a), .init(id: b)], at: 0.3)
        #expect(target.activations == 1)
    }

    @Test func disconnectCancelsSelectionAndReconnectRequiresNeutral() {
        let target = Target(), adapter: EntityNavigationInput
        adapter = EntityNavigationInput(controller: target)
        let id = UUID()
        adapter.sample([.init(id: id)], at: 0)
        adapter.sample([.init(id: id, south: true)], at: 0.1)
        adapter.sample([], at: 0.2)
        adapter.sample([.init(id: id, south: true)], at: 0.3)
        adapter.sample([.init(id: id)], at: 0.4)
        #expect(target.activations == 0 && target.cancellations == 1)
        adapter.sample([.init(id: id, south: true)], at: 0.5)
        adapter.sample([.init(id: id)], at: 0.6)
        #expect(target.activations == 1)
    }

    @Test func eastCancelsRatherThanActivatingSimultaneouslyHeldSouth() {
        let target = Target(), adapter: EntityNavigationInput
        adapter = EntityNavigationInput(controller: target)
        let id = UUID()
        adapter.sample([.init(id: id)], at: 0)
        adapter.sample([.init(id: id, south: true, east: true)], at: 0.1)
        adapter.sample([.init(id: id, south: true, east: true)], at: 0.5)
        adapter.sample([.init(id: id)], at: 0.6)
        #expect(target.requests == 1 && target.begins == 0 && target.activations == 0)
    }

    @Test func reentrantSuspensionStopsTheRestOfTheSnapshot() {
        let target = Target(), adapter: EntityNavigationInput
        adapter = EntityNavigationInput(controller: target)
        let id = UUID()
        adapter.sample([.init(id: id)], at: 0)
        target.onMove = { adapter.cancel() }
        adapter.sample([.init(id: id, dpad: [1, 0], south: true)], at: 0.1)
        #expect(target.movements == [.right] && target.begins == 0)
        adapter.sample([.init(id: id)], at: 0.2)
        adapter.sample([.init(id: id, south: true)], at: 0.3)
        adapter.sample([.init(id: id)], at: 0.4)
        #expect(target.activations == 1)
    }

    @Test func pollingPreservesHardwareHandlers() {
        let target = Target(), adapter: EntityNavigationInput
        adapter = EntityNavigationInput(controller: target)
        let controller = GCController.withExtendedGamepad()
        guard let pad = controller.extendedGamepad else { Issue.record("Missing extended gamepad"); return }
        pad.valueChangedHandler = { _, _ in }
        pad.buttonA.pressedChangedHandler = { _, _, _ in }
        _ = EntityNavigationInput.Sample(id: UUID(), values: GameControllerInput.values(from: controller))
        adapter.pollNativeControllers()
        #expect(pad.valueChangedHandler != nil && pad.buttonA.pressedChangedHandler != nil)
    }

#if !os(tvOS)
    @Test func realHostYieldsTabBoundaryAndValidatesReleaseAgainstCurrentFocus() {
        let host = GameHost(), controller = EntityFocusController()
        host.updateSurfaceGeometry(GameSurfaceGeometry(size: CGSize(width: 400, height: 300)))
        let a = Entity(name: "A", components: SpriteComponent(color: .cyan, size: [60, 60]),
                       InputTargetComponent(focusOrder: 0))
        let b = Entity(name: "B", components: SpriteComponent(color: .yellow, size: [60, 60]),
                       InputTargetComponent(focusOrder: 1))
        a.position.x = -60; b.position.x = 60
        host.world.addEntity(a); host.world.addEntity(b); host.renderer.flush()
        #expect(controller.attach(to: host))
        defer { controller.detach(from: host) }
        controller.setNativeFocus(true)
        #expect(controller.requestFocus(on: a))
        var keyboardRequests = 0
        controller.requestKeyboardFocus = { keyboardRequests += 1 }
        #expect(controller.handleKey("tab", pressed: true))
        #expect(controller.handleKey("tab", pressed: false))
        #expect(keyboardRequests == 0 && !controller.handlingNativeInput)
        #expect(controller.focusedEntity === b)
        #expect(!controller.handleKey("tab", pressed: true))
        #expect(!controller.handleKey("tab", pressed: false))
        var activations = 0
        var activationWasNative = false
        let token = host.world.subscribe(to: InputEvents.Activated.self) { _ in
            activations += 1
            activationWasNative = controller.handlingNativeInput
        }
        controller.handleKey("space", pressed: true)
        #expect(controller.requestFocus(on: a))
        controller.handleKey("space", pressed: false)
        #expect(activations == 0)
        controller.handleKey("return", pressed: true)
        controller.handleKey("return", pressed: true, isRepeat: true)
        controller.handleKey("return", pressed: false)
        #expect(activations == 1 && activationWasNative && !controller.handlingNativeInput)
        withExtendedLifetime(token) {}
    }
#endif

    @Test func nativeKeyScopeRestoresPreviousFlagEvenForUnhandledKeys() {
        let controller = EntityFocusController()
        #expect(!controller.handleKey("q", pressed: true))
        #expect(!controller.handlingNativeInput)
        controller.handlingNativeInput = true
        #expect(!controller.handleKey("q", pressed: true))
        #expect(controller.handlingNativeInput)
        controller.handlingNativeInput = false
    }
#else
    @Test func watchHasNoKeyboardOrControllerAdapter() {
        let target = Target(), adapter: EntityNavigationInput
        adapter = EntityNavigationInput(controller: target)
        #expect(!adapter.key("space", pressed: true))
        adapter.sample([.init(id: UUID(), south: true)], at: 1)
        adapter.pollNativeControllers()
        #expect(target.begins == 0 && target.movements.isEmpty)
    }
#endif

    @Test func modifierSupportsScopeAndLeaseRejectsAmbiguousAndCompetingHosts() {
        let controller = EntityFocusController()
        _ = Color.clear.entityFocus(controller)
        _ = Color.clear.entityFocus(controller, isActive: false)
        let first = GameHost(), second = GameHost()
        let a = GameHostReference(id: first.inputHostID, host: first)
        let b = GameHostReference(id: second.inputHostID, host: second)
        let owner = EntityFocusLease(), competitor = EntityFocusLease()
        owner.configure(controller, isActive: true, nativeFocus: true)
        owner.appear(); owner.bind([a])
        #expect(owner.host === first && controller.host === first)
        competitor.configure(controller, isActive: true, nativeFocus: false)
        competitor.appear(); competitor.bind([b]); competitor.disappear()
        #expect(controller.host === first)
        owner.bind([a, b])
        #expect(owner.host == nil && controller.host == nil)
        owner.bind([b])
        #expect(controller.host === second)
        owner.disappear()
        #expect(controller.host == nil)
    }

    @Test func initiallyInactiveLeaseNeverPublishesFocusGains() {
        let host = GameHost(), controller = EntityFocusController()
        host.updateSurfaceGeometry(GameSurfaceGeometry(size: CGSize(width: 400, height: 300)))
        let target = Entity(components: SpriteComponent(color: .cyan, size: [60, 60]), InputTargetComponent())
        host.world.addEntity(target); host.renderer.flush()
        var gains = 0
        let token = host.world.subscribe(to: InputEvents.FocusChanged.self) { event in
            if event.isFocused { gains += 1 }
        }
        let lease = EntityFocusLease()
        lease.configure(controller, isActive: false, nativeFocus: true)
        lease.appear(); lease.bind([.init(id: host.inputHostID, host: host)])
        #expect(lease.host === host && controller.host === host)
        #expect(gains == 0 && controller.focusedEntity == nil)
        lease.disappear()
        #expect(gains == 0)
        withExtendedLifetime(token) {}
    }

    @Test func leaseClearsKeyboardFocusRequestAndDoesNotLetASiblingDetachIt() {
        let controller = EntityFocusController(), host = GameHost()
        let reference = GameHostReference(id: host.inputHostID, host: host)
        let owner = EntityFocusLease(), sibling = EntityFocusLease()
        var requests = 0
        owner.configure(controller, isActive: true, nativeFocus: true, setKeyboardFocus: { _ in requests += 1 })
        owner.appear(); owner.bind([reference])
        controller.requestKeyboardFocus?()
        #expect(requests == 1)
        sibling.configure(controller, isActive: false, nativeFocus: false)
        sibling.appear(); sibling.bind([reference]); sibling.disappear()
        #expect(controller.host === host && controller.requestKeyboardFocus != nil)
        owner.disappear()
        #expect(controller.host == nil && controller.requestKeyboardFocus == nil)
    }

    @Test func keyboardFocusRequestCoalescesAndReassertsAfterLateBlur() {
        let controller = EntityFocusController(), host = GameHost()
        var queued: [@MainActor () -> Void] = []
        let lease = EntityFocusLease(scheduleFocusRequest: { queued.append($0) })
        var focused = true
        var changes: [Bool] = []
        let setFocus: (Bool) -> Void = { focused = $0; changes.append($0) }
        lease.configure(controller, isActive: true, nativeFocus: true, setKeyboardFocus: setFocus)
        lease.appear(); lease.bind([.init(id: host.inputHostID, host: host)])
        defer { lease.disappear() }
        controller.requestKeyboardFocus?()
        controller.requestKeyboardFocus?()
        #expect(!focused && changes == [false] && queued.count == 1)
        // FocusState can report the Button's delayed blur while the request is pending.
        focused = false
        lease.configure(controller, isActive: true, nativeFocus: false, setKeyboardFocus: setFocus)
        controller.requestKeyboardFocus?()
        #expect(queued.count == 1)
        queued.removeFirst()()
        #expect(focused && changes == [false, true])
    }

    @Test func nativeFocusResetCoalescesWithoutKeyboardBinding() {
        let controller = EntityFocusController(), host = GameHost()
        var queued: [@MainActor () -> Void] = []
        let lease = EntityFocusLease(scheduleFocusRequest: { queued.append($0) })
        var resets = 0
        lease.configure(controller, isActive: true, nativeFocus: false, resetNativeFocus: { resets += 1 })
        lease.appear(); lease.bind([.init(id: host.inputHostID, host: host)])
        defer { lease.disappear() }
        controller.requestKeyboardFocus?()
        controller.requestKeyboardFocus?()
        #expect(resets == 0 && queued.count == 1)
        queued.removeFirst()()
        #expect(resets == 1)
    }

    @Test func detachedNativeFocusResetCannotStealFocus() {
        let controller = EntityFocusController(), host = GameHost()
        var queued: [@MainActor () -> Void] = []
        let lease = EntityFocusLease(scheduleFocusRequest: { queued.append($0) })
        var resets = 0
        lease.configure(controller, isActive: true, nativeFocus: false, resetNativeFocus: { resets += 1 })
        lease.appear(); lease.bind([.init(id: host.inputHostID, host: host)])
        let request = controller.requestKeyboardFocus
        request?()
        #expect(queued.count == 1)
        lease.disappear()
        request?()
        #expect(queued.count == 1)
        queued.removeFirst()()
        #expect(resets == 0 && controller.requestKeyboardFocus == nil)
    }

    @Test func controllerCancellationInvalidatesDeferredKeyboardAndTVRequests() {
        for keyboard in [true, false] {
            for scenario in 0..<3 {
                let controller = EntityFocusController(), host = GameHost()
                var queued: [@MainActor () -> Void] = []
                let lease = EntityFocusLease(scheduleFocusRequest: { queued.append($0) })
                var changes: [Bool] = [], resets = 0
                let setter: ((Bool) -> Void)? = keyboard ? { changes.append($0) } : nil
                let reset: (() -> Void)? = keyboard ? nil : { resets += 1 }
                lease.configure(controller, isActive: true, nativeFocus: keyboard,
                                setKeyboardFocus: setter, resetNativeFocus: reset)
                lease.appear(); lease.bind([.init(id: host.inputHostID, host: host)])
                controller.requestKeyboardFocus?()
                let revision = controller.nativeFocusRequestRevision
                if scenario == 1 { controller.invalidateNativeFocusRequests() }
                else { controller.clearFocus() }
                #expect(controller.nativeFocusRequestRevision != revision)
                if scenario == 2 {
                    // A later expected keyboard blur must not revive an already-canceled request.
                    lease.configure(controller, isActive: true, nativeFocus: false,
                                    setKeyboardFocus: setter, resetNativeFocus: reset)
                }
                #expect(queued.count == 1)
                queued.removeFirst()()
                #expect(changes == (keyboard ? [false] : []) && resets == 0)
                lease.disappear()
            }
        }
    }

    @Test func newRequestAfterControllerCancellationReplacesStalePendingRequest() {
        let controller = EntityFocusController(), host = GameHost()
        var queued: [@MainActor () -> Void] = []
        let lease = EntityFocusLease(scheduleFocusRequest: { queued.append($0) })
        var changes: [Bool] = []
        lease.configure(controller, isActive: true, nativeFocus: true,
                        setKeyboardFocus: { changes.append($0) })
        lease.appear(); lease.bind([.init(id: host.inputHostID, host: host)])
        defer { lease.disappear() }
        controller.requestKeyboardFocus?()
        controller.clearFocus()
        controller.requestKeyboardFocus?()
        #expect(queued.count == 2 && changes == [false, false])
        queued.removeFirst()()
        controller.requestKeyboardFocus?()
        #expect(queued.count == 1)
        queued.removeFirst()()
        #expect(changes == [false, false, true])
    }

    @Test func invalidatedKeyboardFocusRequestsCannotStealFocus() {
        for scenario in 0..<5 {
            let controller = EntityFocusController(), host = GameHost(), other = GameHost()
            var queued: [@MainActor () -> Void] = []
            let lease = EntityFocusLease(scheduleFocusRequest: { queued.append($0) })
            var changes: [Bool] = []
            let setFocus: (Bool) -> Void = { changes.append($0) }
            lease.configure(controller, isActive: true, nativeFocus: true, setKeyboardFocus: setFocus)
            lease.appear(); lease.bind([.init(id: host.inputHostID, host: host)])
            let request = controller.requestKeyboardFocus
            request?()
            #expect(changes == [false] && queued.count == 1)
            switch scenario {
            case 0: lease.disappear()
            case 1: lease.configure(controller, isActive: false, nativeFocus: false, setKeyboardFocus: setFocus)
            case 2:
                controller.isEnabled = false
                lease.configure(controller, isActive: true, nativeFocus: false, setKeyboardFocus: setFocus)
            case 3: controller.detach(from: host)
            default:
                lease.bind([.init(id: host.inputHostID, host: host), .init(id: other.inputHostID, host: other)])
            }
            request?()
            #expect(queued.count == 1)
            queued.removeFirst()()
            #expect(changes == [false])
            lease.disappear()
        }
    }

    @Test func oldHostRequestCannotInvalidateNewHostPendingRequest() {
        let controller = EntityFocusController(), first = GameHost(), second = GameHost()
        var queued: [@MainActor () -> Void] = []
        let lease = EntityFocusLease(scheduleFocusRequest: { queued.append($0) })
        var changes: [Bool] = []
        lease.configure(controller, isActive: true, nativeFocus: true,
                        setKeyboardFocus: { changes.append($0) })
        lease.appear(); lease.bind([.init(id: first.inputHostID, host: first)])
        defer { lease.disappear() }
        let oldRequest = controller.requestKeyboardFocus
        oldRequest?()
        lease.bind([.init(id: second.inputHostID, host: second)])
        oldRequest?()
        controller.requestKeyboardFocus?()
        #expect(changes == [false, false] && queued.count == 2)
        queued.removeFirst()()
        controller.requestKeyboardFocus?()
        #expect(changes == [false, false] && queued.count == 1)
        queued.removeFirst()()
        #expect(changes == [false, false, true])
    }

    @Test func failedLeaseCannotDetachAnExternallyAttachedController() {
        let controller = EntityFocusController(), first = GameHost(), second = GameHost()
        first.updateSurfaceGeometry(GameSurfaceGeometry(size: CGSize(width: 400, height: 300)))
        let target = Entity(components: SpriteComponent(color: .cyan, size: [60, 60]), InputTargetComponent())
        first.world.addEntity(target); first.renderer.flush()
        #expect(controller.attach(to: first))
        defer { controller.detach(from: first) }
        var changes = 0
        let token = first.world.subscribe(to: InputEvents.FocusChanged.self) { _ in changes += 1 }
        let lease = EntityFocusLease()
        lease.configure(controller, isActive: false, nativeFocus: false)
        lease.appear(); lease.bind([.init(id: second.inputHostID, host: second)])
        #expect(lease.host == nil && controller.host === first)
        lease.disappear()
        #expect(controller.host === first)
        #expect(changes == 0)
#if !os(tvOS)
        #expect(controller.focusedEntity === target)
#endif
        withExtendedLifetime(token) {}
    }
}
