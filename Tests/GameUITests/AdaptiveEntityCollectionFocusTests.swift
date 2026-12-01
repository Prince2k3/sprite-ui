@_spi(Backend) import ECSCore
import Foundation
@testable import GameUI
@_spi(Backend) import SpriteBackend
import Testing

#if !os(tvOS)
@MainActor @Suite struct AdaptiveEntityCollectionFocusTests {
    @Test func variableHeightFocusSurvivesAdaptiveReflowAndActivationKeepsItsID() throws {
        let host = GameHost()
        host.updateSurfaceGeometry(.init(size: CGSize(width: 400, height: 300)))
        let template = PrefabResource(root: Entity(components:
            SpriteComponent(color: .cyan, size: [40, 20]), InputTargetComponent()))
        let collection = try EntityCollection<Int>(prefab: template, scene: host.world,
            viewportSize: [120, 60], configuration: .init(layout:
                .adaptiveGrid(minimumItemWidth: 40, itemHeight: 20, spacing: .zero), overscan: 0), capacity: 48,
            onResize: { entity, _, size in entity.components[SpriteComponent.self]?.size = size }) { entity, id in
                entity.name = "Item \(id)"
                entity.components.set(InputTargetComponent(focusOrder: id, isDefaultFocus: id == 0))
            }
        try collection.apply(Array(0..<10_000), itemSizes: [41: [40, 40]])
        host.renderer.flush()
        let controller = EntityFocusController()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        try #require(try controller.requestFocus(in: collection, on: 41))
        let focused = try #require(controller.focusedEntity)
        let binding = try #require(collection.binding(for: focused))
        var activated: [Int] = []
        let subscription = host.world.subscribe(to: InputEvents.Activated.self) { event in
            if let id = collection.itemID(for: event.entity) { activated.append(id) }
        }
        collection.container.components[ScrollContainerComponent.self]?.size = [100, 60]
        host.renderer.flush()
        controller.refresh()
        #expect(collection.layoutGeometry?.columnCount == 2)
        #expect(controller.focusedEntity === focused)
        #expect(collection.isCurrent(binding))
        #expect(host.renderer.inputFocusRegions().contains { $0.entity === focused })
        #expect(activated.isEmpty)
        #expect(controller.activateFocusedEntity())
        #expect(activated == [41])
        #expect(collection.pooledCount <= 48)
        _ = subscription
    }

    @Test func variableRowsNavigateUnrealizedItemsAndOldTicketsRejectSizeChanges() throws {
        let host = GameHost()
        host.updateSurfaceGeometry(.init(size: CGSize(width: 400, height: 300)))
        let prefab = PrefabResource(root: Entity(components: SpriteComponent(color: .cyan, size: [40, 20]), InputTargetComponent()))
        let collection = try EntityCollection<Int>(prefab: prefab, scene: host.world,
            viewportSize: [40, 60], configuration: .init(layout: .init(itemSize: [40, 20], spacing: .zero), overscan: 0), capacity: 8,
            onResize: { entity, _, size in entity.components[SpriteComponent.self]?.size = size }) { entity, id in
                entity.components.set(InputTargetComponent(focusOrder: id, isDefaultFocus: id == 0))
            }
        let ids = Array(0..<1_000)
        let sizes = Dictionary(uniqueKeysWithValues: ids.filter { $0.isMultiple(of: 3) }.map { ($0, SIMD2<Float>(40, 40)) })
        try collection.apply(ids, itemSizes: sizes)
        host.renderer.flush()
        let controller = EntityFocusController()
        try #require(controller.attach(to: host))
        defer { controller.detach(from: host) }
        try #require(try controller.requestFocus(in: collection, on: 0))
        for expected in 1...20 {
            try #require(controller.move(.down))
            #expect(controller.focusedEntity.flatMap { collection.itemID(for: $0) } == expected)
            #expect(host.renderer.inputFocusRegions().contains { $0.entity === controller.focusedEntity })
            #expect(collection.pooledCount <= 8)
        }
        let old = try #require(collection.navigationTarget(for: 999))
        try collection.apply(ids, itemSizes: [999: [40, 80]])
        #expect(!old.isCurrent)
        let result = try old.reveal()
        #expect(result == nil)
    }
}
#endif
