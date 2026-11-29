import Observation
import SpriteUICore
import SwiftUI

@MainActor @Observable
final class InventoryDemo {
    let focus = EntityFocusController(indicator: .init(
        color: .yellow, lineWidth: 3, padding: 4, cornerRadius: 6))
    let scene = Entity(name: "Inventory scene")
    let inventory = Entity(name: "Inventory", components:
        FocusGroupComponent(id: "inventory", wrapsNavigation: true))
    let dialog = Entity(name: "Confirm item", components:
        FocusGroupComponent(id: "confirmation", isModal: true, wrapsNavigation: true, priority: 10),
        SpriteComponent(color: .indigo, size: [292, 164]))
    let confirm = Entity(name: "Confirm", components:
        SpriteComponent(color: .green, size: [112, 44]),
        TextComponent("Confirm", font: .system(size: 18), color: .black),
        InputTargetComponent(focusOrder: 0, isDefaultFocus: true),
        AccessibilityComponent(label: "Confirm item", hint: "Closes the dialog and confirms the item.", role: .button))
    let dismiss = Entity(name: "Dismiss", components:
        SpriteComponent(color: .orange, size: [112, 44]),
        TextComponent("Dismiss", font: .system(size: 18), color: .black),
        InputTargetComponent(focusOrder: 1),
        AccessibilityComponent(label: "Dismiss confirmation", role: .button))
    let tiles: [Entity]
    private(set) var counts = [Int](repeating: 0, count: 6)
    private(set) var confirmations = 0
    private(set) var pendingIndex: Int?
    private(set) var lastAction = "No activation yet"
    @ObservationIgnored private var subscriptions: [EventSubscription] = []

    init() {
        tiles = (0..<6).map { index in
            let tile = Entity(name: "Item \(index + 1)", components:
                SpriteComponent(color: .cyan, size: [84, 52]),
                TextComponent("Item \(index + 1)", font: .system(size: 17), color: .black),
                InputTargetComponent(focusOrder: index, isDefaultFocus: index == 0),
                AccessibilityComponent(label: "Inventory item \(index + 1)", value: "0 activations",
                    hint: "Opens a confirmation dialog.", role: .button))
            tile.position = [Float(index % 3 - 1) * 96, index < 3 ? 36 : -36]
            return tile
        }
        for tile in tiles { inventory.addChild(tile) }
        let title = Entity(components: TextComponent("Confirm this item?", font: .system(size: 20)),
            AccessibilityComponent(label: "Confirm this item?", sortPriority: 1))
        title.position = [0, 42]
        confirm.position = [-66, -26]
        dismiss.position = [66, -26]
        for entity in [title, confirm, dismiss] { dialog.addChild(entity) }
        dialog.transform.zPosition = 10
        dialog.isEnabled = false
        scene.addChild(inventory)
        scene.addChild(dialog)
    }

    func install(in content: GameViewContent) {
        content.add(scene)
        subscriptions = [
            content.subscribe(to: InputEvents.Activated.self) { [weak self] event in
                self?.activated(event.entity)
            },
            content.subscribe(to: InputEvents.CancelRequested.self) { [weak self] event in
                guard let self, event.group === dialog, pendingIndex != nil else { return }
                closeDialog(message: "Confirmation cancelled")
            }
        ]
    }

    // Scale scene geometry to the actual surface, including the Watch's small screen.
    func fit(to size: CGSize) {
        let scale = Float(max(0.1, min(size.width / 328, size.height / 200)))
        let next = SIMD2<Float>(repeating: scale)
        if scene.transform.scale != next { scene.transform.scale = next }
    }

    func activatePointerTarget(_ entity: Entity, viewportID: String?) {
        // A rejected request (for example, a background tile under the modal)
        // must not activate whichever entity already has focus.
        guard focus.requestFocus(on: entity, inViewport: viewportID) else { return }
        focus.activateFocusedEntity()
    }

    private func activated(_ entity: Entity) {
        if let index = tiles.firstIndex(where: { $0 === entity }), pendingIndex == nil {
            counts[index] += 1
            tiles[index].components[AccessibilityComponent.self]?.value = "\(counts[index]) activations"
            pendingIndex = index
            lastAction = "Item \(index + 1) activated"
            // Assistive reading policy is separate from entity navigation policy.
            for tile in tiles { tile.components[AccessibilityComponent.self]?.isHidden = true }
            dialog.isEnabled = true
            // The controller selects the modal default when its geometry is ready.
        } else if entity === confirm, let index = pendingIndex {
            confirmations += 1
            closeDialog(message: "Item \(index + 1) confirmed")
        } else if entity === dismiss, pendingIndex != nil {
            closeDialog(message: "Confirmation dismissed")
        }
    }

    private func closeDialog(message: String) {
        pendingIndex = nil
        lastAction = message
        for tile in tiles { tile.components[AccessibilityComponent.self]?.isHidden = false }
        // Removing the modal scope restores the controller's saved inventory focus.
        dialog.isEnabled = false
    }
}

@MainActor
struct InventoryView: View {
    @State private var demo = InventoryDemo()

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Text("Entity navigation").font(.headline)
                gameSurface
                status
                controls
                Text(instructions).font(.caption)
                Text("Entity focus and VoiceOver focus are independent.").font(.caption)
            }
            .padding(12)
            .frame(maxWidth: contentMaxWidth)
            .frame(maxWidth: .infinity)
        }
    }

    private var status: some View {
        VStack(spacing: statusSpacing) {
            Text("Focused: \(demo.focus.focusedEntity?.name ?? "None")")
                .accessibilityIdentifier("focus-status")
            Text(demo.pendingIndex == nil ? "Dialog: closed" : "Dialog: open")
                .accessibilityIdentifier("dialog-status")
            Text("Activations: \(demo.counts.map { String($0) }.joined(separator: ","))")
                .accessibilityIdentifier("activation-status")
            Text("Confirmations: \(demo.confirmations)")
                .accessibilityIdentifier("confirmation-status")
            Text(demo.lastAction).accessibilityIdentifier("action-status")
        }
        #if os(tvOS)
        .font(.caption)
        #endif
    }

    private var gameSurface: some View {
        GeometryReader { geometry in
            GameView { content in
                demo.install(in: content)
                demo.fit(to: geometry.size)
            } update: { _ in
                demo.fit(to: geometry.size)
            }
            .entityFocus(demo.focus)
            .background(.black)
            #if !os(tvOS)
            .simultaneousGesture(TapGesture().targetedToAnyEntity().onEnded { target in
                demo.activatePointerTarget(target.entity, viewportID: target.viewportID)
            })
            #endif
        }
        .frame(height: surfaceHeight)
    }

    private var controls: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: controlMinimumWidth), spacing: controlSpacing)],
                  spacing: controlSpacing) {
            Button("Previous") { demo.focus.move(.previous) }
                .accessibilityIdentifier("previous-focus")
            Button("Next") { demo.focus.move(.next) }
                .accessibilityIdentifier("next-focus")
            Button("Activate") { demo.focus.activateFocusedEntity() }
                .accessibilityIdentifier("activate-focus")
            Button("Cancel") { demo.focus.cancel() }
                .accessibilityIdentifier("cancel-focus")
            Button("Default focus") {
                demo.focus.requestDefaultFocus(inGroup: demo.pendingIndex == nil ? "inventory" : "confirmation")
            }
            .accessibilityIdentifier("default-focus")
            Button("Clear focus") { demo.focus.clearFocus() }
                .accessibilityIdentifier("clear-focus")
        }
    }

    private var contentMaxWidth: CGFloat {
        #if os(tvOS)
        1200
        #else
        720
        #endif
    }

    private var controlMinimumWidth: CGFloat {
        #if os(tvOS)
        300
        #else
        110
        #endif
    }

    private var controlSpacing: CGFloat {
        #if os(tvOS)
        24
        #else
        8
        #endif
    }

    private var statusSpacing: CGFloat {
        #if os(tvOS)
        4
        #else
        10
        #endif
    }

    private var surfaceHeight: CGFloat {
        #if os(watchOS)
        130
        #elseif os(tvOS)
        360
        #else
        260
        #endif
    }

    private var instructions: String {
        #if os(watchOS)
        "Use Previous, Next, Activate, and Cancel. Watch navigation is programmatic only."
        #elseif os(tvOS)
        "Use Remote directions and Select. Menu cancels a confirmation and restores inventory focus."
        #else
        "Use arrows or Tab / Shift-Tab, Return or Space to activate, and Escape to cancel. Default focus returns keyboard input to the game."
        #endif
    }
}
