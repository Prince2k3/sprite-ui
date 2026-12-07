import Observation
import SpriteUICore
import SwiftUI

/// Launch any platform scheme with --symbols to see sprites, not SwiftUI image overlays.
@MainActor struct SymbolGallery: View {
    @State private var scene = SymbolGalleryScene()

    var body: some View {
        VStack(spacing: 8) {
            Text("SF Symbols in SpriteUI").font(.headline)
            GameView { content in
                scene.world = content.world
                await scene.reload()
            }
            .onGeometryChange(for: CGSize.self) { $0.size } action: { scene.layout($0) }
            Button(scene.bold ? "Use regular weight" : "Use bold weight") {
                scene.bold.toggle()
                Task { await scene.reload() }
            }
            .buttonStyle(.bordered)
        }
        .padding(12)
        .background(.black)
        .preferredColorScheme(.dark)
        .alert("Could not render symbols", isPresented: Binding(get: { scene.error != nil }, set: {
            if !$0 { scene.error = nil }
        })) {
            Button("OK", role: .cancel) { scene.error = nil }
        } message: { Text(scene.error ?? "") }
    }
}

@MainActor @Observable private final class SymbolGalleryScene {
    var bold = false
    var error: String?
    @ObservationIgnored weak var world: World?
    @ObservationIgnored private var entities: [Entity] = []
    @ObservationIgnored private var viewSize = CGSize(width: 300, height: 300)
    @ObservationIgnored private var generation = 0

    func reload() async {
        guard let world else { return }
        generation += 1
        let current = generation
        var next: [Entity] = []
        do {
            for mode in SymbolConfiguration.RenderingMode.allCases {
                #if os(watchOS)
                let pointSize: Float = 28
                #else
                let pointSize: Float = 48
                #endif
                let texture = try await ResourceLibrary.shared.texture(systemName: "cloud.sun.fill", configuration:
                    .init(pointSize: pointSize, weight: bold ? .black : .regular,
                          renderingMode: mode, colors: [.cyan, .orange, .white], displayScale: 3))
                guard current == generation, !Task.isCancelled else { return }
                let entity = Entity(name: mode.rawValue, components: SpriteComponent(texture: texture))
                let label = Entity(components: TextComponent(mode.rawValue, font: .system(size: 11), color: .white))
                label.position.y = -pointSize - 12
                entity.addChild(label)
                next.append(entity)
            }
            for entity in entities { entity.removeFromParent() }
            entities = next
            for entity in entities { world.addEntity(entity) }
            layout(viewSize)
            error = nil
        } catch { if current == generation, !Task.isCancelled { self.error = String(describing: error) } }
    }

    func layout(_ size: CGSize) {
        viewSize = size
        for (index, entity) in entities.enumerated() {
            entity.position = [Float(index % 2 == 0 ? -1 : 1) * Float(size.width) / 4,
                               Float(index < 2 ? 1 : -1) * Float(size.height) / 4 + 12]
        }
    }
}
