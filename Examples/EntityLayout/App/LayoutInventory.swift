import Observation
import SpriteUICore
import SwiftUI

enum InventoryArrangement: String, CaseIterable, Identifiable {
    case grid = "Grid", row = "Row", column = "Column"
    var id: Self { self }
}

@MainActor @Observable
final class LayoutInventory {
    let focus = EntityFocusController(indicator: .init(
        color: .yellow, lineWidth: 2, padding: 2, cornerRadius: 4))
    let scene = Entity(name: "Layout scene")
    // This sibling stays fixed. A scroll container only translates its children;
    // putting a background among those children would make it scroll too.
    let background = Entity(name: "Viewport background", components:
        SpriteComponent(color: .indigo.opacity(0.4), size: [280, 200]))
    let inventory = Entity(name: "Inventory", components:
        EntityLayoutComponent(arrangement: .grid(columns: 3), itemSize: [80, 44],
            spacing: [8, 8], padding: 8, alignment: .leading,
            anchorPoint: [0.5, 0.5], isEnabled: true),
        ScrollContainerComponent(size: [280, 200], contentSize: nil,
            axes: .vertical, offset: .zero, isEnabled: true,
            scrollsToFocusedEntity: true),
        FocusGroupComponent(id: "inventory"))
    let items: [Entity]
    private(set) var arrangement = InventoryArrangement.grid
    private(set) var counts = [Int](repeating: 0, count: 24)
    private(set) var scrollOffset = SIMD2<Float>.zero
    @ObservationIgnored private var subscriptions: [EventSubscription] = []

    init() {
        items = (0..<24).map { index in
            Entity(name: "Item \(index + 1)", components:
                SpriteComponent(color: .cyan, size: [80, 44]),
                TextComponent("Item \(index + 1)", font: .system(size: 14), color: .black),
                InputTargetComponent(focusOrder: index, isDefaultFocus: index == 0),
                AccessibilityComponent(label: "Inventory item \(index + 1)",
                    value: "0 selections", hint: "Selects this item.", role: .button))
        }
        // No wrapper: layout and scroll both operate on these direct children.
        for item in items { inventory.addChild(item) }
        scene.addChild(background)
        scene.addChild(inventory)
    }

    func install(in content: GameViewContent) {
        content.add(scene)
        subscriptions = [
            content.subscribe(to: InputEvents.Activated.self) { [weak self] event in
                self?.select(event.entity)
            },
            content.subscribe(to: RenderingEvents.DidUpdate.self) { [weak self] _ in
                self?.readOffset()
            }
        ]
    }

    func arrange(_ value: InventoryArrangement) {
        guard arrangement != value else { return }
        arrangement = value
        guard var layout = inventory.components[EntityLayoutComponent.self],
              var scroll = inventory.components[ScrollContainerComponent.self] else { return }
        switch value {
        case .grid: layout.arrangement = .grid(columns: 3)
        case .row: layout.arrangement = .row
        case .column: layout.arrangement = .column
        }
        scroll.axes = value == .row ? .horizontal : .vertical
        scroll.offset = .zero
        inventory.components.set(layout)
        inventory.components.set(scroll)
        // Content size stays nil: the engine derives it from the new layout.
        readOffset()
    }

    func fit(to size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        // Keep the 80 x 44 artwork and layout cells in logical scene units.
        // Scale only the scene on narrow surfaces so all three columns fit Watch.
        let scale = Float(min(1, size.width / 296))
        let surface = SIMD2<Float>(Float(size.width), Float(size.height)) / scale
        let viewport: SIMD2<Float> = [min(280, surface.x - 16), min(200, surface.y - 16)]
        guard viewport.x > 0, viewport.y > 0 else { return }
        scene.transform.scale = SIMD2(repeating: scale)
        inventory.components[ScrollContainerComponent.self]?.size = viewport
        inventory.position = [0, (surface.y - viewport.y) / 2 - 8]
        background.position = inventory.position
        background.components[SpriteComponent.self]?.size = viewport
    }

    func scroll(forward: Bool) {
        let amount: Float = forward ? 80 : -80
        let delta: SIMD2<Float> = arrangement == .row ? [amount, 0] : [0, amount]
        _ = inventory.scroll(by: delta)
        readOffset()
    }

    func activatePointerTarget(_ entity: Entity, viewportID: String?) {
        guard focus.requestFocus(on: entity, inViewport: viewportID) else { return }
        focus.activateFocusedEntity()
    }

    private func select(_ entity: Entity) {
        guard let index = items.firstIndex(where: { $0 === entity }) else { return }
        counts[index] += 1
        entity.components[AccessibilityComponent.self]?.value = "\(counts[index]) selections"
        entity.components[AccessibilityComponent.self]?.isSelected = true
    }

    private func readOffset() {
        let next = inventory.components[ScrollContainerComponent.self]?.offset ?? .zero
        if scrollOffset != next { scrollOffset = next }
    }
}

@MainActor
struct LayoutInventoryView: View {
    @State private var demo = LayoutInventory()

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Text("Entity layout").font(.headline)
#if os(tvOS)
                // Put the game before its tools in the native focus hierarchy.
                gameSurface
                arrangementControls
#else
                arrangementControls
                gameSurface
#endif
                status
                controls
                Text(instructions).font(.caption)
            }
            .padding(12)
            .frame(maxWidth: contentMaxWidth)
            .frame(maxWidth: .infinity)
        }
    }

    private var arrangementControls: some View {
        #if os(watchOS)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 8)], spacing: 8) {
            ForEach(InventoryArrangement.allCases) { value in
                Button(value.rawValue) { demo.arrange(value) }
                    .accessibilityIdentifier("arrangement-\(value.rawValue.lowercased())")
                    .accessibilityValue(demo.arrangement == value ? "Selected" : "")
            }
        }
        .font(.caption)
        #else
        Picker("Arrangement", selection: Binding(
            get: { demo.arrangement }, set: { demo.arrange($0) })) {
            ForEach(InventoryArrangement.allCases) { value in
                Text(value.rawValue).tag(value)
                    .accessibilityIdentifier("arrangement-\(value.rawValue.lowercased())")
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("arrangement-picker")
        #endif
    }

    private var gameSurface: some View {
        GameView { content in demo.install(in: content) }
            .entityFocus(demo.focus)
            .background(.black)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { demo.fit(to: $0) }
            #if !os(tvOS)
            .simultaneousGesture(TapGesture().targetedToAnyEntity().onEnded { target in
                demo.activatePointerTarget(target.entity, viewportID: target.viewportID)
            })
            #endif
            .frame(height: surfaceHeight)
            .accessibilityIdentifier("inventory-surface")
    }

    private var status: some View {
        VStack(spacing: 4) {
            Text("Arrangement: \(demo.arrangement.rawValue)")
                .accessibilityIdentifier("arrangement-status")
            Text("Focused: \(demo.focus.focusedEntity?.name ?? "None")")
                .accessibilityIdentifier("focused-status")
            Text("Scroll offset: \(Int(demo.scrollOffset.x)),\(Int(demo.scrollOffset.y))")
                .accessibilityIdentifier("scroll-offset-status")
            Text("Selected counts: \(demo.counts.map { String($0) }.joined(separator: ","))")
                .accessibilityIdentifier("selected-counts-status")
            Text("Selections: \(demo.counts.reduce(0, +))")
                .accessibilityIdentifier("selected-total-status")
        }
        .font(.caption)
    }

    private var controls: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: controlMinimumWidth), spacing: controlSpacing)],
                  spacing: controlSpacing) {
            Button("Previous") { demo.focus.move(.previous) }
                .accessibilityIdentifier("previous-focus")
            Button("Next") { demo.focus.move(.next) }
                .accessibilityIdentifier("next-focus")
            Button("Up") { demo.focus.move(.up) }
                .accessibilityIdentifier("up-focus")
            Button("Down") { demo.focus.move(.down) }
                .accessibilityIdentifier("down-focus")
            Button("Select") { demo.focus.activateFocusedEntity() }
                .accessibilityIdentifier("activate-focus")
            Button("Default focus") { demo.focus.requestDefaultFocus(inGroup: "inventory") }
                .accessibilityIdentifier("default-focus")
            Button(demo.arrangement == .row ? "Scroll left" : "Scroll up") { demo.scroll(forward: false) }
                .accessibilityIdentifier("scroll-backward")
            Button(demo.arrangement == .row ? "Scroll right" : "Scroll down") { demo.scroll(forward: true) }
                .accessibilityIdentifier("scroll-forward")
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
        #if os(watchOS)
        64
        #elseif os(tvOS)
        250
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

    private var surfaceHeight: CGFloat {
        #if os(watchOS)
        150
        #elseif os(tvOS)
        // A 52-point viewport fits one 44-point row plus leading padding.
        // Revealing the next row fully clips the previous row.
        ProcessInfo.processInfo.arguments.contains("--compact-viewport") ? 68 : 250
        #else
        230
        #endif
    }

    private var instructions: String {
        #if os(watchOS)
        "Drag the inventory or use the native buttons. Next and Previous reveal offscreen items."
        #elseif os(tvOS)
        "Use Remote directions and Select. Next and Previous reveal offscreen items; scroll buttons move 80 units."
        #else
        "Drag or scroll inside the inventory. Use arrows, Tab / Shift-Tab, and Return / Space, or a gamepad. Default focus returns input to the game."
        #endif
    }
}
