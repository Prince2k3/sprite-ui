@_spi(Backend) import ECSCore
import Foundation
@_spi(Backend) @testable import SpriteBackend
import SpriteKit
import Testing

@MainActor @Suite struct AdaptiveEntityCollectionTests {
    private final class Counts {
        var configured = 0
        var resized = 0
        var rejectResize = false
        var reentrantError: EntityCollectionError?
    }
    @MainActor private struct Fixture {
        let world: World
        let renderer: SpriteRenderer
        let collection: EntityCollection<Int>
        let counts: Counts
        var offset: SIMD2<Float> { collection.container.components[ScrollContainerComponent.self]?.offset ?? .zero }
    }
    private enum ResizeFailure: Error { case rejected }

    private func fixture(layout: EntityCollectionLayout = .init(itemSize: [40, 20], spacing: .zero),
                         viewport: SIMD2<Float> = [40, 80], capacity: Int = 48) throws -> Fixture {
        let world = World()
        let renderer = SpriteRenderer(world: world, size: CGSize(width: 400, height: 300))
        let template = Entity(components: SpriteComponent(color: .cyan, size: [40, 20]), InputTargetComponent())
        let counts = Counts()
        let collection = try EntityCollection<Int>(prefab: PrefabResource(root: template), scene: world,
            viewportSize: viewport, configuration: .init(layout: layout, overscan: 0), capacity: capacity,
            onResize: { entity, _, size in
                counts.resized += 1
                if counts.rejectResize { throw ResizeFailure.rejected }
                entity.components[SpriteComponent.self]?.size = size
            }) { entity, id in
                counts.configured += 1
                entity.name = "Item \(id)"
            }
        return Fixture(world: world, renderer: renderer, collection: collection, counts: counts)
    }

    @Test func variableRowsRealizeOnlyVisibleItemsAndReuseTheirPool() throws {
        let f = try fixture(capacity: 8)
        try f.collection.apply(Array(0..<10_000), itemSizes: [1: [40, 60], 3: [40, 30]])
        #expect(f.collection.realizedItemIDs == [0, 1])
        let first = try #require(f.collection.entity(for: 0))
        let token = try #require(f.collection.binding(for: first))
        #expect(f.collection.size(for: 1) == [40, 60])
        #expect(f.collection.layoutGeometry?.contentSize == [40, 200_050])
        _ = try #require(try f.collection.reveal(9_999))
        #expect(f.offset == [0, 199_970])
        #expect(f.collection.realizedItemIDs == Array(9_996...9_999))
        #expect(!f.collection.isCurrent(token))
        #expect(f.collection.pooledCount <= 8 && f.world.allEntities.count <= 10)
    }

    @Test func adaptiveResizeRetainsBindingsAndUpdatesArtworkWithoutReconfiguration() throws {
        let f = try fixture(layout: .adaptiveGrid(minimumItemWidth: 40, itemHeight: 20, spacing: .zero), viewport: [120, 60])
        try f.collection.apply(Array(0..<10_000))
        #expect(f.collection.layoutGeometry?.columnCount == 3)
        let first = try #require(f.collection.entity(for: 0))
        let token = try #require(f.collection.binding(for: first))
        let node = try #require(f.renderer.node(for: first))
        let configured = f.counts.configured
        f.collection.container.components[ScrollContainerComponent.self]?.size = [100, 60]
        f.renderer.flush()
        #expect(f.collection.layoutGeometry?.columnCount == 2)
        #expect(f.collection.size(for: 0) == [50, 20])
        #expect(first.components[SpriteComponent.self]?.size == [50, 20])
        #expect(f.collection.entity(for: 0) === first)
        #expect(f.collection.isCurrent(token))
        #expect(f.renderer.node(for: first) === node)
        #expect(f.counts.configured == configured)
        let resized = f.counts.resized
        for _ in 0..<100 { f.renderer.flush() }
        #expect(f.counts.resized == resized)
        #expect(f.collection.pooledCount <= 48)
    }

    @Test func reflowKeepsTheVisibleAnchorOffset() throws {
        let f = try fixture(layout: .adaptiveGrid(minimumItemWidth: 40, itemHeight: 20, spacing: .zero), viewport: [120, 60])
        try f.collection.apply(Array(0..<10_000))
        f.collection.container.components[ScrollContainerComponent.self]?.offset = [0, 205]
        f.renderer.flush()
        let anchor = try #require(f.collection.entity(for: 30))
        let token = try #require(f.collection.binding(for: anchor))
        f.collection.container.components[ScrollContainerComponent.self]?.size = [100, 60]
        f.renderer.flush()
        #expect(f.offset == [0, 305])
        #expect(f.collection.entity(for: 30) === anchor && f.collection.isCurrent(token))
        #expect(f.collection.layoutGeometry?.itemOrigin(at: 30).map { $0.y - f.offset.y } == -5)
    }

    @Test func explicitRevealWinsOverAnUnpresentedResizeAnchor() throws {
        let f = try fixture(layout: .adaptiveGrid(minimumItemWidth: 40, itemHeight: 20, spacing: .zero), viewport: [120, 60])
        try f.collection.apply(Array(0..<1_000))
        f.collection.container.components[ScrollContainerComponent.self]?.offset = [0, 205]
        f.renderer.flush()
        f.collection.container.components[ScrollContainerComponent.self]?.size = [100, 60]
        _ = try #require(try f.collection.reveal(500))
        #expect(f.offset == [0, 4_960])
        #expect(f.collection.entity(for: 500) != nil)
        f.renderer.flush()
        #expect(f.offset == [0, 4_960])
    }

    @Test func survivingFocusTakesPriorityWhenReflowWouldClipIt() throws {
        let f = try fixture(layout: .adaptiveGrid(minimumItemWidth: 40, itemHeight: 20, spacing: .zero), viewport: [120, 60])
        try f.collection.apply(Array(0..<10_000))
        f.collection.container.components[ScrollContainerComponent.self]?.offset = [0, 205]
        f.renderer.flush()
        let focused = try #require(f.collection.entity(for: 41))
        let token = try #require(f.collection.binding(for: focused))
        f.world.publish(InputEvents.FocusChanged(entity: focused, isFocused: true), from: focused)
        f.collection.container.components[ScrollContainerComponent.self]?.size = [100, 60]
        f.renderer.flush()
        #expect(f.offset == [0, 360])
        #expect(f.collection.entity(for: 41) === focused && f.collection.isCurrent(token))
        #expect(f.renderer.inputFocusRegions().contains { $0.entity === focused })
    }

    @Test func sizesSurviveReorderingAndCanBeResetAndInvalidSizesAreAtomic() throws {
        let f = try fixture()
        try f.collection.apply([0, 1, 2], itemSizes: [1: [40, 60]])
        let first = try #require(f.collection.entity(for: 0))
        let token = try #require(f.collection.binding(for: first))
        #expect(throws: EntityCollectionError.invalidConfiguration) {
            try f.collection.apply([99], itemSizes: [99: [.nan, 20]])
        }
        #expect(f.collection.itemIDs == [0, 1, 2] && f.collection.isCurrent(token))
        try f.collection.apply([1, 0, 2])
        #expect(f.collection.size(for: 1) == [40, 60])
        try f.collection.apply([1, 0, 2], itemSizes: [:])
        #expect(f.collection.size(for: 1) == [40, 20])
        try f.collection.apply([1, 0, 2], itemSizes: [99: [-1, 0]])
        #expect(f.collection.size(for: 99) == nil && f.collection.lastError == nil)
    }

    @Test func failedResizeParksCellsAndAnExplicitUpdateRetries() throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<20))
        f.counts.rejectResize = true
        #expect(throws: ResizeFailure.self) { try f.collection.apply(Array(0..<20), itemSizes: [0: [40, 90]]) }
        #expect(f.collection.realizedCount == 0 && f.collection.lastError != nil)
        let resized = f.counts.resized
        for _ in 0..<5 { f.renderer.flush() }
        #expect(f.counts.resized == resized)
        f.counts.rejectResize = false
        try f.collection.update()
        #expect(f.collection.realizedCount > 0 && f.collection.lastError == nil)
        #expect(f.collection.size(for: 0) == [40, 90])
    }

    @Test func resizeCallbacksCannotReenterTheController() throws {
        let world = World()
        let renderer = SpriteRenderer(world: world)
        let template = PrefabResource(root: Entity(components: SpriteComponent(color: .cyan, size: [40, 20])))
        var collection: EntityCollection<Int>?
        let counts = Counts()
        let controller = try EntityCollection<Int>(prefab: template, scene: world, viewportSize: [40, 80],
            configuration: .init(layout: .init(itemSize: [40, 20], spacing: .zero)),
            onResize: { _, _, _ in
                do { try collection?.update() }
                catch { counts.reentrantError = error as? EntityCollectionError }
            }) { _, _ in }
        collection = controller
        defer { collection = nil }
        try controller.apply([0, 1])
        #expect(counts.reentrantError == .reentrantOperation)
        #expect(controller.realizedCount == 2)
        _ = renderer
    }

    @Test func aResizeHookCannotDeactivateAndReviveAnExistingBinding() throws {
        let world = World()
        let renderer = SpriteRenderer(world: world)
        let prefab = PrefabResource(root: Entity(components: SpriteComponent(color: .cyan, size: [40, 20])))
        let counts = Counts()
        let collection = try EntityCollection<Int>(prefab: prefab, scene: world, viewportSize: [40, 80],
            configuration: .init(layout: .init(itemSize: [40, 20], spacing: .zero)),
            onResize: { entity, _, _ in
                if counts.rejectResize { entity.isEnabled = false; entity.isEnabled = true }
            }) { _, _ in }
        try collection.apply([0, 1])
        let first = try #require(collection.entity(for: 0))
        let binding = try #require(collection.binding(for: first))
        counts.rejectResize = true
        #expect(throws: EntityCollectionError.changedDuringUpdate) { try collection.apply([0, 1], itemSizes: [0: [40, 40]]) }
        #expect(!collection.isCurrent(binding) && collection.realizedCount == 0)
        _ = renderer
    }

    @Test(arguments: [0, 1, 2])
    func disabledCollectionsAcceptSizeUpdatesWithoutRealizingCells(mode: Int) throws {
        let f = try fixture(layout: .adaptiveGrid(minimumItemWidth: 40, itemHeight: 20, spacing: .zero), viewport: [120, 60])
        try f.collection.apply(Array(0..<100))
        let count = f.counts.configured
        if mode == 0 { f.collection.container.components[EntityCollectionComponent.self]?.isEnabled = false }
        if mode == 1 { f.collection.container.components[ScrollContainerComponent.self]?.isEnabled = false }
        if mode == 2 { f.collection.container.isEnabled = false }
        try f.collection.apply(Array(100..<200), itemSizes: [100: [40, 90]])
        #expect(f.collection.realizedCount == 0 && f.counts.configured == count)
        #expect(f.collection.size(for: 100) == [40, 90])
        if mode == 0 { f.collection.container.components[EntityCollectionComponent.self]?.isEnabled = true }
        if mode == 1 { f.collection.container.components[ScrollContainerComponent.self]?.isEnabled = true }
        if mode == 2 { f.collection.container.isEnabled = true }
        f.renderer.flush()
        #expect(f.collection.entity(for: 100) != nil && f.collection.lastError == nil)
    }

    @Test func oversizedItemsCanBeRevealedRepeatedlyWithoutScrollOscillation() throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<20), itemSizes: [10: [40, 200]])
        for _ in 0..<4 {
            _ = try #require(try f.collection.reveal(10))
            #expect(f.offset == [0, 200])
        }
    }

    @Test func pureGeometryAndNavigationQueriesNeverRealizeOffscreenItems() throws {
        let f = try fixture()
        try f.collection.apply(Array(0..<10_000), itemSizes: [1: [40, 60]])
        let count = f.collection.pooledCount
        for _ in 0..<100 {
            #expect(f.collection.size(for: 9_999) == [40, 20])
            #expect(f.collection.navigationTarget(for: 9_999)?.realizedEntity == nil)
            #expect(f.collection.layoutGeometry?.columnCount == 1)
        }
        #expect(f.collection.pooledCount == count)
        let ticket = try #require(f.collection.navigationTarget(for: 9_999))
        try f.collection.apply(Array(0..<10_000), itemSizes: [9_999: [40, 60]])
        let staleResult = try ticket.reveal()
        #expect(!ticket.isCurrent && staleResult == nil)
    }
}
