#if os(watchOS)
@_spi(Backend) import SpriteBackend
import ECSCore
import SpriteKit
import SwiftUI

@MainActor @Observable
final class WatchPresentationState {
    var isActive = false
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

    var body: some View {
        let scale = displayScale
        let regions = surfaceRegions ?? []
        host.runUpdate(update)
        return SpriteView(scene: host.renderer, isPaused: !host.watchPresentation.isActive)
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
            .onChange(of: debug.map(ObjectIdentifier.init)) { _, _ in configure() }
            .onChange(of: surfaceRegions) { _, _ in configure() }
    }

    private func configure() {
        host.surfaceRegions = surfaceRegions
        host.configureDebugController(debug)
    }
}
#endif
