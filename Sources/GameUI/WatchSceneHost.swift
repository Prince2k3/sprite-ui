#if os(watchOS)
@_spi(Backend) import SpriteBackend
import ECSCore
import SpriteKit
import SwiftUI

@MainActor @Observable
final class WatchPresentationState {
    var isActive = false
    @ObservationIgnored var input: WatchManipulationInput?
}

/// SpriteView owns the native frame loop. In particular, never call update(_:) or
/// World.update from a timer or from SwiftUI's update closure here.
@MainActor
struct WatchSceneHost: View {
    let host: GameHost
    let update: GameView.Update?
    let debug: SceneDebugController?
    let surfaceRegions: [GameSurfaceGeometry.ReservedRegion]?
    @Environment(\.displayScale) private var displayScale
    @Environment(\.scenePhase) private var scenePhase
    @GestureState private var hasContact = false
    @State private var triedScrolling = false
    @State private var isScrolling = false

    var body: some View {
        let scale = displayScale
        let regions = surfaceRegions ?? []
        host.runUpdate(update)
        return SpriteView(scene: host.renderer, isPaused: !host.watchPresentation.isActive)
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .updating($hasContact) { _, active, _ in active = true }
                    .onChanged { value in
                        changeContact(value)
                    }
                    .onEnded { value in
                        changeContact(value)
                        if isScrolling { host.scrollInput.end() }
                        else { host.watchPresentation.input?.finish() }
                        triedScrolling = false; isScrolling = false
                    }
            )
            .onGeometryChange(for: GameSurfaceGeometry.self) { geometry in
                let insets = geometry.safeAreaInsets
                return GameSurfaceGeometry(size: geometry.size, displayScale: scale,
                    safeAreaInsets: .init(top: insets.top, left: insets.leading,
                                          bottom: insets.bottom, right: insets.trailing),
                    reservedRegions: regions)
            } action: { geometry in
                host.updateSurfaceGeometry(geometry)
            }
            .onAppear { configure() }
            .onChange(of: hasContact) { _, active in
                if !active { cancelContact() }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase != .active { cancelContact() }
            }
            .onChange(of: host.watchPresentation.isActive) { _, active in
                if !active { cancelContact() }
            }
            .onDisappear { cancelContact() }
            .onChange(of: debug.map(ObjectIdentifier.init)) { _, _ in configure() }
            .onChange(of: surfaceRegions) { _, _ in configure() }
    }

    private func configure() {
        if host.watchPresentation.input == nil {
            host.watchPresentation.input = WatchManipulationInput(host: host)
        }
        host.surfaceRegions = surfaceRegions
        host.configureDebugController(debug)
    }

    private func changeContact(_ value: DragGesture.Value) {
        if !triedScrolling, hypot(value.translation.width, value.translation.height) >= 10 {
            triedScrolling = true
            isScrolling = host.scrollInput.begin(at: value.startLocation)
            if isScrolling { host.watchPresentation.input?.finish(cancelled: true) }
        }
        if isScrolling { _ = host.scrollInput.drag(to: value.location) }
        else { host.watchPresentation.input?.change(start: value.startLocation, location: value.location, sampleTime: value.time) }
    }

    private func cancelContact() {
        host.scrollInput.cancel()
        host.watchPresentation.input?.finish(cancelled: true)
        triedScrolling = false; isScrolling = false
    }
}
#endif
