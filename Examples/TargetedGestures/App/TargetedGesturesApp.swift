import Observation
import SpriteUICore
import SwiftUI

private struct GemComponent: Component { let index: Int }

@MainActor @Observable
private final class GemBoard {
    var taps = 0
    var lastGem = "None"
    @ObservationIgnored let gems = (0..<4).map { index in
        let entity = Entity(name: "Gem \(index + 1)", components:
            SpriteComponent(color: index == 0 ? .cyan : .indigo, size: [165, 165]),
            InputTargetComponent(), CollisionComponent(shape: .circle(radius: 90.5)),
            GemComponent(index: index))
        entity.position = [index % 2 == 0 ? -85 : 85, index < 2 ? 85 : -85]
        return entity
    }
    @ObservationIgnored var renderer: SpriteRenderer?
    func install(_ content: GameViewContent) {
        let board = Entity(name: "Board")
        gems.forEach { board.addChild($0) }
        content.add(board); renderer = content.renderer
    }
    func tapped(_ entity: Entity) { taps += 1; lastGem = entity.name }
}

@MainActor private struct GemBoardView: View {
    @State private var board = GemBoard()
    @State private var generation = 0
    @State private var shifted = false
    private let arguments = ProcessInfo.processInfo.arguments
    var body: some View {
        VStack {
            Text("Taps: \(board.taps)").accessibilityIdentifier("tap-count")
            Text("Target: \(board.lastGem)").accessibilityIdentifier("tap-target")
            HStack {
                Button("Recreate host") { generation += 1 }.accessibilityIdentifier("recreate-host")
                Button("Move board") { shifted.toggle() }.accessibilityIdentifier("move-board")
            }
            if arguments.contains("--nested") {
                GeometryReader { geometry in
                    ZStack { VStack { sizedBoard } }
                        .frame(width: geometry.size.width, height: geometry.size.height)
                }
            } else { sizedBoard }
        }
    }
    private var sizedBoard: some View {
        boardWithGesture
            .offset(x: shifted ? 20 : 0, y: shifted ? 25 : 0)
            .frame(width: 385, height: 385)
            .overlay(alignment: .topLeading) {
                // A visible, non-intercepting probe gives UI tests a stable tap
                // coordinate inside Gem 1, including the smaller outer frame.
                Text("+").foregroundStyle(.white)
                    .accessibilityIdentifier("tap-probe")
                    .position(x: 132.5, y: 132.5)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .bottom) {
                if arguments.contains("--overlay") {
                    Text("Board overlay").allowsHitTesting(false)
                }
            }
            .frame(width: arguments.contains("--tight-frame") ? 165 : 385,
                   height: arguments.contains("--tight-frame") ? 165 : 385)
    }
    @ViewBuilder private var boardWithGesture: some View {
        let game = GameView { content in board.install(content) } update: { _ in }
            .id(generation)
        if arguments.contains("--wrapper") {
            targeted(VStack { game })
        } else {
            targeted(game)
        }
    }
    @ViewBuilder private func targeted<Content: View>(_ game: Content) -> some View {
        if arguments.contains("--high-priority") {
            game.highPriorityGesture(SpatialTapGesture().targetedToEntity(where: .has(GemComponent.self)).onEnded { board.tapped($0.entity) })
        } else if arguments.contains("--void") {
            game.gesture(TapGesture().targetedToAnyEntity().onEnded { board.tapped($0.entity) })
        } else if arguments.contains("--drag") {
            game.gesture(DragGesture(minimumDistance: 5).targetedToAnyEntity().onEnded { board.tapped($0.entity) })
        } else if arguments.contains("--manual") {
            game.gesture(SpatialTapGesture().onEnded { value in
                guard let renderer = board.renderer else { return }
                let p = renderer.scenePoint(fromView: value.location)
                if let hit = renderer.inputTarget(at: CGPoint(x: CGFloat(p.x), y: CGFloat(p.y))) { board.tapped(hit) }
            })
        } else if arguments.contains("--direct") {
            game.gesture(SpatialTapGesture().targetedToEntity(board.gems[0]).onEnded { board.tapped($0.entity) })
        } else if arguments.contains("--simultaneous") {
            game.simultaneousGesture(SpatialTapGesture().targetedToEntity(where: .has(GemComponent.self)).onEnded { board.tapped($0.entity) })
        } else {
            game.gesture(SpatialTapGesture().targetedToEntity(where: .has(GemComponent.self)).onEnded { board.tapped($0.entity) })
        }
    }
}

@main @MainActor
struct TargetedGesturesApp: App {
    var body: some Scene {
        WindowGroup {
            if ProcessInfo.processInfo.arguments.contains("--navigation") {
                NavigationStack {
                    GemBoardView()
                        .navigationTitle("Board")
                        .toolbar {
                            NavigationLink("Cover board") { Text("Covered").navigationTitle("Cover") }
                                .accessibilityIdentifier("cover-board")
                        }
                }
            } else { GemBoardView() }
        }
    }
}
