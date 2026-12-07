import Foundation
import Observation
import SpriteUI
import SwiftUI

@main
@MainActor
struct PlatformSupportApp: App {
    var body: some Scene {
        WindowGroup {
            if ProcessInfo.processInfo.arguments.contains("--symbols") { SymbolGallery() }
            else { PlatformSceneView() }
        }
    }
}

#if os(tvOS)
@MainActor @Observable
private final class PlatformScene {
    static let gameplaySelect = InputAction("gameplaySelect")
    let input = InputController(contexts: [InputActionMap(name: "Play", bindings: [
        InputBinding(gameplaySelect, control: .gamepadButton(.south))
    ])])
    private(set) var gameplayActions = 0
    let tiles: [Entity] = (0..<6).map { index in
        let tile = Entity(name: "Tile \(index + 1)", components:
            SpriteComponent(color: .cyan, size: [220, 140]),
            TextComponent("Tile \(index + 1): 0", font: .system(size: 28), color: .black),
            InputTargetComponent())
        tile.position = [Float(index % 3 - 1) * 280, index < 3 ? 100 : -100]
        return tile
    }
    var isPaused = false
    private(set) var focused: Entity?
    private(set) var lastFocused: Entity?
    private(set) var counts: [Entity.ID: Int] = [:]
    private(set) var status = "Use Siri Remote directions, then Select a tile"
    @ObservationIgnored private weak var world: World?
    @ObservationIgnored private var subscriptions: [EventSubscription] = []
    @ObservationIgnored private var actions: InputSubscription?

    var canDisable: Bool {
        lastFocused?.components[InputTargetComponent.self]?.isEnabled == true
    }

    func install(in content: GameViewContent) {
        world = content.world
        actions = input.observe(action: Self.gameplaySelect) { [weak self] event in
            if event.phase == .pressed { self?.gameplayActions += 1 }
        }
        for tile in tiles { content.add(tile) }
        subscriptions = [
            content.subscribe(to: InputEvents.FocusChanged.self) { [weak self] event in
                guard let self, tiles.contains(where: { $0 === event.entity }) else { return }
                if event.isFocused {
                    focused = event.entity
                    lastFocused = event.entity
                } else if focused === event.entity {
                    focused = nil
                }
                updateAppearance(of: event.entity)
            },
            content.subscribe(to: InputEvents.Activated.self) { [weak self] event in
                guard let self, tiles.contains(where: { $0 === event.entity }) else { return }
                counts[event.entity.id, default: 0] += 1
                let count = counts[event.entity.id, default: 0]
                status = "\(event.entity.name) activated \(count) time(s)"
                updateAppearance(of: event.entity)
            }
        ]
    }

    func togglePause() {
        isPaused.toggle()
        world?.isPaused = isPaused
        status = isPaused ? "Paused" : "Use Siri Remote directions, then Select a tile"
    }

    func disableLastFocused() {
        guard let tile = lastFocused else { return }
        tile.components.set(InputTargetComponent(isEnabled: false))
        updateAppearance(of: tile)
        status = "\(tile.name) disabled; Reset restores all tiles"
    }

    func reset() {
        counts = [:]
        for tile in tiles {
            tile.components.set(InputTargetComponent())
            updateAppearance(of: tile)
        }
        status = "Counts reset; all tiles enabled"
    }

    private func updateAppearance(of tile: Entity) {
        let enabled = tile.components[InputTargetComponent.self]?.isEnabled == true
        let color: Color = enabled ? (focused === tile ? .yellow : .cyan) : .gray
        tile.components.set(SpriteComponent(color: color, size: [220, 140]))
        tile.components.set(TextComponent("\(tile.name): \(counts[tile.id, default: 0])",
                                          font: .system(size: 28), color: .black))
    }
}

@MainActor
private struct PlatformSceneView: View {
    @State private var scene = PlatformScene()

    var body: some View {
        VStack(spacing: 20) {
            Text("SpriteUI Remote Focus").font(.headline)
            GameView { content in scene.install(in: content) }
                .frame(height: 440)
                .gameInput(scene.input)
            Text("Focus: \(scene.focused?.name ?? "SwiftUI controls")")
                .accessibilityIdentifier("remote-focus-status")
            Text(scene.status)
                .accessibilityIdentifier("platform-activation-status")
            Text("Gameplay actions: \(scene.gameplayActions)")
                .accessibilityIdentifier("platform-gameplay-actions")
            HStack(spacing: 30) {
                Button(scene.isPaused ? "Resume" : "Pause") { scene.togglePause() }
                    .accessibilityIdentifier("platform-pause")
                Button("Reset") { scene.reset() }
                    .accessibilityIdentifier("platform-reset")
                Button("Disable \(scene.lastFocused?.name ?? "last focused tile")") {
                    scene.disableLastFocused()
                }
                .disabled(!scene.canDisable)
                .accessibilityIdentifier("platform-disable-target")
            }
            .buttonStyle(.bordered)
        }
        .padding(40)
    }
}
#elseif os(watchOS)
@MainActor @Observable
private final class WatchTouchScene {
    let token = Entity(name: "Watch token", components:
        SpriteComponent(color: .cyan, size: [36, 36]), InputTargetComponent(),
        ManipulationComponent(operations: .translation,
            translationBounds: .init(min: [-48, -26], max: [48, 26])))
    var taps = 0
    var dragEvents = 0
    var position = SIMD2<Float>.zero
    @ObservationIgnored private var changes: EventSubscription?
    func install(in content: GameViewContent) {
        content.add(token)
        changes = content.subscribe(to: ManipulationEvents.Changed.self, on: token) { [weak self] event in
            self?.position = event.transform.translation
        }
    }
}

@MainActor
private struct PlatformSceneView: View {
    @State private var scene = WatchTouchScene()
    var body: some View {
        VStack(spacing: 4) {
            Text("Tap & drag").font(.caption)
            GameView { content in scene.install(in: content) }
                .frame(height: 92)
                .simultaneousGesture(TapGesture().targetedToEntity(scene.token).onEnded { _ in
                    scene.taps += 1
                })
                .simultaneousGesture(DragGesture().targetedToEntity(scene.token).onChanged { _ in
                    scene.dragEvents += 1
                })
            Text("Taps: \(scene.taps) · Drags: \(scene.dragEvents)")
                .font(.caption2).accessibilityIdentifier("watch-touch-counts")
            Text("x \(Int(scene.position.x)) · y \(Int(scene.position.y))")
                .font(.caption2.monospacedDigit()).accessibilityIdentifier("watch-token-position")
        }.padding(4)
    }
}
#else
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
#endif
