import Foundation
import Observation
import SpriteUICore
import SwiftUI

enum CollectionArrangement: String, CaseIterable, Identifiable {
    case grid = "Grid", column = "Column", row = "Row", adaptive = "Adaptive"
    var id: Self { self }
    var layout: EntityCollectionLayout {
        switch self {
        case .grid: .init(arrangement: .grid(columns: 3), itemSize: [80, 44], spacing: [8, 8], padding: 8)
        case .column: .init(arrangement: .column, itemSize: [80, 44], spacing: [8, 8], padding: 8)
        case .row: .init(arrangement: .row, itemSize: [80, 44], spacing: [8, 8], padding: 8)
        case .adaptive: .adaptiveGrid(minimumItemWidth: 80, itemHeight: 44, maximumColumns: 6,
            spacing: [8, 8], padding: 8)
        }
    }
}

@MainActor @Observable
final class CollectionInventory {
    let focus = EntityFocusController(indicator: .init(
        color: .yellow, lineWidth: 2, padding: 2, cornerRadius: 4))
    let scene = Entity(name: "Collection scene")
    let background: Entity
    private(set) var dataIDs = Array(1...10_000)
    // Durable state belongs to stable data IDs, never physical pooled cells.
    private(set) var selections: [Int: Int] = [:]
    private(set) var selectedID: Int?
    private(set) var totalSelections = 0
    private(set) var arrangement = CollectionArrangement.grid
    private(set) var variableSizes = false
    private(set) var compactWidth = false
    private(set) var columnCount = 0
    private(set) var realizedCount = 0
    private(set) var pooledCount = 0
    private(set) var configureCount = 0
    private(set) var reuseCount = 0
    private(set) var scrollOffset = SIMD2<Float>.zero
    private(set) var firstVisibleID: Int?
    private(set) var errorMessage = "None"
    @ObservationIgnored private var collection: EntityCollection<Int>?
    @ObservationIgnored private var configuredEntities: Set<Entity.ID> = [] // At most 48 roots.
    @ObservationIgnored private var subscriptions: [EventSubscription] = []
    @ObservationIgnored private var surfaceSize = CGSize(width: 320, height: 230)
    @ObservationIgnored private var viewportSize: SIMD2<Float> = [280,
        ProcessInfo.processInfo.arguments.contains("--compact-viewport") ? 52 : 200]
    @ObservationIgnored private var nextID = 10_001

    init() {
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("--adaptive-layout") { arrangement = .adaptive }
        variableSizes = arguments.contains("--variable-item-sizes")
        background = Entity(name: "Viewport background", components:
            SpriteComponent(color: .indigo.opacity(0.4), size: viewportSize))
        scene.addChild(background)
    }

    func install(in content: GameViewContent) {
        guard collection == nil else { return }
        content.add(scene)
        perform {
            let prefab = PrefabResource(root: Entity(name: "Collection cell", components:
                SpriteComponent(color: .cyan, size: [80, 44]), InputTargetComponent()))
            let controller = try EntityCollection<Int>(prefab: prefab, scene: content.world,
                viewportSize: viewportSize,
                configuration: .init(layout: arrangement.layout, overscan: 1),
                capacity: 48, onResize: { cell, id, size in
                    cell.components[SpriteComponent.self]?.size = size
                    cell.components[TextComponent.self]?.maxWidth = max(1, size.x - 12)
                    cell.components[TextComponent.self]?.numberOfLines = size.y > 44 ? 2 : 1
                    cell.components[TextComponent.self]?.text = size.y > 44 ? "Item \(id)\nQuest details" : "Item \(id)"
                }) { [weak self] cell, id in self?.configure(cell, for: id) }
            collection = controller
            controller.container.name = "Collection inventory"
            controller.container.components.set(FocusGroupComponent(id: "collection-inventory"))
            scene.addChild(controller.container)
            subscriptions = [
                content.subscribe(to: InputEvents.Activated.self) { [weak self] event in
                    self?.select(event.entity)
                },
                content.subscribe(to: RenderingEvents.DidUpdate.self) { [weak self] _ in
                    self?.readStatus()
                }
            ]
            try controller.apply(dataIDs, itemSizes: sizes(for: dataIDs, variable: variableSizes))
            try layoutViewport(to: surfaceSize)
        }
    }

    private func configure(_ cell: Entity, for id: Int) {
        configureCount += 1
        if !configuredEntities.insert(cell.id).inserted { reuseCount += 1 }
        cell.name = "Item \(id)"
        cell.components.set(InputTargetComponent(focusOrder: id, isDefaultFocus: id == 1))
        cell.components.set(SpriteComponent(color: selections[id, default: 0] > 0 ? .mint : .cyan,
            size: [80, 44]))
        cell.components.set(TextComponent("Item \(id)", font: .system(size: 12), color: .black))
        cell.components.set(AccessibilityComponent(label: "Collection item \(id)",
            value: "\(selections[id, default: 0]) selections", hint: "Selects this item.",
            role: .button, isSelected: selections[id, default: 0] > 0))
    }

    func activatePointerTarget(_ entity: Entity, viewportID: String?) {
        guard let collection, let binding = collection.binding(for: entity),
              focus.requestFocus(on: entity, inViewport: viewportID),
              collection.isCurrent(binding) else { return }
        focus.activateFocusedEntity()
    }

    private func select(_ entity: Entity) {
        guard let collection, let binding = collection.binding(for: entity),
              collection.isCurrent(binding) else { return }
        let id = binding.itemID
        selections[id, default: 0] += 1
        selectedID = id
        totalSelections += 1
        entity.components[SpriteComponent.self]?.color = .mint
        entity.components[AccessibilityComponent.self]?.value = "\(selections[id, default: 0]) selections"
        entity.components[AccessibilityComponent.self]?.isSelected = true
    }

    func requestFocus(on id: Int) {
        guard let collection else { return }
        perform { _ = try focus.requestFocus(in: collection, on: id) }
    }

    func requestDefaultFocus() {
        // Keep Item 1 as the default while it survives dataset edits.
        if dataIDs.contains(1) { requestFocus(on: 1) }
        else if let first = dataIDs.first { requestFocus(on: first) }
    }

    func arrange(_ value: CollectionArrangement) {
        guard let collection, arrangement != value else { return }
        perform {
            collection.container.components[EntityCollectionComponent.self]?.layout = value.layout
            collection.container.components[ScrollContainerComponent.self]?.axes = value == .row ? .horizontal : .vertical
            arrangement = value
            try layoutViewport(to: surfaceSize)
        }
    }

    func toggleVariableSizes() {
        let next = !variableSizes
        if apply(dataIDs, variable: next) { variableSizes = next }
    }

    func toggleCompactWidth() {
        compactWidth.toggle()
        perform { try layoutViewport(to: surfaceSize) }
    }

    private func sizes(for ids: [Int], variable: Bool) -> [Int: SIMD2<Float>] {
        guard variable else { return [:] }
        return Dictionary(uniqueKeysWithValues: ids.compactMap { id in
            if id.isMultiple(of: 5) { return (id, SIMD2<Float>(80, 88)) }
            if id.isMultiple(of: 7) { return (id, SIMD2<Float>(80, 66)) }
            return nil
        })
    }

    func insert() {
        var ids = dataIDs
        ids.insert(nextID, at: 0)
        if apply(ids) { nextID += 1 }
    }

    func removeFirst() {
        guard !dataIDs.isEmpty else { return }
        _ = apply(Array(dataIDs.dropFirst()))
    }

    func reverse() { _ = apply(Array(dataIDs.reversed())) }

    @discardableResult private func apply(_ ids: [Int], variable: Bool? = nil) -> Bool {
        guard let collection else { return false }
        var applied = false
        perform {
            try collection.apply(ids, itemSizes: sizes(for: ids, variable: variable ?? variableSizes),
                preservingScrollPosition: true)
            dataIDs = ids
            applied = true
        }
        return applied
    }

    func scroll(forward: Bool) {
        guard let collection else { return }
        let amount: Float = forward ? 104 : -104
        _ = collection.container.scroll(by: arrangement == .row ? [amount, 0] : [0, amount])
        readStatus()
    }

    func fit(to size: CGSize) {
        perform { try layoutViewport(to: size) }
    }

    private func layoutViewport(to size: CGSize) throws {
        guard size.width > 16, size.height > 16 else { return }
        surfaceSize = size
        let height: Float = ProcessInfo.processInfo.arguments.contains("--compact-viewport") ? 52 : 200
        if arrangement == .adaptive {
            viewportSize = [max(1, Float(size.width - 16) * (compactWidth ? 0.4 : 1)),
                min(height, Float(size.height - 16))]
        } else { viewportSize = [280, height] }
        collection?.container.components[ScrollContainerComponent.self]?.size = viewportSize
        background.components[SpriteComponent.self]?.size = viewportSize
        // Fixed arrangements keep their original scene-unit dimensions on Watch.
        let scale = Float(min(1, min(size.width / CGFloat(viewportSize.x + 16),
                                    (size.height - 16) / CGFloat(viewportSize.y))))
        scene.transform.scale = SIMD2(repeating: scale)
        let position: SIMD2<Float> = [0, (Float(size.height) / scale - viewportSize.y) / 2 - 8]
        collection?.container.position = position
        background.position = position
        try collection?.update()
    }

    private func perform(_ action: () throws -> Void) {
        do { try action(); errorMessage = "None" }
        catch { errorMessage = String(describing: error) }
        readStatus()
    }

    private func readStatus() {
        guard let collection else { return }
        let realized = collection.realizedCount, pooled = collection.pooledCount
        if realizedCount != realized { realizedCount = realized }
        if pooledCount != pooled { pooledCount = pooled }
        guard let scroll = collection.container.components[ScrollContainerComponent.self] else { return }
        if scrollOffset != scroll.offset { scrollOffset = scroll.offset }
        let geometry = collection.layoutGeometry
        let count = geometry?.columnCount ?? 0
        if columnCount != count { columnCount = count }
        let first = geometry?.visibleIndices(viewportSize: scroll.size,
            offset: scroll.offset, overscan: 0, maximumCount: 48)?.first
        let id = first.map { dataIDs[$0] }
        if firstVisibleID != id { firstVisibleID = id }
        if let error = collection.lastError {
            let message = String(describing: error)
            if errorMessage != message { errorMessage = message }
        }
    }
}

@MainActor
struct CollectionInventoryView: View {
    @State private var demo = CollectionInventory()

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                Text("Entity collections").font(.headline)
                #if os(tvOS)
                gameSurface // Native entity focus precedes the SwiftUI tools.
                arrangementControls
                #else
                arrangementControls
                gameSurface
                #endif
                primaryControls
                status
                tools
                Text(instructions).font(.caption)
            }
            .padding(12)
            .frame(maxWidth: contentWidth)
            .frame(maxWidth: .infinity)
        }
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
            .accessibilityIdentifier("collection-surface")
    }

    private var arrangementControls: some View {
        #if os(watchOS)
        LazyVGrid(columns: columns, spacing: 8) {
            ForEach(CollectionArrangement.allCases) { value in
                Button(value.rawValue) { demo.arrange(value) }
                    .accessibilityIdentifier("arrangement-\(value.rawValue.lowercased())")
                    .accessibilityValue(demo.arrangement == value ? "Selected" : "")
            }
        }
        .font(.caption)
        #else
        Picker("Arrangement", selection: Binding(get: { demo.arrangement }, set: { demo.arrange($0) })) {
            ForEach(CollectionArrangement.allCases) { value in
                Text(value.rawValue).tag(value)
                    .accessibilityIdentifier("arrangement-\(value.rawValue.lowercased())")
            }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("arrangement-picker")
        #endif
    }

    private var primaryControls: some View {
        LazyVGrid(columns: columns, spacing: controlSpacing) {
            Button("Jump 9001") { demo.requestFocus(on: 9001) }
                .accessibilityIdentifier("jump-9001")
            Button("Default focus") { demo.requestDefaultFocus() }
                .accessibilityIdentifier("default-focus")
            Button("Select") { demo.focus.activateFocusedEntity() }
                .accessibilityIdentifier("activate-focus")
            Button(demo.variableSizes ? "Uniform sizes" : "Variable sizes") { demo.toggleVariableSizes() }
                .accessibilityIdentifier("variable-sizes")
            if demo.arrangement == .adaptive {
                Button(demo.compactWidth ? "Full width" : "Compact width") { demo.toggleCompactWidth() }
                    .accessibilityIdentifier("compact-width")
            }
        }
    }

    private var status: some View {
        VStack(spacing: 3) {
            HStack {
                Text("Items: \(demo.dataIDs.count)").accessibilityIdentifier("item-count-status")
                Text("Realized: \(demo.realizedCount)").accessibilityIdentifier("realized-count-status")
            }
            HStack {
                Text("Pooled: \(demo.pooledCount)").accessibilityIdentifier("pooled-count-status")
                Text("Capacity: 48").accessibilityIdentifier("capacity-status")
            }
            HStack {
                Text("Configurations: \(demo.configureCount)").accessibilityIdentifier("configure-count-status")
                Text("Reuses: \(demo.reuseCount)").accessibilityIdentifier("reuse-count-status")
            }
            Text("Focused: \(demo.focus.focusedEntity?.name ?? "None")")
                .accessibilityIdentifier("focused-status")
            Text("Scroll offset: \(Int(demo.scrollOffset.x)),\(Int(demo.scrollOffset.y))")
                .accessibilityIdentifier("scroll-offset-status")
            Text("First visible: \(demo.firstVisibleID.map { "Item \($0)" } ?? "None")")
                .accessibilityIdentifier("anchor-status")
            Text("Selected: \(demo.selectedID.map { "Item \($0) (\(demo.selections[$0, default: 0]))" } ?? "None")")
                .accessibilityIdentifier("selected-item-status")
            Text("Selections: \(demo.totalSelections)").accessibilityIdentifier("selected-total-status")
            Text("Columns: \(demo.columnCount)").accessibilityIdentifier("column-count-status")
            Text("Sizes: \(demo.variableSizes ? "Variable" : "Uniform")").accessibilityIdentifier("size-mode-status")
            if demo.arrangement == .adaptive {
                Text("Width: \(demo.compactWidth ? "Compact" : "Full")").accessibilityIdentifier("width-status")
            }
            Text("Error: \(demo.errorMessage)").accessibilityIdentifier("error-status")
        }
        .font(.caption)
        .monospacedDigit()
    }

    private var tools: some View {
        LazyVGrid(columns: columns, spacing: controlSpacing) {
            Button("Insert first") { demo.insert() }.accessibilityIdentifier("insert-item")
            Button("Remove first") { demo.removeFirst() }.accessibilityIdentifier("remove-item")
            Button("Reverse") { demo.reverse() }.accessibilityIdentifier("reverse-items")
            Button("Previous") { demo.focus.move(.previous) }.accessibilityIdentifier("previous-focus")
            Button("Next") { demo.focus.move(.next) }.accessibilityIdentifier("next-focus")
            Button("Up") { demo.focus.move(.up) }.accessibilityIdentifier("up-focus")
            Button("Down") { demo.focus.move(.down) }.accessibilityIdentifier("down-focus")
            Button("Left") { demo.focus.move(.left) }.accessibilityIdentifier("left-focus")
            Button("Right") { demo.focus.move(.right) }.accessibilityIdentifier("right-focus")
            Button(demo.arrangement == .row ? "Scroll left" : "Scroll up") { demo.scroll(forward: false) }
                .accessibilityIdentifier("scroll-backward")
            Button(demo.arrangement == .row ? "Scroll right" : "Scroll down") { demo.scroll(forward: true) }
                .accessibilityIdentifier("scroll-forward")
        }
    }

    private var columns: [GridItem] {
        #if os(watchOS)
        [GridItem(.adaptive(minimum: 64), spacing: 8)]
        #elseif os(tvOS)
        [GridItem(.adaptive(minimum: 250), spacing: 24)]
        #else
        [GridItem(.adaptive(minimum: 90), spacing: 8)]
        #endif
    }
    private var controlSpacing: CGFloat {
        #if os(tvOS)
        24
        #else
        8
        #endif
    }
    private var contentWidth: CGFloat {
        #if os(tvOS)
        1200
        #else
        720
        #endif
    }
    private var surfaceHeight: CGFloat {
        #if os(watchOS)
        160
        #elseif os(tvOS)
        ProcessInfo.processInfo.arguments.contains("--compact-viewport") ? 68 : 230
        #else
        230
        #endif
    }
    private var instructions: String {
        #if os(watchOS)
        "Drag or use the buttons. Selection stays with the item when a cell is reused."
        #elseif os(tvOS)
        "Use Remote arrows and Select. Jump 9001 reveals a distant item. Data edits preserve the visible anchor when possible."
        #else
        "Drag or scroll inside the collection. Use arrows, Tab and Return / Space. Data edits preserve the visible anchor when possible."
        #endif
    }
}
