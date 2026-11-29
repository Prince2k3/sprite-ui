import ECSCore
import Foundation
#if !os(watchOS)
import GameController
#endif

/// The adapter's seam for deterministic tests without native devices or a renderer.
@MainActor
protocol EntityNavigationInputTarget: AnyObject {
    var acceptsNativeInput: Bool { get }
    var focusedEntity: Entity? { get }
    var focusedViewportID: String? { get }
    func move(_ direction: EntityFocusDirection) -> Bool
    func cancel() -> Bool
    func beginNativeActivation()
    func endNativeActivation() -> Bool
    func cancelNativeActivation()
}

extension EntityFocusController: EntityNavigationInputTarget {
    @discardableResult
    func handleKey(_ name: String, pressed: Bool, isRepeat: Bool = false,
                   shift: Bool = false, shortcut: Bool = false) -> Bool {
        let previous = handlingNativeInput
        handlingNativeInput = true
        defer { handlingNativeInput = previous }
        return input.key(name, pressed: pressed, isRepeat: isRepeat, shift: shift, shortcut: shortcut)
    }
}

/// Samples on the host's rendering callback; never installs hardware handlers or a timer.
@MainActor
final class EntityNavigationInput {
    struct Sample {
        let id: UUID
        var dpad: SIMD2<Float> = .zero
        var leftStick: SIMD2<Float> = .zero
        var south = false
        var east = false

        init(id: UUID, dpad: SIMD2<Float> = .zero, leftStick: SIMD2<Float> = .zero,
             south: Bool = false, east: Bool = false) {
            self.id = id; self.dpad = dpad; self.leftStick = leftStick
            self.south = south; self.east = east
        }

        init(id: UUID, values: [(InputControl, InputValue)]) {
            self.init(id: id)
            for (control, value) in values {
                switch (control, value) {
                case (.gamepadAxis(.dpad), .axis2D(let vector)): dpad = vector
                case (.gamepadAxis(.leftStick), .axis2D(let vector)): leftStick = vector
                case (.gamepadButton(.south), .button(let pressed)): south = pressed
                case (.gamepadButton(.east), .button(let pressed)): east = pressed
                default: break
                }
            }
        }

        var direction: EntityFocusDirection? {
            Self.direction(dpad) ?? Self.direction(leftStick)
        }

        private static func direction(_ vector: SIMD2<Float>) -> EntityFocusDirection? {
            guard vector.x.isFinite, vector.y.isFinite,
                  max(abs(vector.x), abs(vector.y)) >= 0.6 else { return nil }
            if abs(vector.x) > abs(vector.y) { return vector.x > 0 ? .right : .left }
            return vector.y > 0 ? .up : .down
        }

        var isNeutral: Bool { direction == nil && !south && !east }
    }

    private struct Device {
        var needsNeutral = true
        var direction: EntityFocusDirection?
        var nextRepeat: TimeInterval?
        var south = false
        var east = false
    }
    private struct Focus: Equatable {
        let entity: ObjectIdentifier?
        let viewport: String?
    }
    private enum ActivationSource: Hashable {
        case key(String)
        case controller(UUID)
    }

    private weak var controller: (any EntityNavigationInputTarget)?
    private var identities: [ObjectIdentifier: UUID] = [:]
    private var devices: [UUID: Device] = [:]
    private var heldKeys: Set<String> = []
    private var handledKeys: Set<String> = []
    private var gatedKeys: Set<String> = []
    private var activationSources: Set<ActivationSource> = []
    private var activationArmed = false
    private var wasActive = false
    private var focus: Focus?
    private var revision: UInt64 = 0

    init(controller: any EntityNavigationInputTarget) { self.controller = controller }

    /// Called by lifecycle/focus invalidation as well as by the next input sample.
    /// Preserve keyboard gates until release and require a fresh neutral device sample.
    func cancel() {
        revision &+= 1
        gatedKeys.formUnion(heldKeys)
        for id in devices.keys { devices[id] = Device() }
        wasActive = false
        activationSources.removeAll()
        cancelActivation()
    }

    func suspend() { cancel() }

    func focusDidChange() {
        revision &+= 1
        focus = currentFocus
        cancelActivation()
    }

    func refresh() { _ = synchronize() }

    private var currentFocus: Focus {
        Focus(entity: controller?.focusedEntity.map(ObjectIdentifier.init), viewport: controller?.focusedViewportID)
    }

    @discardableResult
    private func synchronize() -> Bool {
        let active = controller?.acceptsNativeInput == true
        if !active {
            if wasActive { cancel() }
            return false
        }
        if !wasActive {
            for id in devices.keys { devices[id] = Device() }
            wasActive = true
        }
        let next = currentFocus
        if focus != next { focus = next; cancelActivation() }
        return true
    }

    @discardableResult
    func key(_ name: String, pressed: Bool, isRepeat: Bool = false,
             shift: Bool = false, shortcut: Bool = false) -> Bool {
#if os(watchOS)
        return false
#else
        let direction: EntityFocusDirection?
        switch name {
        case "tab": direction = shift ? .previous : .next
        case "up": direction = .up
        case "down": direction = .down
        case "left": direction = .left
        case "right": direction = .right
        default: direction = nil
        }
        let activates = name == "return" || name == "enter" || name == "space"
        guard direction != nil || activates || name == "escape" else { return false }
        let active = synchronize()
        if !pressed {
            heldKeys.remove(name)
            let handled = handledKeys.remove(name) != nil
            let gated = gatedKeys.remove(name) != nil
            if activates {
                if shortcut { cancelActivation() }
                release(.key(name), commit: active && !gated && !shortcut)
            }
            // Ownership follows the down event, even if its handler disabled the
            // controller or modifiers changed before up. Activation stays gated above.
            return handled
        }
        // A reconciled physical release can precede the delayed UI up event.
        // A fresh down starts a new ownership decision; duplicate downs do not.
        if !isRepeat && !heldKeys.contains(name) { handledKeys.remove(name) }
        guard !shortcut else { return false }
        guard active else { gatedKeys.insert(name); return false }
        guard !gatedKeys.contains(name) else { return handledKeys.contains(name) }
        if isRepeat {
            guard heldKeys.contains(name) else { gatedKeys.insert(name); return false }
            if let direction {
                let handled = controller?.move(direction) == true
                _ = synchronize()
                return handled
            }
            return true
        }
        guard heldKeys.insert(name).inserted else { return handledKeys.contains(name) }
        let handled: Bool
        if let direction { handled = controller?.move(direction) == true }
        else if activates { press(.key(name)); handled = true }
        else { cancelActivation(); handled = controller?.cancel() == true }
        if handled { handledKeys.insert(name) }
        _ = synchronize()
        return handled
#endif
    }

    /// Explicitly cancels keys whose UI up event was lost. Retain release ownership
    /// until UI up or a fresh down, so cancellation cannot leak the old up to gameplay.
    func releaseKeys() {
        heldKeys.removeAll(); gatedKeys.removeAll()
        let keys = activationSources.filter { if case .key = $0 { return true }; return false }
        if !keys.isEmpty { cancelActivation() }
        activationSources.subtract(keys)
    }

    /// GCKeyboard and UI key phases can disagree, including for injected HID input.
    /// Neutral may clear cancellation gates, but never end a valid active UI press.
    func reconcileKeyboard(anyKeyPressed: Bool?) {
#if !os(watchOS)
        let active = synchronize()
        guard anyKeyPressed == false else { return }
        guard !active || (!gatedKeys.isEmpty && heldKeys.isSubset(of: gatedKeys)) else { return }
        releaseKeys()
#endif
    }

    /// Complete connected-device snapshot. Missing devices are disconnected.
    /// `time` is monotonic wall time, independent of world time scale and simulation.
    func sample(_ samples: [Sample], at time: TimeInterval) {
#if !os(watchOS)
        let active = synchronize()
        let connected = Set(samples.map(\.id))
        for id in Array(devices.keys) where !connected.contains(id) { disconnect(id: id) }
        guard active, time.isFinite else { return }
        for sample in samples {
            guard synchronize() else { return }
            let stamp = revision
            var device = devices[sample.id] ?? Device()
            if device.needsNeutral {
                if sample.isNeutral { device.needsNeutral = false }
                devices[sample.id] = device
                continue
            }
            let previous = device
            device.south = sample.south; device.east = sample.east
            let direction = sample.direction
            var navigate = false
            if direction != device.direction {
                device.direction = direction
                device.nextRepeat = direction == nil ? nil : time + 0.35
                navigate = direction != nil
            } else if direction != nil, let deadline = device.nextRepeat, time >= deadline {
                navigate = true
                // Skip missed ticks without a burst or frame-rate-dependent drift.
                device.nextRepeat = deadline + (floor((time - deadline) / 0.12) + 1) * 0.12
            }
            devices[sample.id] = device
            // Resolve navigation/cancel before selection in a simultaneous snapshot.
            if navigate, let direction { _ = controller?.move(direction); _ = synchronize() }
            guard revision == stamp, controller?.acceptsNativeInput == true else { return }
            if sample.east && !previous.east {
                cancelActivation(); _ = controller?.cancel(); _ = synchronize()
            }
            guard revision == stamp, controller?.acceptsNativeInput == true else { return }
            if sample.south && !previous.south {
                if !sample.east { press(.controller(sample.id)) }
            } else if !sample.south && previous.south {
                release(.controller(sample.id), commit: true)
            }
        }
#endif
    }

    func disconnect(id: UUID) {
        devices.removeValue(forKey: id)
        let source = ActivationSource.controller(id)
        if activationSources.contains(source) { cancelActivation() }
        activationSources.remove(source)
    }

    private func press(_ source: ActivationSource) {
        let first = activationSources.isEmpty
        activationSources.insert(source)
        guard first, let controller else { return }
        activationArmed = true
        controller.beginNativeActivation()
    }

    private func release(_ source: ActivationSource, commit: Bool) {
        guard activationSources.remove(source) != nil else { return }
        if !commit { cancelActivation() }
        guard activationSources.isEmpty, activationArmed else { return }
        activationArmed = false
        _ = controller?.endNativeActivation()
        _ = synchronize()
    }

    private func cancelActivation() {
        guard activationArmed else { return }
        activationArmed = false
        controller?.cancelNativeActivation()
    }

    func pollNativeControllers() {
#if !os(watchOS)
        reconcileKeyboard(anyKeyPressed: GCKeyboard.coalesced?.keyboardInput?.isAnyKeyPressed)
#if os(tvOS)
        // UIKit owns remote/microgamepad AND standard gamepad navigation/select.
        // Sampling either here would deliver the same physical input twice.
        sample([], at: ProcessInfo.processInfo.systemUptime)
#else
        let controllers = GCController.controllers()
        let connected = Set(controllers.map(ObjectIdentifier.init))
        for identity in Array(identities.keys) where !connected.contains(identity) {
            if let id = identities.removeValue(forKey: identity) { disconnect(id: id) }
        }
        let samples = controllers.map { controller in
            let identity = ObjectIdentifier(controller)
            let id = identities[identity] ?? UUID()
            identities[identity] = id
            return Sample(id: id, values: GameControllerInput.values(from: controller))
        }
        sample(samples, at: ProcessInfo.processInfo.systemUptime)
#endif
#endif
    }
}
