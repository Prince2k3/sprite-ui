import ECSCore
@_spi(Backend) import SpriteBackend
import SwiftUI

/// Transparent semantic views leave native touch/remote input with the game.
/// They share the same surface coordinates as the rendered scene and attachments.
@MainActor
struct EntityAccessibilityOverlay: View {
    let session: EntityAccessibilitySession
    @AccessibilityFocusState private var focused: EntityAccessibilitySession.Key?

    var body: some View {
        GeometryReader { _ in
            ZStack(alignment: .topLeading) {
                ForEach(session.entries) { entry in
                    item(entry)
                        .frame(width: entry.region.frame.width, height: entry.region.frame.height)
                        .position(x: entry.region.frame.midX, y: entry.region.frame.midY)
                        .accessibilityFocused($focused, equals: entry.id)
                }
            }
        }
        .allowsHitTesting(false)
        .onChange(of: focused) { _, next in session.focus(next) }
        .onChange(of: session.focused) { _, next in
            if focused != next { focused = next }
        }
        .onAppear { session.refresh() }
        .onDisappear { session.cancel() }
    }

    private func item(_ entry: EntityAccessibilitySession.Entry) -> some View {
        let semantics = entry.region.component
        let interactive = semantics.role == .button || semantics.role == .adjustable || !semantics.actions.isEmpty
        let disabled = !semantics.isEnabled || (interactive && !session.canPerform(entry.id))
        return actionable(entry)
            .accessibilityLabel(Text(semantics.label))
            .accessibilityValue(Text(semantics.value ?? ""))
            .accessibilityHint(Text(semantics.hint ?? ""))
            .accessibilityRespondsToUserInteraction(interactive)
            .accessibilityIdentifier("spriteui-accessibility-\(entry.id.entityID)-\(entry.id.viewportID)")
            .accessibilitySortPriority(semantics.sortPriority.isFinite ? semantics.sortPriority : 0)
            .accessibilityAddTraits(semantics.isSelected ? .isSelected : [])
            .disabled(disabled)
            .accessibilityActions { namedActions(entry) }
    }

    private func namedActions(_ entry: EntityAccessibilitySession.Entry) -> some View {
        let actions: [AccessibilityComponent.Action] = entry.region.component.actions
        let enabled = session.canPerform(entry.id)
        return ForEach(actions, id: \.id) { action in
            EntityAccessibilityActionButton(session: session, key: entry.id, action: action, enabled: enabled)
        }
    }

    @ViewBuilder private func actionable(_ entry: EntityAccessibilitySession.Entry) -> some View {
        let element = Color.clear.accessibilityElement(children: .ignore)
        switch entry.region.component.role {
        case .button:
            element.accessibilityAddTraits(.isButton)
                .accessibilityAction(.default) { _ = session.activate(entry.id) }
        case .adjustable:
            element.accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: _ = session.perform(.increment, on: entry.id)
                case .decrement: _ = session.perform(.decrement, on: entry.id)
                @unknown default: break
                }
            }
        case .image: element.accessibilityAddTraits(.isImage)
        case .text: element.accessibilityAddTraits(.isStaticText)
        }
    }
}

@MainActor private struct EntityAccessibilityActionButton: View {
    let session: EntityAccessibilitySession
    let key: EntityAccessibilitySession.Key
    let action: AccessibilityComponent.Action
    let enabled: Bool
    var body: some View {
        Button {
            _ = session.perform(AccessibilityEvents.ActionRequested.Action.custom(action.id), on: key)
        } label: { Text(verbatim: action.label) }
        .disabled(!enabled)
    }
}
