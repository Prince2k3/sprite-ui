import Observation
import SwiftUI

@MainActor @Observable
final class EntityFocusState {
    var controller: EntityFocusController?
}

@MainActor
struct EntityFocusOverlay: View {
    let state: EntityFocusState
    var body: some View {
#if !os(tvOS)
        GeometryReader { _ in
            if let controller = state.controller, controller.isEnabled,
               let frame = controller.focusFrame, let style = controller.indicator {
                let padding = style.padding.isFinite ? max(0, style.padding) : 0
                RoundedRectangle(cornerRadius: style.cornerRadius.isFinite ? max(0, style.cornerRadius) : 0)
                    .stroke(style.color, lineWidth: style.lineWidth.isFinite ? max(0, style.lineWidth) : 0)
                    .frame(width: frame.width + padding * 2, height: frame.height + padding * 2)
                    .position(x: frame.midX, y: frame.midY)
            }
        }
        .clipped()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
#endif
    }
}
