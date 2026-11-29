import Observation
import SpriteUICore
import SwiftUI

@MainActor @Observable
final class TreasureDemo {
    static let fillChargeID = "fill-charge"

    let treasure = Entity(name: "Treasure", components:
        SpriteComponent(color: .yellow, size: [148, 44]),
        InputTargetComponent(), ParticleEmitterComponent.sparks())
    let charge = Entity(name: "Charge", components:
        SpriteComponent(color: .cyan, size: [148, 40]))
    let status = Entity(name: "Score")
    let camera = Entity(components: CameraComponent())

    private(set) var coins = 0
    private(set) var chargeLevel = 1
    var hideTreasure = false { didSet { refresh() } }
    var disableItems = false { didSet { refresh() } }
    var isPaused = false {
        didSet {
            world?.isPaused = isPaused
            refresh()
        }
    }

    @ObservationIgnored private weak var world: World?
    @ObservationIgnored private var subscriptions: [EventSubscription] = []

    init() {
        treasure.position = [0, 52]
        charge.position = [0, -6]
        status.position = [0, -66]
        refresh()
    }

    func install(in content: GameViewContent) {
        world = content.world
        content.world.isPaused = isPaused
        for entity in [treasure, charge, status, camera] { content.add(entity) }
        subscriptions = [
            content.subscribe(to: InputEvents.Activated.self, on: treasure) { [weak self] event in
                guard let self, event.entity === treasure, canAct else { return }
                coins += chargeLevel
                treasure.components[ParticleEmitterComponent.self]?.burst(12)
                camera.components[CameraComponent.self]?.shake(0.3)
                refresh()
            },
            content.subscribe(to: AccessibilityEvents.ActionRequested.self, on: charge) { [weak self] event in
                guard let self, event.entity === charge, canAct else { return }
                switch event.action {
                case .increment: chargeLevel = min(3, chargeLevel + 1)
                case .decrement: chargeLevel = max(1, chargeLevel - 1)
                case .custom(Self.fillChargeID): chargeLevel = 3
                case .custom: return
                }
                refresh()
            }
        ]
    }

    private var canAct: Bool {
        guard let world else { return false }
        return !disableItems && !world.isPaused && world.timeScale > 0
    }

    // Pointer input explicitly joins the same event path as assistive activation
    // and tvOS Select. AccessibilityComponent alone does not install a gesture.
    func activate(_ entity: Entity, viewportID: String?) {
        guard entity === treasure, treasure.isActive, canAct, let world else { return }
        world.publish(InputEvents.Activated(entity: treasure, viewportID: viewportID), from: treasure)
    }

    // Native SwiftUI buttons also offer charge controls without VoiceOver.
    func request(_ action: AccessibilityEvents.ActionRequested.Action) {
        guard charge.isActive, canAct, let world else { return }
        world.publish(AccessibilityEvents.ActionRequested(entity: charge, action: action,
                                                        viewportID: "main"), from: charge)
    }

    func reset() {
        coins = 0
        chargeLevel = 1
        hideTreasure = false
        disableItems = false
        isPaused = false
        camera.components[CameraComponent.self]?.trauma = 0
        refresh()
    }

    private func refresh() {
        treasure.components.set(TextComponent("Collect treasure", font: .system(size: 16), color: .black))
        treasure.components.set(AccessibilityComponent(
            label: "Collect treasure", value: "\(coins) coins",
            hint: "Adds \(chargeLevel) coins at the current charge.", role: .button,
            isHidden: hideTreasure, isEnabled: !disableItems, sortPriority: 3))
        treasure.components.set(InputTargetComponent(isEnabled: !disableItems))
        charge.components.set(TextComponent("Charge: \(chargeLevel) of 3", font: .system(size: 16), color: .black))
        charge.components.set(AccessibilityComponent(
            label: "Treasure charge", value: "\(chargeLevel) of 3",
            hint: "Adjusts the coins earned per collection.", role: .adjustable,
            isEnabled: !disableItems, isSelected: chargeLevel == 3, sortPriority: 2,
            actions: [.init(id: Self.fillChargeID, label: "Fully charge")]))
        let score = "Coins: \(coins)\(isPaused ? " · Paused" : "")"
        status.components.set(TextComponent(score, font: .system(size: 16), maxWidth: 160,
                                            numberOfLines: 0))
        status.components.set(AccessibilityComponent(label: "Score", value: score, sortPriority: 1))
    }
}

@MainActor
struct TreasureDemoView: View {
    @State private var demo = TreasureDemo()
    @State private var forceReduceMotion = false

    var body: some View {
        @Bindable var controls = demo
        ScrollView {
            VStack(spacing: 12) {
                Text("Accessible treasure").font(.headline)
                gameSurface
                    .gameAccessibilitySettings(.init(reduceMotion: forceReduceMotion))
                Text("Collect treasure, or adjust its charge using VoiceOver actions or the buttons below.")
                    .font(.caption)
                Button("Decrease charge") { demo.request(.decrement) }
                    .disabled(demo.disableItems || demo.isPaused || demo.chargeLevel == 1)
                    .accessibilityIdentifier("decrease-charge")
                Button("Increase charge") { demo.request(.increment) }
                    .disabled(demo.disableItems || demo.isPaused || demo.chargeLevel == 3)
                    .accessibilityIdentifier("increase-charge")
                Button("Fully charge") { demo.request(.custom(TreasureDemo.fillChargeID)) }
                    .disabled(demo.disableItems || demo.isPaused)
                    .accessibilityIdentifier("fully-charge")
                Toggle("Hide treasure from VoiceOver", isOn: $controls.hideTreasure)
                    .accessibilityIdentifier("hide-treasure")
                Toggle("Disable game items", isOn: $controls.disableItems)
                    .accessibilityIdentifier("disable-items")
                Toggle("Pause game", isOn: $controls.isPaused)
                    .accessibilityIdentifier("pause-game")
                Toggle("Force Reduce Motion", isOn: $forceReduceMotion)
                    .accessibilityIdentifier("force-reduce-motion")
                Button("Reset game", action: demo.reset)
                    .accessibilityIdentifier("reset-game")
            }
            .frame(maxWidth: 440)
            .padding(8)
            .frame(maxWidth: .infinity)
        }
    }

    private var gameSurface: some View {
        GameView { content in demo.install(in: content) }
            .frame(height: surfaceHeight)
            .background(.black)
            #if !os(tvOS)
            .simultaneousGesture(TapGesture().targetedToAnyEntity().onEnded { target in
                demo.activate(target.entity, viewportID: target.viewportID)
            })
            #endif
    }

    private var surfaceHeight: CGFloat {
        #if os(watchOS)
        184
        #else
        300
        #endif
    }
}
