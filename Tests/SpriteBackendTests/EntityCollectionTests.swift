@_spi(Backend) import ECSCore
import Foundation
@_spi(Backend) @testable import SpriteBackend
import SpriteKit
import Testing

@MainActor @Suite struct EntityCollectionTests {
    private enum CallbackFailure: Error, Equatable { case configure, release }

    @MainActor private final class Observations {
        var configured: [Int] = []
        var released: [Entity.ID] = []
        var configuredWhileEnabled = false
        var releasedWhileEnabled = false
    }

    @MainActor private struct Fixture {
        let world: World
        let renderer: SpriteRenderer
        let collection: EntityCollection<Int>
        let observations: Observations

        var offset: SIMD2<Float>? {
            collection.container.components[ScrollContainerComponent.self]?.offset
        }
    }

    private func fixture(
        viewport: SIMD2<Float> = [40, 80],
        layout: EntityCollectionLayout = .init(itemSize: [40, 20], spacing: .zero),
        overscan: Int = 1,
        capacity: Int = 128,
        isFocusable: @escaping @MainActor (Int) -> Bool = { _ in true },
        onRelease: @escaping EntityPool.Reset = { _ in },
        configure: @escaping EntityCollection<Int>.Configure = { _, _ in }
    ) throws -> Fixture {
        let world = World()
        let renderer = SpriteRenderer(world: world, size: CGSize(width: 400, height: 300))
        let template = Entity(name: "cell", components:
            SpriteComponent(color: .white, size: layout.itemSize), InputTargetComponent())
        template.addChild(Entity(name: "detail", components:
            SpriteComponent(color: .cyan, size: [4, 4])))
        let observations = Observations()
        let collection = try EntityCollection<Int>(
            prefab: PrefabResource(root: template), scene: world, viewportSize: viewport,
            configuration: .init(layout: layout, overscan: overscan), capacity: capacity,
            isFocusable: isFocusable,
            onRelease: { entity in
                observations.released.append(entity.id)
                observations.releasedWhileEnabled = observations.releasedWhileEnabled || entity.isEnabled
                try onRelease(entity)
            }, configure: { entity, id in
                observations.configured.append(id)
                observations.configuredWhileEnabled = observations.configuredWhileEnabled || entity.isEnabled
                entity.name = "item-\(id)"
                try configure(entity, id)
            })
        return Fixture(world: world, renderer: renderer, collection: collection, observations: observations)
    }

    private func scroll(_ fixture: Fixture, to offset: SIMD2<Float>) throws {
        var component = try #require(fixture.collection.container.components[ScrollContainerComponent.self])
        component.offset = offset
        fixture.collection.container.components.set(component)
        // A flush must realize cells before draining the component changes they produce.
        fixture.renderer.flush()
    }

    private func scenePosition(_ entity: Entity, in fixture: Fixture) throws -> CGPoint {
        try #require(fixture.renderer.node(for: entity)).convert(.zero, to: fixture.renderer)
    }

    private func nodeCount(_ node: SKNode) -> Int {
        1 + node.children.reduce(0) { $0 + nodeCount($1) }
    }

    @Test func tenThousandItemsAllocateOnlyViewportAndOverscanAndIdleFramesDoNoWork() throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<10_000))
        #expect(f.collection.itemCount == 10_000)
        #expect(f.collection.realizedItemIDs == [0, 1, 2, 3, 4])
        #expect(f.collection.realizedCount == 5)
        #expect(f.collection.pooledCount == 5)
        #expect(f.collection.container.children.count == 5)
        // Each cell has a descendant; neither ECS nor native allocation may scale with the dataset.
        #expect(f.world.allEntities.count <= 12)
        #expect(nodeCount(f.renderer) < 100)
        #expect(f.collection.container.components.has(EntityCollectionComponent.self))
        #expect(!f.collection.container.components.has(EntityLayoutComponent.self))
        #expect(f.collection.container.components[ScrollContainerComponent.self]?.contentSize == [40, 200_000])
        let root = try #require(f.collection.entity(for: 0))
        let node = try #require(f.renderer.node(for: root))
        #expect(root.position == [0, 99_990])
        #expect(node.position == CGPoint(x: 0, y: 99_990))
        #expect(try scenePosition(root, in: f) == CGPoint(x: 0, y: 30))
        let configured = f.observations.configured
        let nativeCount = nodeCount(f.renderer)
        f.world.isPaused = true
        for _ in 0..<100 { f.renderer.flush() }
        #expect(f.observations.configured == configured)
        #expect(f.observations.released.isEmpty)
        #expect(f.renderer.node(for: root) === node)
        #expect(nodeCount(f.renderer) == nativeCount)
        #expect(!f.observations.configuredWhileEnabled)
        #expect(f.collection.lastError == nil)
    }

    @Test func scrollingReusesRootAndDescendantNodesButInvalidatesEveryOldLease() throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<10_000))
        // Warm a complete interior window, including both overscan tracks.
        try scroll(f, to: [0, 200])
        #expect(f.collection.realizedItemIDs == Array(9...14))
        let roots = f.collection.container.children
        let tokens = try roots.map { try #require(f.collection.binding(for: $0)) }
        var nodes: [Entity.ID: SKNode] = [:]
        for root in roots {
            let rootNode = try #require(f.renderer.node(for: root))
            nodes[root.id] = rootNode
            let detail = try #require(root.findEntity(named: "detail"))
            let detailNode = try #require(f.renderer.node(for: detail))
            nodes[detail.id] = detailNode
        }
        let nativeCount = nodeCount(f.renderer)
        try scroll(f, to: [0, 2_000])
        #expect(f.collection.realizedItemIDs == Array(99...104))
        #expect(Set(f.collection.container.children.map(\.id)) == Set(roots.map(\.id)))
        #expect(f.collection.pooledCount == 6 && f.collection.realizedCount == 6)
        #expect(nodeCount(f.renderer) == nativeCount)
        for root in roots {
            let old = try #require(tokens.first { $0.entityID == root.id })
            let current = try #require(f.collection.binding(for: root))
            #expect(!f.collection.isCurrent(old))
            #expect(f.collection.isCurrent(current))
            #expect(current.itemID != old.itemID && current.generation > old.generation)
            #expect(current.entityID == old.entityID && current.collectionID == old.collectionID)
            #expect(f.renderer.node(for: root) === nodes[root.id])
            let detail = try #require(root.findEntity(named: "detail"))
            #expect(f.renderer.node(for: detail) === nodes[detail.id])
        }
        #expect(!f.observations.releasedWhileEnabled)
    }

    @Test func gridVirtualizationIncludesNeighboringColumnsAndRowsWithCenteredCellGeometry() throws {
        let f = try fixture(viewport: [40, 40],
            layout: .init(arrangement: .grid(columns: 4), itemSize: [20, 20], spacing: .zero))
        f.collection.container.components[ScrollContainerComponent.self]?.axes = .both
        try f.collection.apply(Array(0..<10_000))
        #expect(f.collection.realizedItemIDs == [0, 1, 2, 4, 5, 6, 8, 9, 10])
        #expect(f.collection.container.components[ScrollContainerComponent.self]?.contentSize == [80, 50_000])
        let first = try #require(f.collection.entity(for: 0))
        #expect(first.position == [-30, 24_990])
        #expect(try scenePosition(first, in: f) == CGPoint(x: -10, y: 10))
        try scroll(f, to: [20, 200])
        #expect(f.collection.realizedItemIDs == Array(36...51))
        #expect(f.collection.realizedCount == 16 && f.collection.pooledCount == 16)
        #expect(f.world.allEntities.count <= 34 && nodeCount(f.renderer) < 150)
        let interior = try #require(f.collection.entity(for: 41))
        #expect(interior.position == [-10, 24_790])
        #expect(try scenePosition(interior, in: f) == CGPoint(x: -10, y: 10))
    }

    @Test func revealingTheLastItemAndUnknownIDsKeepsAllocationBounded() throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<10_000))
        #expect(f.collection.entity(for: 9_999) == nil)
        let last = try #require(try f.collection.reveal(9_999))
        #expect(f.offset == [0, 199_920])
        #expect(f.collection.realizedItemIDs == Array(9_995...9_999))
        #expect(f.collection.itemID(for: last) == 9_999)
        #expect(f.collection.pooledCount == 5)
        #expect(f.renderer.inputFocusRegions().contains { $0.entity === last })
        let offset = f.offset
        let configured = f.observations.configured
        #expect(try f.collection.reveal(-1) == nil)
        #expect(f.offset == offset && f.observations.configured == configured)
    }

    @Test func descendantBindingsUseTheRootAndReloadCannotReviveRetainedTokens() throws {
        let f = try fixture(viewport: [40, 20], overscan: 0, capacity: 1)
        try f.collection.apply([7, 8])
        let root = try #require(f.collection.entity(for: 7))
        let detail = try #require(root.findEntity(named: "detail"))
        let old = try #require(f.collection.binding(for: detail))
        #expect(old == f.collection.binding(for: root))
        #expect(old.entityID == root.id && old.itemID == 7)
        #expect(f.collection.itemID(for: detail) == 7)
        #expect(f.collection.binding(for: f.collection.container) == nil)
        #expect(f.collection.binding(for: Entity()) == nil)
        try f.collection.reload([7, 7, -1])
        #expect(f.collection.entity(for: 7) === root)
        let reloaded = try #require(f.collection.binding(for: detail))
        #expect(reloaded.generation > old.generation)
        #expect(!f.collection.isCurrent(old) && f.collection.isCurrent(reloaded))
        #expect(f.observations.configured == [7, 7])
        try #require(try f.collection.reveal(8) === root)
        #expect(f.collection.itemID(for: detail) == 8)
        try #require(try f.collection.reveal(7) === root)
        #expect(f.collection.itemID(for: detail) == 7)
        #expect(!f.collection.isCurrent(old) && !f.collection.isCurrent(reloaded))
        let other = try fixture(viewport: [40, 20], overscan: 0, capacity: 1)
        try other.collection.apply([7])
        let foreignRoot = try #require(other.collection.entity(for: 7))
        let foreign = try #require(other.collection.binding(for: foreignRoot))
        let current = try #require(f.collection.binding(for: root))
        #expect(!other.collection.isCurrent(current))
        #expect(!f.collection.isCurrent(foreign))
        #expect(current.collectionID != foreign.collectionID)
    }

    @Test func duplicateApplyIsAtomicIncludingScrollBindingsAndCallbacks() throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<100))
        try scroll(f, to: [0, 205])
        let ids = f.collection.realizedItemIDs
        let roots = try ids.map { try #require(f.collection.entity(for: $0)) }
        let bindings = try roots.map { try #require(f.collection.binding(for: $0)) }
        let configured = f.observations.configured
        let released = f.observations.released
        let offset = f.offset
        #expect(throws: EntityCollectionError.duplicateItemID) { try f.collection.apply([3, 4, 3]) }
        f.renderer.flush()
        #expect(f.collection.itemIDs == Array(0..<100))
        #expect(f.collection.realizedItemIDs == ids && f.offset == offset)
        #expect(f.observations.configured == configured && f.observations.released == released)
        for (id, root) in zip(ids, roots) { #expect(f.collection.entity(for: id) === root) }
        for binding in bindings { #expect(f.collection.isCurrent(binding)) }
    }

    @Test func selectiveReloadOnlyReconfiguresRealizedRequestedIDs() throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<100))
        let roots = try f.collection.realizedItemIDs.map { try #require(f.collection.entity(for: $0)) }
        let tokens = try roots.map { try #require(f.collection.binding(for: $0)) }
        let configured = f.observations.configured.count
        let pooled = f.collection.pooledCount
        try f.collection.reload([2, 2, 99, -1])
        #expect(Array(f.observations.configured.dropFirst(configured)) == [2])
        #expect(f.collection.pooledCount == pooled && f.collection.entity(for: 99) == nil)
        #expect(f.collection.itemIDs == Array(0..<100) && f.offset == .zero)
        for token in tokens {
            #expect(f.collection.isCurrent(token) == (token.itemID != 2))
            let original = try #require(roots.first { $0.id == token.entityID })
            #expect(f.collection.entity(for: token.itemID) === original)
        }
    }

    @Test(arguments: ["insert", "remove", "reorder"])
    func editsPreserveFirstVisiblePartialCellAndSurvivingPhysicalRoots(edit: String) throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<100))
        try scroll(f, to: [0, 205])
        let anchor = try #require(f.collection.entity(for: 10))
        let before = try scenePosition(anchor, in: f)
        let ids = f.collection.realizedItemIDs
        let roots = try ids.map { try #require(f.collection.entity(for: $0)) }
        let tokens = try roots.map { try #require(f.collection.binding(for: $0)) }
        let configured = f.observations.configured
        let next: [Int]
        let expectedOffset: Float
        switch edit {
        case "insert": next = [-2, -1] + Array(0..<100); expectedOffset = 245
        case "remove": next = Array(3..<100); expectedOffset = 145
        default: next = [90, 91, 92] + Array(0..<90) + Array(93..<100); expectedOffset = 265
        }
        try f.collection.apply(next)
        #expect(f.collection.itemIDs == next)
        #expect(f.offset == [0, expectedOffset])
        #expect(try scenePosition(anchor, in: f) == before)
        for (id, root) in zip(ids, roots) { #expect(f.collection.entity(for: id) === root) }
        for token in tokens { #expect(f.collection.isCurrent(token)) }
        #expect(f.observations.configured == configured)
    }

    @Test func removingTheAnchorSelectsItsNextSurvivorWithoutReplacingThatCell() throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<100))
        try scroll(f, to: [0, 205])
        let removed = try #require(f.collection.entity(for: 10))
        let old = try #require(f.collection.binding(for: removed))
        let survivor = try #require(f.collection.entity(for: 11))
        try f.collection.apply(Array(0..<100).filter { $0 != 10 })
        #expect(f.offset == [0, 205])
        #expect(f.collection.entity(for: 11) === survivor)
        #expect(try scenePosition(survivor, in: f) == CGPoint(x: 0, y: 35))
        #expect(f.collection.entity(for: 10) == nil && !f.collection.isCurrent(old))
    }

    @Test(arguments: [false, true])
    func focusEventsGiveSurvivingFocusedItemPriorityUntilFocusIsLost(loseFocus: Bool) throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<100))
        try scroll(f, to: [0, 205])
        let root = try #require(f.collection.entity(for: 11))
        let detail = try #require(root.findEntity(named: "detail"))
        let token = try #require(f.collection.binding(for: detail))
        f.world.publish(InputEvents.FocusChanged(entity: detail, isFocused: true, viewportID: "main"))
        if loseFocus { f.world.publish(InputEvents.FocusChanged(entity: detail, isFocused: false, viewportID: "main")) }
        var reordered = Array(0..<100).filter { $0 != 11 }
        reordered.insert(11, at: 80)
        try f.collection.apply(reordered)
        if loseFocus {
            #expect(f.offset == [0, 205])
            #expect(f.collection.entity(for: 11) == nil)
            #expect(!f.collection.isCurrent(token))
        } else {
            #expect(f.offset == [0, 1_540])
            #expect(f.collection.entity(for: 11) === root)
            #expect(f.collection.isCurrent(token))
            #expect(f.renderer.inputFocusRegions().contains { $0.entity === root })
        }
    }

    @Test func focusOnARemovedItemCannotPinTheNewDatasetToItsOldIndex() throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<100))
        let first = try #require(f.collection.entity(for: 0))
        let token = try #require(f.collection.binding(for: first))
        f.world.publish(InputEvents.FocusChanged(entity: first, isFocused: true))
        try f.collection.apply(Array(1..<100))
        #expect(f.collection.entity(for: 0) == nil && !f.collection.isCurrent(token))
        try scroll(f, to: [0, 400])
        try f.collection.apply(Array(1..<100) + [100])
        #expect(f.offset == [0, 400])
        #expect(f.collection.entity(for: 1) == nil)
    }

    @Test func flushHandlesViewportResizeAndLayoutChangesWithoutAWorldTick() throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<100))
        try scroll(f, to: [0, 200])
        let root = try #require(f.collection.entity(for: 10))
        let node = try #require(f.renderer.node(for: root))
        f.world.isPaused = true
        f.collection.container.components[ScrollContainerComponent.self]?.size = [40, 40]
        f.renderer.flush()
        #expect(f.collection.realizedItemIDs == [9, 10, 11, 12])
        #expect(f.collection.entity(for: 10) === root)
        f.collection.container.components[EntityCollectionComponent.self]?.layout.itemSize = [40, 40]
        f.renderer.flush()
        #expect(f.offset == [0, 400])
        #expect(f.collection.container.components[ScrollContainerComponent.self]?.contentSize == [40, 4_000])
        #expect(f.collection.realizedItemIDs == [9, 10, 11])
        #expect(root.position == [0, 1_580])
        #expect(node.position == CGPoint(x: 0, y: 1_580))
        #expect(f.renderer.node(for: root) === node)

        f.collection.container.components[EntityCollectionComponent.self]?.layout =
            .init(arrangement: .row, itemSize: [20, 40], spacing: .zero)
        f.collection.container.components[ScrollContainerComponent.self]?.size = [80, 40]
        f.collection.container.components[ScrollContainerComponent.self]?.axes = .horizontal
        f.renderer.flush()
        #expect(f.offset == [200, 0])
        #expect(f.collection.realizedItemIDs == Array(9...14))
        #expect(f.collection.container.components[ScrollContainerComponent.self]?.contentSize == [2_000, 40])
        #expect(f.collection.entity(for: 10) === root && f.renderer.node(for: root) === node)
        #expect(root.position == [-790, 0] && node.position == CGPoint(x: -790, y: 0))
    }

    @Test(arguments: ["collection", "scroll", "container"])
    func disabledPoliciesHideCellsAndReenablingRealizesTheLatestViewport(policy: String) throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<100))
        switch policy {
        case "collection": f.collection.container.components[EntityCollectionComponent.self]?.isEnabled = false
        case "scroll": f.collection.container.components[ScrollContainerComponent.self]?.isEnabled = false
        default: f.collection.container.isEnabled = false
        }
        f.renderer.flush()
        #expect(f.collection.realizedCount == 0)
        #expect(f.collection.container.children.allSatisfy { !$0.isActive })
        #expect(f.renderer.inputFocusRegions().isEmpty)
        let configured = f.observations.configured
        for _ in 0..<5 { f.renderer.flush() }
        #expect(f.observations.configured == configured)
        f.collection.container.components[EntityCollectionComponent.self]?.isEnabled = true
        f.collection.container.components[ScrollContainerComponent.self]?.isEnabled = true
        f.collection.container.isEnabled = true
        f.collection.container.components[ScrollContainerComponent.self]?.size = [40, 40]
        try scroll(f, to: [0, 400])
        #expect(f.collection.realizedItemIDs == [19, 20, 21, 22])
        #expect(f.collection.realizedCount == 4 && f.collection.lastError == nil)
        #expect(f.renderer.inputFocusRegions().contains { f.collection.itemID(for: $0.entity) == 20 })
    }

    @Test(arguments: ["collection", "scroll", "container"], ["apply", "reload"])
    func focusedUpdatesRespectDisabledPoliciesBeforeAnyRendererFlush(policy: String, operation: String) throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<100))
        let focused = try #require(f.collection.entity(for: 0))
        f.world.publish(InputEvents.FocusChanged(entity: focused, isFocused: true))
        let configured = f.observations.configured
        switch policy {
        case "collection": f.collection.container.components[EntityCollectionComponent.self]?.isEnabled = false
        case "scroll": f.collection.container.components[ScrollContainerComponent.self]?.isEnabled = false
        default: f.collection.container.isEnabled = false
        }
        // Intentionally do not flush: focus still names the disabled cell.
        if operation == "apply" { try f.collection.apply(Array(0..<120)) }
        else { try f.collection.reload([0]) }
        #expect(f.collection.realizedCount == 0)
        #expect(f.collection.container.children.allSatisfy { !$0.isActive })
        #expect(f.observations.configured == configured)
        #expect(f.collection.lastError == nil)
        f.collection.container.components[EntityCollectionComponent.self]?.isEnabled = true
        f.collection.container.components[ScrollContainerComponent.self]?.isEnabled = true
        f.collection.container.isEnabled = true
        try f.collection.update()
        #expect(f.collection.realizedCount > 0)
        #expect(f.collection.entity(for: 0) != nil)
        #expect(f.collection.lastError == nil)
    }

    @Test func configureFailureParksPartialResultsAndUnchangedFramesDoNotRetry() throws {
        var fails = true
        let f = try fixture(configure: { _, id in
            if fails && id == 2 { throw CallbackFailure.configure }
        })
        #expect(throws: CallbackFailure.configure) { try f.collection.apply(Array(0..<100)) }
        #expect(f.collection.itemIDs == Array(0..<100))
        #expect(f.collection.lastError as? CallbackFailure == .configure)
        #expect(f.collection.realizedCount == 0 && f.collection.realizedItemIDs.isEmpty)
        #expect(f.collection.container.children.allSatisfy { !$0.isEnabled })
        #expect(f.renderer.inputFocusRegions().isEmpty)
        let configured = f.observations.configured
        fails = false
        for _ in 0..<10 { f.renderer.flush() }
        #expect(f.observations.configured == configured)
        try f.collection.update()
        #expect(f.collection.realizedItemIDs == [0, 1, 2, 3, 4])
        #expect(f.collection.lastError == nil && f.collection.pooledCount == 5)
    }

    @Test func automaticConfigureFailureIsReportedAndReloadExplicitlyRetries() throws {
        var fails = true
        let f = try fixture(configure: { _, id in
            if fails && id == 10 { throw CallbackFailure.configure }
        })
        try f.collection.apply(Array(0..<100))
        let root = try #require(f.collection.entity(for: 0))
        let token = try #require(f.collection.binding(for: root))
        try scroll(f, to: [0, 200])
        #expect(f.collection.lastError as? CallbackFailure == .configure)
        #expect(f.collection.realizedCount == 0 && !f.collection.isCurrent(token))
        #expect(f.collection.container.children.allSatisfy { !$0.isEnabled })
        let attempts = f.observations.configured
        fails = false
        f.renderer.flush()
        #expect(f.observations.configured == attempts)
        try f.collection.reload([10])
        #expect(f.collection.realizedItemIDs == Array(9...14))
        #expect(f.collection.lastError == nil)
    }

    @Test func releaseFailureStillParksTheWholeWindowAndDoesNotLeakCapacity() throws {
        var fails = true
        let f = try fixture(onRelease: { _ in
            if fails { throw CallbackFailure.release }
        })
        try f.collection.apply(Array(0..<100))
        let oldRoots = f.collection.container.children
        #expect(throws: CallbackFailure.release) { try f.collection.reload([0]) }
        #expect(f.collection.lastError as? CallbackFailure == .release)
        #expect(f.collection.realizedCount == 0)
        #expect(oldRoots.allSatisfy { !$0.isEnabled })
        fails = false
        try f.collection.update()
        #expect(f.collection.realizedItemIDs == [0, 1, 2, 3, 4])
        #expect(Set(f.collection.container.children.map(\.id)) == Set(oldRoots.map(\.id)))
        #expect(f.collection.pooledCount == 5 && f.collection.lastError == nil)
    }

    @Test func insufficientCapacityRejectsTheWholeWindowAndRecoversAfterExplicitResizeRetry() throws {
        let f = try fixture(viewport: [40, 40], overscan: 0, capacity: 2)
        try f.collection.apply(Array(0..<10_000))
        let tokens = try f.collection.container.children.map { try #require(f.collection.binding(for: $0)) }
        f.collection.container.components[ScrollContainerComponent.self]?.size = [40, 60]
        f.renderer.flush()
        #expect(f.collection.lastError as? EntityCollectionError == .insufficientCapacity)
        #expect(f.collection.itemCount == 10_000 && f.collection.realizedCount == 0)
        #expect(f.collection.pooledCount <= 2)
        #expect(f.collection.container.children.allSatisfy { !$0.isEnabled })
        for token in tokens { #expect(!f.collection.isCurrent(token)) }
        let configured = f.observations.configured
        f.renderer.flush()
        #expect(f.observations.configured == configured)
        #expect(throws: EntityCollectionError.insufficientCapacity) { try f.collection.update() }
        f.collection.container.components[ScrollContainerComponent.self]?.size = [40, 40]
        try f.collection.update()
        #expect(f.collection.realizedItemIDs == [0, 1])
        #expect(f.collection.pooledCount == 2 && f.collection.lastError == nil)
    }

    @Test(arguments: ["layout", "viewport", "overscan", "competing-layout"])
    func invalidPolicyParksCellsWithoutDiscardingTheDataset(policy: String) throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<100))
        switch policy {
        case "layout": f.collection.container.components[EntityCollectionComponent.self]?.layout.itemSize = [0, 20]
        case "viewport": f.collection.container.components[ScrollContainerComponent.self]?.size = [-1, 80]
        case "overscan": f.collection.container.components[EntityCollectionComponent.self]?.overscan = -1
        default: f.collection.container.components.set(EntityLayoutComponent())
        }
        f.renderer.flush()
        #expect(f.collection.lastError as? EntityCollectionError == .invalidConfiguration)
        #expect(f.collection.itemIDs == Array(0..<100) && f.collection.realizedCount == 0)
        #expect(f.collection.container.children.allSatisfy { !$0.isEnabled })
        f.collection.container.components.set(EntityCollectionComponent(
            layout: .init(itemSize: [40, 20], spacing: .zero), overscan: 1))
        f.collection.container.components[ScrollContainerComponent.self]?.size = [40, 80]
        f.collection.container.components.remove(EntityLayoutComponent.self)
        try f.collection.update()
        #expect(f.collection.realizedItemIDs == [0, 1, 2, 3, 4])
        #expect(f.collection.lastError == nil)
    }

    @Test(arguments: ["apply", "reload", "update", "reveal", "removeAll"])
    func reentrantConfigureOperationsAreRejectedWithoutChangingTheOuterDataset(operation: String) throws {
        var collection: EntityCollection<Int>?
        var attempted = false
        let f = try fixture(configure: { _, _ in
            guard !attempted, let collection else { return }
            attempted = true
            #expect(throws: EntityCollectionError.reentrantOperation) {
                switch operation {
                case "apply": try collection.apply([999])
                case "reload": try collection.reload([0])
                case "update": try collection.update()
                case "reveal": _ = try collection.reveal(99)
                default: try collection.removeAll()
                }
            }
        })
        collection = f.collection
        try f.collection.apply(Array(0..<100))
        #expect(attempted)
        #expect(f.collection.itemIDs == Array(0..<100))
        #expect(f.collection.realizedItemIDs == [0, 1, 2, 3, 4])
        #expect(f.collection.lastError == nil)
        for id in f.collection.realizedItemIDs {
            let root = try #require(f.collection.entity(for: id))
            #expect(f.collection.itemID(for: root) == id)
        }
    }

    @Test func policyMutationDuringConfigureRejectsPartialPresentationAndCanRetry() throws {
        var collection: EntityCollection<Int>?
        var mutate = true
        let f = try fixture(configure: { _, _ in
            if mutate, let collection {
                mutate = false
                collection.container.components[ScrollContainerComponent.self]?.size = [40, 40]
            }
        })
        collection = f.collection
        #expect(throws: EntityCollectionError.changedDuringUpdate) { try f.collection.apply(Array(0..<100)) }
        #expect(f.collection.itemCount == 100 && f.collection.realizedCount == 0)
        #expect(f.collection.container.children.allSatisfy { !$0.isEnabled })
        try f.collection.update()
        #expect(f.collection.realizedItemIDs == [0, 1, 2])
        #expect(f.collection.lastError == nil)
    }

    @Test func reparentingInsideConfigureCannotActivateOrResetTheForeignCell() throws {
        let foreignParent = Entity(name: "foreign-parent")
        var transferred: Entity?
        var transfer = true
        let f = try fixture(configure: { entity, _ in
            if transfer {
                transfer = false
                transferred = entity
                foreignParent.addChild(entity)
                entity.name = "foreign-configure-sentinel"
                entity.position = [123, 456]
            }
        })
        f.world.addEntity(foreignParent)
        #expect(throws: EntityPoolError.changedHierarchy) { try f.collection.apply(Array(0..<100)) }
        let root = try #require(transferred)
        #expect(root.parent === foreignParent && root.world === f.world)
        #expect(!root.isEnabled && root.name == "foreign-configure-sentinel" && root.position == [123, 456])
        #expect(f.collection.binding(for: root) == nil && f.collection.realizedCount == 0)
        try f.collection.update()
        #expect(f.collection.realizedItemIDs == [0, 1, 2, 3, 4])
        #expect(f.collection.entity(for: 0) !== root)
        #expect(root.parent === foreignParent && !root.isEnabled)
        #expect(root.name == "foreign-configure-sentinel" && root.position == [123, 456])
        #expect(!f.observations.released.contains(root.id))
    }

    @Test(arguments: ["offset", "layout", "content-size"])
    func activationCallbackMutationParksEveryCellAndExplicitRetryUsesTheNewGeometry(change: String) throws {
        let f = try fixture()
        var mutate = true
        let subscription = f.world.subscribe(to: WorldEvents.DidChangeEntityActivation.self) { event in
            guard mutate, event.isEnabledInHierarchy, event.entity.parent === f.collection.container else { return }
            mutate = false
            if change == "offset" {
                f.collection.container.components[ScrollContainerComponent.self]?.offset = [0, 200]
            } else if change == "content-size" {
                f.collection.container.components[ScrollContainerComponent.self]?.contentSize = [400, 400]
            } else {
                f.collection.container.components[EntityCollectionComponent.self]?.layout.itemSize = [40, 40]
            }
        }
        defer { subscription.cancel() }
        #expect(throws: EntityCollectionError.changedDuringUpdate) { try f.collection.apply(Array(0..<100)) }
        #expect(!mutate && f.collection.itemIDs == Array(0..<100))
        #expect(f.collection.lastError as? EntityCollectionError == .changedDuringUpdate)
        #expect(f.collection.realizedCount == 0 && f.collection.container.children.allSatisfy { !$0.isEnabled })
        #expect(f.renderer.inputFocusRegions().isEmpty)
        let configured = f.observations.configured
        f.renderer.flush()
        #expect(f.observations.configured == configured)
        try f.collection.update()
        #expect(f.collection.lastError == nil)
        #expect(f.collection.realizedItemIDs == (change == "offset" ? Array(9...14) : change == "content-size" ? Array(0...4) : [0, 1, 2]))
    }

    @Test(arguments: ["offset", "layout", "content-size"], ["scroll", "empty"])
    func releaseCallbackMutationRejectsStaleGeometryEvenWhenNoCellWillBeAcquired(change: String, operation: String) throws {
        var collection: EntityCollection<Int>?
        var mutate = true
        let f = try fixture(onRelease: { _ in
            guard mutate, let collection else { return }
            mutate = false
            if change == "offset" {
                collection.container.components[ScrollContainerComponent.self]?.offset = [0, 400]
            } else if change == "content-size" {
                collection.container.components[ScrollContainerComponent.self]?.contentSize = [400, 400]
            } else {
                collection.container.components[EntityCollectionComponent.self]?.layout.itemSize = [40, 40]
            }
        })
        collection = f.collection
        try f.collection.apply(Array(0..<100))
        let tokens = try f.collection.container.children.map { try #require(f.collection.binding(for: $0)) }
        #expect(throws: EntityCollectionError.changedDuringUpdate) {
            if operation == "empty" {
                try f.collection.apply([])
            } else {
                f.collection.container.components[ScrollContainerComponent.self]?.offset = [0, 200]
                try f.collection.update()
            }
        }
        #expect(!mutate)
        #expect(f.collection.lastError as? EntityCollectionError == .changedDuringUpdate)
        #expect(f.collection.itemIDs == (operation == "empty" ? [] : Array(0..<100)))
        #expect(f.collection.realizedCount == 0 && f.collection.container.children.allSatisfy { !$0.isEnabled })
        for token in tokens { #expect(!f.collection.isCurrent(token)) }
        let configured = f.observations.configured
        f.renderer.flush()
        #expect(f.observations.configured == configured)
        try f.collection.update()
        #expect(f.collection.lastError == nil)
        if operation == "empty" {
            #expect(f.collection.realizedItemIDs.isEmpty && f.offset == .zero)
        } else {
            #expect(f.collection.realizedItemIDs == (change == "offset" ? Array(19...24) : change == "content-size" ? Array(9...14) : Array(4...7)))
        }
    }

    @Test(arguments: ["reparent", "remove", "other-world"])
    func foreignCellsAreNeverResetOrReclaimedAndTheMissingItemIsReplaced(change: String) throws {
        let f = try fixture(capacity: 8)
        try f.collection.apply(Array(0..<100))
        let root = try #require(f.collection.entity(for: 0))
        let token = try #require(f.collection.binding(for: root))
        let foreignParent = Entity(name: "foreign-owner")
        let otherWorld = World()
        f.world.addEntity(foreignParent)
        switch change {
        case "reparent": foreignParent.addChild(root)
        case "other-world": root.removeFromParent(); otherWorld.addEntity(root)
        default: root.removeFromParent()
        }
        root.name = "foreign-sentinel"
        root.position = [321, 654]
        root.components[InputTargetComponent.self]?.isFocusEnabled = false
        let parent = root.parent
        let world = root.world
        let children = root.children.map(\.id)
        f.renderer.flush()
        let replacement = try #require(f.collection.entity(for: 0))
        #expect(replacement !== root && replacement.parent === f.collection.container)
        #expect(f.collection.realizedItemIDs == [0, 1, 2, 3, 4])
        #expect(!f.collection.isCurrent(token) && f.collection.binding(for: root) == nil)
        #expect(root.parent === parent && root.world === world)
        #expect(root.name == "foreign-sentinel" && root.position == [321, 654])
        #expect(root.isEnabled && root.components[InputTargetComponent.self]?.isFocusEnabled == false)
        #expect(root.children.map(\.id) == children)
        #expect(!f.observations.released.contains(root.id))
        #expect(f.collection.lastError == nil && f.collection.pooledCount == 5)
        try f.collection.removeAll()
        #expect(root.parent === parent && root.world === world && root.isEnabled)
        #expect(root.name == "foreign-sentinel" && root.position == [321, 654])
    }

    @Test func detachedContainerRejectsMutationAndCanRecoverWhenReturnedToItsScene() throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<100))
        let roots = f.collection.container.children
        let tokens = try roots.map { try #require(f.collection.binding(for: $0)) }
        let other = World()
        f.collection.container.removeFromParent()
        other.addEntity(f.collection.container)
        #expect(throws: EntityCollectionError.notInScene) { try f.collection.apply([999]) }
        #expect(throws: EntityCollectionError.notInScene) { try f.collection.update() }
        #expect(f.collection.itemIDs == Array(0..<100))
        for token in tokens { #expect(!f.collection.isCurrent(token)) }
        #expect(f.collection.container.world === other && roots.allSatisfy(\.isEnabled))
        f.collection.container.removeFromParent()
        f.world.addEntity(f.collection.container)
        try f.collection.update()
        #expect(f.collection.realizedItemIDs == [0, 1, 2, 3, 4])
        #expect(Set(f.collection.container.children.map(\.id)) == Set(roots.map(\.id)))
        #expect(f.collection.lastError == nil)
    }

    @Test func navigationQueriesDoNotRealizeAndValidTicketCanRevealAnUnrealizedNeighbor() throws {
        let f = try fixture(overscan: 0)
        try f.collection.apply(Array(0..<10_000))
        let source = try #require(f.collection.entity(for: 3))
        let detail = try #require(source.findEntity(named: "detail"))
        let ticket = try #require(f.renderer.collectionNavigationTarget(from: detail, direction: .next))
        #expect(ticket.isCurrent && ticket.realizedEntity == nil)
        #expect(ticket.container === f.collection.container)
        let configured = f.observations.configured
        let offset = f.offset
        for _ in 0..<100 {
            #expect(f.renderer.collectionNavigationTarget(from: source, direction: .next) == ticket)
            #expect(ticket.realizedEntity == nil)
        }
        #expect(f.observations.configured == configured && f.offset == offset)
        let destination = try #require(try ticket.reveal())
        #expect(f.collection.itemID(for: destination) == 4)
        #expect(ticket.realizedEntity === destination && ticket.isCurrent)
        #expect(f.offset == [0, 20])
        #expect(f.collection.realizedItemIDs == [1, 2, 3, 4])
        #expect(f.renderer.inputFocusRegions().contains { $0.entity === destination })
    }

    @Test func navigationCacheRefreshesForEligibilityOrderAndArrangementWithoutQuerySideEffects() throws {
        var excluded: Set<Int> = [4]
        let f = try fixture(viewport: [60, 60],
            layout: .init(arrangement: .grid(columns: 3), itemSize: [20, 20], spacing: .zero),
            overscan: 0, isFocusable: { !excluded.contains($0) })
        try f.collection.apply(Array(0..<8))
        let first = try #require(f.collection.entity(for: 0))
        let one = try #require(f.collection.entity(for: 1))
        let beforeReload = try #require(f.renderer.collectionNavigationTarget(from: one, direction: .down))
        let skipped = try #require(beforeReload.realizedEntity)
        #expect(f.collection.itemID(for: skipped) == 7)
        excluded = []
        try f.collection.reload([4])
        #expect(!beforeReload.isCurrent)
        let afterReload = try #require(f.renderer.collectionNavigationTarget(from: one, direction: .down))
        let unskipped = try #require(afterReload.realizedEntity)
        #expect(f.collection.itemID(for: unskipped) == 4)
        try f.collection.apply([0, 7, 2, 3, 4, 5, 6, 1])
        let afterReorder = try #require(f.renderer.collectionNavigationTarget(from: first, direction: .next))
        let reordered = try #require(afterReorder.realizedEntity)
        #expect(f.collection.itemID(for: reordered) == 7)
        let configured = f.observations.configured
        let offset = f.offset
        // Query before flushing: arrangement invalidation must not depend on a render pass.
        f.collection.container.components[EntityCollectionComponent.self]?.layout.arrangement = .row
        #expect(f.renderer.collectionNavigationTarget(from: first, direction: .down) == nil)
        let row = try #require(f.renderer.collectionNavigationTarget(from: first, direction: .right))
        #expect(row.realizedEntity === reordered)
        f.collection.container.components[EntityCollectionComponent.self]?.layout.arrangement = .column
        #expect(f.renderer.collectionNavigationTarget(from: first, direction: .right) == nil)
        let column = try #require(f.renderer.collectionNavigationTarget(from: first, direction: .down))
        #expect(column.realizedEntity === reordered)
        f.collection.container.components[EntityCollectionComponent.self]?.layout.arrangement = .grid(columns: 2)
        let grid = try #require(f.renderer.collectionNavigationTarget(from: first, direction: .down))
        let gridRoot = try #require(grid.realizedEntity)
        #expect(f.collection.itemID(for: gridRoot) == 2)
        #expect(f.observations.configured == configured && f.offset == offset)
        try f.collection.apply([0, 2, 6])
        let shrunk = try #require(f.renderer.collectionNavigationTarget(from: first, direction: .down))
        let shrunkRoot = try #require(shrunk.realizedEntity)
        #expect(f.collection.itemID(for: shrunkRoot) == 6)
    }

    @Test(arguments: ["apply", "reload", "layout", "overscan", "viewport", "axes", "collection", "scroll", "focus-policy", "container"])
    func staleNavigationTicketsFailBeforeScrollingOrConfiguring(change: String) throws {
        let f = try fixture(overscan: 0)
        try f.collection.apply(Array(0..<100))
        let source = try #require(f.collection.entity(for: 3))
        let ticket = try #require(f.renderer.collectionNavigationTarget(from: source, direction: .next))
        try #require(ticket.isCurrent && ticket.realizedEntity == nil)
        switch change {
        case "apply": try f.collection.apply(Array(0..<99)) // Target 4 survives; the dataset revision still changed.
        case "reload": try f.collection.reload([3])
        case "layout": f.collection.container.components[EntityCollectionComponent.self]?.layout.spacing = [0, 1]
        case "overscan": f.collection.container.components[EntityCollectionComponent.self]?.overscan = 1
        case "viewport": f.collection.container.components[ScrollContainerComponent.self]?.size = [40, 40]
        case "axes": f.collection.container.components[ScrollContainerComponent.self]?.axes = .both
        case "collection": f.collection.container.components[EntityCollectionComponent.self]?.isEnabled = false
        case "scroll": f.collection.container.components[ScrollContainerComponent.self]?.isEnabled = false
        case "focus-policy": f.collection.container.components[ScrollContainerComponent.self]?.scrollsToFocusedEntity = false
        default: f.collection.container.isEnabled = false
        }
        let offset = f.offset
        let configured = f.observations.configured
        let pooled = f.collection.pooledCount
        #expect(!ticket.isCurrent && ticket.realizedEntity == nil)
        #expect(try ticket.reveal() == nil)
        #expect(f.offset == offset && f.observations.configured == configured && f.collection.pooledCount == pooled)
    }

    @Test func cloningCopiesConfigurationButCannotDriveTheOriginalRuntimeSource() throws {
        let f = try fixture(overscan: 0)
        try f.collection.apply(Array(0..<100))
        let clone = f.collection.container.clone()
        clone.position = [100, 0]
        f.world.addEntity(clone)
        f.renderer.flush()
        #expect(clone.components[EntityCollectionComponent.self] == f.collection.container.components[EntityCollectionComponent.self])
        let copiedRoot = try #require(clone.children.first)
        #expect(f.collection.binding(for: copiedRoot) == nil)
        #expect(f.renderer.collectionNavigationTarget(from: copiedRoot, direction: .next) == nil)
        let configured = f.observations.configured
        let ids = clone.children.map(\.id)
        clone.components[ScrollContainerComponent.self]?.offset = [0, 1_000]
        f.renderer.flush()
        #expect(f.offset == .zero && f.observations.configured == configured)
        #expect(clone.children.map(\.id) == ids)
        #expect(f.collection.realizedItemIDs == [0, 1, 2, 3])
        try scroll(f, to: [0, 400])
        #expect(clone.children.map(\.id) == ids)
        #expect(clone.components[ScrollContainerComponent.self]?.offset == [0, 1_000])
    }

    @Test(arguments: [SIMD2<Float>(0, 80), SIMD2<Float>(40, 0), SIMD2<Float>.zero])
    func zeroViewportDoesNotAllocateAndResizingCanRealizeTheDataset(viewport: SIMD2<Float>) throws {
        let f = try fixture(viewport: viewport)
        try f.collection.apply(Array(0..<10_000))
        #expect(f.collection.itemCount == 10_000 && f.collection.realizedCount == 0 && f.collection.pooledCount == 0)
        #expect(f.observations.configured.isEmpty && f.collection.lastError == nil)
        f.collection.container.components[ScrollContainerComponent.self]?.size = [40, 80]
        f.renderer.flush()
        #expect(f.collection.realizedItemIDs == [0, 1, 2, 3, 4])
        let tokens = try f.collection.container.children.map { try #require(f.collection.binding(for: $0)) }
        f.collection.container.components[ScrollContainerComponent.self]?.size = viewport
        f.renderer.flush()
        #expect(f.collection.realizedCount == 0)
        for token in tokens { #expect(!f.collection.isCurrent(token)) }
        #expect(f.collection.container.children.allSatisfy { !$0.isEnabled })
    }

    @Test(arguments: [false, true])
    func removingEveryItemClearsBindingsOffsetsAndInputAndTheCollectionRemainsReusable(removePool: Bool) throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<100))
        try scroll(f, to: [0, 400])
        let roots = f.collection.container.children
        let tokens = try roots.map { try #require(f.collection.binding(for: $0)) }
        if removePool { try f.collection.removeAll() } else { try f.collection.apply([]) }
        #expect(f.collection.itemIDs.isEmpty && f.collection.itemCount == 0)
        #expect(f.collection.realizedCount == 0 && f.collection.realizedItemIDs.isEmpty)
        #expect(f.offset == .zero)
        #expect(f.collection.container.components[ScrollContainerComponent.self]?.contentSize == .zero)
        #expect(f.renderer.inputFocusRegions().isEmpty)
        #expect(f.collection.container.world === f.world)
        #expect(try f.collection.reveal(0) == nil)
        for token in tokens { #expect(!f.collection.isCurrent(token)) }
        if removePool {
            #expect(f.collection.pooledCount == 0 && f.collection.container.children.isEmpty)
            for root in roots { #expect(f.renderer.node(for: root) == nil) }
        } else {
            #expect(f.collection.pooledCount == roots.count)
            #expect(roots.allSatisfy { !$0.isEnabled })
        }
        try f.collection.apply([20, 21])
        #expect(f.collection.realizedItemIDs == [20, 21] && f.collection.lastError == nil)
        for token in tokens { #expect(!f.collection.isCurrent(token)) }
    }

    @Test func modelFocusPredicateAndConfiguredRootPolicyBothAffectNativeFocusEligibility() throws {
        var excluded: Set<Int> = [1]
        let f = try fixture(isFocusable: { !excluded.contains($0) }, configure: { entity, id in
            if id == 2 { entity.components[InputTargetComponent.self]?.isFocusEnabled = false }
        })
        try f.collection.apply(Array(0..<100))
        let allowed = try #require(f.collection.entity(for: 0))
        let modelExcluded = try #require(f.collection.entity(for: 1))
        let configuredExcluded = try #require(f.collection.entity(for: 2))
        #expect(allowed.components[InputTargetComponent.self]?.isFocusEnabled == true)
        #expect(modelExcluded.components[InputTargetComponent.self]?.isFocusEnabled == false)
        #expect(configuredExcluded.components[InputTargetComponent.self]?.isFocusEnabled == false)
        #expect(f.renderer.inputFocusRegions().contains { $0.entity === allowed })
        #expect(!f.renderer.inputFocusRegions().contains { $0.entity === modelExcluded || $0.entity === configuredExcluded })
        let skipped = try #require(f.renderer.collectionNavigationTarget(from: allowed, direction: .next))
        #expect(skipped.realizedEntity === configuredExcluded) // Logical policy skips 1; native input still rejects 2.
        let old = try #require(f.collection.binding(for: modelExcluded))
        excluded = []
        try f.collection.reload([1])
        let newlyAllowed = try #require(f.collection.entity(for: 1))
        #expect(!f.collection.isCurrent(old))
        #expect(newlyAllowed.components[InputTargetComponent.self]?.isFocusEnabled == true)
        #expect(f.renderer.inputFocusRegions().contains { $0.entity === newlyAllowed })
        // A root configured with focus disabled must not leak that flag to a later item.
        try scroll(f, to: [0, 400])
        for id in f.collection.realizedItemIDs {
            #expect(f.collection.entity(for: id)?.components[InputTargetComponent.self]?.isFocusEnabled == true)
        }
    }

    @Test(arguments: [false, true])
    func nonfocusableItemsSuppressExplicitDescendantTargetsAndReuseRestoresEligibility(rootHasInput: Bool) throws {
        var excluded: Set<Int> = [1]
        let f = try fixture(viewport: [40, 20], overscan: 0, capacity: 1,
            isFocusable: { !excluded.contains($0) }, configure: { entity, _ in
                if !rootHasInput { entity.components.remove(InputTargetComponent.self) }
                let detail = try #require(entity.findEntity(named: "detail"))
                detail.components.set(InputTargetComponent())
            })
        try f.collection.apply([0, 1, 2])
        let root = try #require(f.collection.entity(for: 0))
        let detail = try #require(root.findEntity(named: "detail"))
        #expect(f.renderer.inputFocusRegions().contains { $0.entity === detail })
        try #require(try f.collection.reveal(1) === root)
        #expect(f.collection.itemID(for: detail) == 1)
        #expect(f.renderer.inputFocusRegions().isEmpty)
        #expect(f.renderer.navigationFocusRegions().isEmpty)
        #expect(f.collection.navigationTarget(for: 1) == nil)
        try #require(try f.collection.reveal(2) === root)
        #expect(f.renderer.inputFocusRegions().contains { $0.entity === detail })
        try #require(try f.collection.reveal(1) === root)
        excluded = []
        try f.collection.reload([1])
        #expect(f.renderer.inputFocusRegions().contains { $0.entity === detail })
    }

    @Test(arguments: [false, true])
    func clearingTheDatasetReleasesApplicationOwnedCellWorkExactlyOnce(removePool: Bool) throws {
        var outstanding: Set<Entity.ID> = []
        var released: [Entity.ID] = []
        let f = try fixture(onRelease: { entity in
            outstanding.remove(entity.id)
            released.append(entity.id)
        }, configure: { entity, _ in
            outstanding.insert(entity.id)
        })
        try f.collection.apply([0, 1, 2])
        let allocated = Set(f.collection.container.children.map(\.id))
        #expect(outstanding == allocated)
        if removePool { try f.collection.removeAll() } else { try f.collection.apply([]) }
        #expect(outstanding.isEmpty)
        #expect(Set(released) == allocated && released.count == allocated.count)
        if removePool { try f.collection.removeAll() } else { try f.collection.apply([]) }
        #expect(released.count == allocated.count)
    }

    @Test func cachedNavigationMatchesUniformGeometryIncludingPartialGridWraps() throws {
        for arrangement: EntityLayoutComponent.Arrangement in [.row, .column, .grid(columns: 3), .grid(columns: 20)] {
            let layout = EntityCollectionLayout(arrangement: arrangement, itemSize: [20, 20], spacing: .zero)
            let f = try fixture(viewport: [400, 400], layout: layout, overscan: 0)
            try f.collection.apply(Array(0..<7))
            for index in 0..<7 {
                let source = try #require(f.collection.entity(for: index))
                for direction in EntityFocusDirection.allCases {
                    for wraps in [false, true] {
                        let target = f.renderer.collectionNavigationTarget(from: source, direction: direction, wraps: wraps)
                        let actual = target?.realizedEntity.flatMap { f.collection.itemID(for: $0) }
                        #expect(actual == layout.neighbor(of: index, direction: direction, itemCount: 7, wraps: wraps))
                    }
                }
            }
        }
    }

    @Test func sparseLogicalNavigationSkipsThousandsOfDisabledIDsWithoutRealizingThem() throws {
        let f = try fixture(overscan: 0, isFocusable: { $0 == 0 || $0 == 9_999 })
        try f.collection.apply(Array(0..<10_000))
        let source = try #require(f.collection.entity(for: 0))
        let configurations = f.observations.configured
        let ticket = try #require(f.collection.navigationTarget(for: 9_999))
        for _ in 0..<100 {
            #expect(f.renderer.collectionNavigationTarget(from: source, direction: .next) == ticket)
            #expect(ticket.realizedEntity == nil)
        }
        #expect(f.observations.configured == configurations && f.collection.pooledCount == 4)
        let target = try #require(try ticket.reveal())
        #expect(f.collection.itemID(for: target) == 9_999)
        #expect(f.collection.pooledCount == 4)
    }


    @Test func collectionRestoresOwnedPositionsWithoutRebindingTheItem() throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<100))
        let root = try #require(f.collection.entity(for: 1))
        let binding = try #require(f.collection.binding(for: root))
        let position = root.position
        let configured = f.observations.configured
        root.position = [800, 800]
        f.renderer.flush()
        #expect(root.position == position)
        #expect(f.collection.isCurrent(binding))
        #expect(f.observations.configured == configured)
    }

}
