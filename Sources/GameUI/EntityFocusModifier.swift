import Dispatch
import SwiftUI

extension View {
    /// Enables entity navigation for exactly one descendant `GameView`.
    /// Keep the controller in state and use a separate controller for each host.
    public func entityFocus(_ controller: EntityFocusController, isActive: Bool = true) -> some View {
        modifier(EntityFocusModifier(controller: controller, isActive: isActive))
    }
}

/// A view owns a lease, so disappearing/ambiguous sibling wrappers cannot detach
/// another wrapper's controller or redirect it to a different host.
@MainActor
final class EntityFocusLease {
    private final class WeakLease {
        weak var value: EntityFocusLease?
        init(_ value: EntityFocusLease) { self.value = value }
    }
    private final class FocusRequest {
        var revision: UInt64
        var awaitsKeyboardBlur: Bool
        init(revision: UInt64, awaitsKeyboardBlur: Bool) {
            self.revision = revision; self.awaitsKeyboardBlur = awaitsKeyboardBlur
        }
    }
    private static var owners: [ObjectIdentifier: WeakLease] = [:]
    private weak var controller: EntityFocusController?
    private(set) weak var host: GameHost?
    private var references: [GameHostReference] = []
    private var visible = false
    private var active = false
    private var nativeFocus = false
    private var setKeyboardFocus: ((Bool) -> Void)?
    private var resetNativeFocus: (() -> Void)?
    private var focusRequestGeneration: UInt64 = 0
    private var pendingFocusRequest: FocusRequest?
    private let scheduleFocusRequest: (@escaping @MainActor () -> Void) -> Void

    init(scheduleFocusRequest: @escaping (@escaping @MainActor () -> Void) -> Void = { action in
        DispatchQueue.main.async { action() }
    }) {
        self.scheduleFocusRequest = scheduleFocusRequest
    }

    func configure(_ controller: EntityFocusController, isActive: Bool, nativeFocus: Bool,
                   setKeyboardFocus: ((Bool) -> Void)? = nil, resetNativeFocus: (() -> Void)? = nil) {
        if self.controller !== controller { detach(); self.controller = controller }
        if !isActive || !controller.isEnabled { invalidateFocusRequest() }
        active = isActive; self.nativeFocus = nativeFocus
        self.setKeyboardFocus = setKeyboardFocus
        self.resetNativeFocus = resetNativeFocus
        bind(references)
    }

    func appear() { visible = true; bind(references) }

    func bind(_ references: [GameHostReference]) {
        self.references = references
        guard visible, references.count == 1, let next = references.first?.host else {
            detach()
            return
        }
        if host !== next { detach() }
        guard let controller else { return }
        let identity = ObjectIdentifier(controller)
        Self.owners = Self.owners.filter { $0.value.value != nil }
        guard Self.owners[identity]?.value == nil || Self.owners[identity]?.value === self else { return }
        guard controller.host == nil || controller.host === next,
              next.focusNavigation == nil || next.focusNavigation === controller else { return }
        // Record ownership before attach, which can publish synchronous focus events.
        // A disappearing wrapper can then tear down its own in-progress attachment.
        Self.owners[identity] = WeakLease(self)
        host = next
        // An inactive wrapper must not briefly acquire logical focus on attachment.
        controller.setPresentationActive(visible && active)
        guard self.controller === controller, host === next,
              Self.owners[identity]?.value === self else { return }
        // attach also refuses a controller already attached outside this modifier.
        guard controller.attach(to: next) else {
            if host === next, Self.owners[identity]?.value === self {
                host = nil
                Self.owners.removeValue(forKey: identity)
            }
            return
        }
        synchronize()
    }

    func synchronize() {
        guard let controller, let host, controller.host === host,
              Self.owners[ObjectIdentifier(controller)]?.value === self else { return }
        if setKeyboardFocus != nil || resetNativeFocus != nil {
            let generation = focusRequestGeneration
            controller.requestKeyboardFocus = { [weak self, weak controller, weak host] in
                guard let self, let controller, let host else { return }
                requestKeyboardFocus(controller: controller, host: host, generation: generation)
            }
        } else { controller.requestKeyboardFocus = nil }
        controller.setPresentationActive(visible && active)
        guard self.host === host, controller.host === host else { return }
        let revisionBeforeFocus = controller.nativeFocusRequestRevision
        controller.setNativeFocus(nativeFocus)
        if !nativeFocus, let request = pendingFocusRequest, request.awaitsKeyboardBlur {
            request.awaitsKeyboardBlur = false
            // Acknowledge only this request's expected false-binding transition.
            // An earlier clearFocus or external cancellation must remain invalid.
            if request.revision == revisionBeforeFocus { request.revision = controller.nativeFocusRequestRevision }
        }
        guard self.host === host, controller.host === host else { return }
        controller.refresh()
    }

    func disappear() {
        visible = false
        detach()
    }

    private func permitsFocusRequest(controller: EntityFocusController, host: GameHost,
                                     generation: UInt64) -> Bool {
        generation == focusRequestGeneration && visible && active && controller.isEnabled
            && host.isPresentationActive && self.controller === controller && self.host === host
            && controller.host === host && host.focusNavigation === controller
            && Self.owners[ObjectIdentifier(controller)]?.value === self
    }

    private func requestKeyboardFocus(controller: EntityFocusController, host: GameHost,
                                      generation: UInt64) {
        guard permitsFocusRequest(controller: controller, host: host, generation: generation),
              setKeyboardFocus != nil || resetNativeFocus != nil else { return }
        if pendingFocusRequest?.revision == controller.nativeFocusRequestRevision { return }
        let request = FocusRequest(revision: controller.nativeFocusRequestRevision,
                                   awaitsKeyboardBlur: setKeyboardFocus != nil && nativeFocus)
        pendingFocusRequest = request
        // Force a new transition even if a native Button's pending blur has not
        // reached FocusState yet. Reassert only after that UI event finishes.
        setKeyboardFocus?(false)
        scheduleFocusRequest { [weak self, weak controller, weak host] in
            guard let self, focusRequestGeneration == generation, pendingFocusRequest === request else { return }
            pendingFocusRequest = nil
            guard let controller, let host,
                  permitsFocusRequest(controller: controller, host: host, generation: generation),
                  controller.nativeFocusRequestRevision == request.revision else { return }
            if let setKeyboardFocus { setKeyboardFocus(true) }
            else { resetNativeFocus?() }
        }
    }

    private func invalidateFocusRequest() {
        focusRequestGeneration &+= 1
        pendingFocusRequest = nil
    }

    private func detach() {
        invalidateFocusRequest()
        let previous = host
        host = nil
        guard let controller,
              Self.owners[ObjectIdentifier(controller)]?.value === self else { return }
        Self.owners.removeValue(forKey: ObjectIdentifier(controller))
        controller.requestKeyboardFocus = nil
        if let previous { controller.detach(from: previous) }
    }
}

@MainActor
private struct EntityFocusModifier: ViewModifier {
    let controller: EntityFocusController
    let isActive: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var lease = EntityFocusLease()
#if !os(tvOS) && !os(watchOS)
    @FocusState private var focused: Bool
#elseif os(tvOS)
    @Namespace private var focusScope
    @Environment(\.resetFocus) private var resetFocus
#endif

    func body(content: Content) -> some View {
        content
#if os(tvOS)
            .prefersDefaultFocus(controller.isEnabled, in: focusScope)
            .focusScope(focusScope)
#elseif !os(watchOS)
            .focusable(isActive && controller.isEnabled)
            .focused($focused)
            .onKeyPress(phases: .all) { press in
                guard lease.host != nil else { return .ignored }
                controller.refresh()
                let shortcut = !press.modifiers.intersection([.command, .control, .option]).isEmpty
                return controller.handleKey(GameInputRouter.canonicalKey(press.key),
                    pressed: press.phase != .up, isRepeat: press.phase == .repeat,
                    shift: press.modifiers.contains(.shift), shortcut: shortcut) ? .handled : .ignored
            }
            .onChange(of: focused) { _, _ in configure() }
#endif
            .onPreferenceChange(GameHostPreferenceKey.self) { references in
                MainActor.assumeIsolated { lease.bind(references) }
            }
            .onAppear {
                configure()
                lease.appear()
#if !os(tvOS) && !os(watchOS)
                if isActive && controller.isEnabled && scenePhase == .active { focused = true }
#endif
            }
            .onDisappear { lease.disappear() }
            .onChange(of: ObjectIdentifier(controller)) { _, _ in configure() }
            .onChange(of: controller.isEnabled) { _, _ in updateFocus() }
            .onChange(of: isActive) { _, _ in updateFocus() }
            .onChange(of: scenePhase) { _, _ in updateFocus() }
    }

    private func configure() {
#if os(watchOS)
        // Watch input is programmatic; there is no keyboard or GC adapter.
        let nativeFocus = true
#elseif os(tvOS)
        // UIKit's existing entity proxies own native focus on TV.
        let nativeFocus = false
#else
        let nativeFocus = focused
#endif
#if !os(tvOS) && !os(watchOS)
        let focusBinding = $focused
        lease.configure(controller, isActive: isActive && scenePhase == .active,
                        nativeFocus: nativeFocus, setKeyboardFocus: { focusBinding.wrappedValue = $0 })
#elseif os(tvOS)
        let scope = focusScope
        let reset = resetFocus
        lease.configure(controller, isActive: isActive && scenePhase == .active,
                        nativeFocus: nativeFocus, resetNativeFocus: { reset(in: scope) })
#else
        lease.configure(controller, isActive: isActive && scenePhase == .active, nativeFocus: nativeFocus)
#endif
    }

    private func updateFocus() {
#if !os(tvOS) && !os(watchOS)
        focused = isActive && controller.isEnabled && scenePhase == .active
#endif
        configure()
    }
}
