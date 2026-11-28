import Foundation
import Observation
import SpriteUI
import SwiftUI

@main
@MainActor
struct PlatformSupportApp: App {
    var body: some Scene {
        WindowGroup { PlatformSceneView() }
    }
}

private struct Patrol: Component {
    var speed: Float = 45
}

@MainActor
private struct PatrolSystem: System {
    private let movers = EntityQuery(where: .has(Patrol.self))
    init(world: World) {}

    func update(context: UpdateContext) {
        for entity in context.entities(matching: movers) {
            guard var patrol = entity.components[Patrol.self] else { continue }
            entity.position.x += patrol.speed * Float(context.deltaTime)
            if entity.position.x > 60 {
                entity.position.x = 60
                patrol.speed = -abs(patrol.speed)
            } else if entity.position.x < -60 {
                entity.position.x = -60
                patrol.speed = abs(patrol.speed)
            }
            entity.components.set(patrol)
        }
    }
}

@MainActor @Observable
private final class PlatformScene {
    let player = Entity(name: "player", components:
        SpriteComponent(color: .cyan, size: [20, 20]), Patrol())
    var isPaused = false
    private(set) var frames = 0
    @ObservationIgnored private weak var world: World?
    @ObservationIgnored private var updates: EventSubscription?
    @ObservationIgnored private var totalFrames = 0
    @ObservationIgnored private var publicationTime: TimeInterval = 0

    func install(in content: GameViewContent) {
        world = content.world
        content.add(player)
        content.world.addSystem(PatrolSystem.self)
        updates = content.subscribe(to: WorldEvents.Update.self) { [weak self] event in
            guard let self else { return }
            totalFrames += 1
            publicationTime += event.deltaTime
            if publicationTime >= 0.5 {
                frames = totalFrames
                publicationTime = 0
            }
        }
    }

    func togglePause() {
        isPaused.toggle()
        world?.isPaused = isPaused
    }

    func reset() {
        player.position = .zero
        player.components.set(Patrol())
        totalFrames = 0
        frames = 0
        publicationTime = 0
    }
}

@MainActor
private struct PlatformSceneView: View {
    @State private var scene = PlatformScene()

    var body: some View {
        VStack(spacing: 8) {
            Text("SpriteUI").font(.headline)
            GameView { content in scene.install(in: content) }
                .frame(minHeight: 60)
                .accessibilityLabel("Cyan square patrolling left and right")
            Text("Frames: \(scene.frames)")
                .font(.caption.monospacedDigit())
                .accessibilityIdentifier("platform-frame-count")
            HStack {
                Button(scene.isPaused ? "Resume" : "Pause") { scene.togglePause() }
                    .accessibilityIdentifier("platform-pause")
                Button("Reset") { scene.reset() }
                    .accessibilityIdentifier("platform-reset")
            }
            .buttonStyle(.bordered)
        }
        .padding(8)
    }
}
