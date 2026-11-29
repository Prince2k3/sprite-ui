@_spi(Backend) import ECSCore
import Foundation
@testable import GameUI
@_spi(Backend) import SpriteBackend
import Testing

// UIKit acquisition requires a native focus environment. These fixtures exercise
// the shared collection policy and deferred ticket validation without proxies.
#if !os(tvOS)
@MainActor @Suite struct EntityCollectionFocusTests {
    private final class ConfigurationCount {
        var value = 0
    }

    @MainActor private struct Fixture {
        let host: GameHost
        let collection: EntityCollection<Int>
        let controller: EntityFocusController
        let configurations: ConfigurationCount

        var offset: SIMD2<Float> { collection.container.components[ScrollContainerComponent.self]?.offset ?? .zero }
        var focusedID: Int? { controller.focusedEntity.flatMap { collection.itemID(for: $0) } }
        var focusedIsVisible: Bool {
            host.renderer.inputFocusRegions().contains { $0.entity === controller.focusedEntity && $0.viewportID == "main" }
        }
    }

    private func fixture(arrangement: EntityLayoutComponent.Arrangement = .column,
                         isFocusable: @escaping @MainActor (Int) -> Bool = { _ in true },
                         configure: @escaping @MainActor (Entity, Int) throws -> Void = { _, _ in }) throws -> Fixture {
        let host = GameHost()
        host.updateSurfaceGeometry(.init(size: CGSize(width: 400, height: 300)))
        let template = Entity(name: "Cell", components:
            SpriteComponent(color: .cyan, size: [40, 40]), InputTargetComponent())
        let count = ConfigurationCount()
        let collection = try EntityCollection<Int>(prefab: PrefabResource(root: template), scene: host.world,
            viewportSize: [80, 80],
            configuration: .init(layout: .init(arrangement: arrangement, itemSize: [40, 40], spacing: .zero), overscan: 0),
            capacity: 16, isFocusable: isFocusable) { entity, id in
                count.value += 1
                entity.name = "Item \(id)"
                entity.components.set(InputTargetComponent(focusOrder: id, isDefaultFocus: id == 0))
                try configure(entity, id)
            }
        var scroll = try #require(collection.container.components[ScrollContainerComponent.self])
        scroll.axes = .both
        collection.container.components.set(scroll)
        try collection.apply(Array(0..<10_000))
        host.renderer.flush()
        let controller = EntityFocusController()
        try #require(controller.attach(to: host))
        return Fixture(host: host, collection: collection, controller: controller, configurations: count)
    }

    private func expectBounded(_ fixture: Fixture, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(fixture.collection.itemCount == 10_000, sourceLocation: sourceLocation)
        #expect(fixture.collection.realizedCount <= 8, sourceLocation: sourceLocation)
        #expect(fixture.collection.pooledCount <= 16, sourceLocation: sourceLocation)
        #expect(fixture.host.renderer.inputFocusRegions().count <= 8, sourceLocation: sourceLocation)
        #expect(Array(fixture.host.world.allEntities).count < 40, sourceLocation: sourceLocation)
    }

    @Test(arguments: [EntityFocusDirection.next, .down])
    func sequentialAndArrowMovesCrossUnrealizedCells(direction: EntityFocusDirection) throws {
        let f = try fixture()
        defer { f.controller.detach(from: f.host) }
        try #require(try f.controller.requestFocus(in: f.collection, on: 0))
        for expected in 1...12 {
            try #require(f.controller.move(direction))
            #expect(f.focusedID == expected)
            #expect(f.focusedIsVisible)
            expectBounded(f)
        }
        #expect(f.offset.y > 0)
        #expect(f.configurations.value < 40)
        #expect(f.controller.move(direction == .next ? .previous : .up))
        #expect(f.focusedID == 11)
    }

    @Test func horizontalAndGridArrowsUseLogicalLayout() throws {
        let row = try fixture(arrangement: .row)
        defer { row.controller.detach(from: row.host) }
        try #require(try row.controller.requestFocus(in: row.collection, on: 0))
        for _ in 0..<5 { try #require(row.controller.move(.right)) }
        #expect(row.focusedID == 5 && row.offset.x > 0 && row.focusedIsVisible)
        #expect(row.controller.move(.left))
        #expect(row.focusedID == 4)
        expectBounded(row)

        let grid = try fixture(arrangement: .grid(columns: 4))
        defer { grid.controller.detach(from: grid.host) }
        try #require(try grid.controller.requestFocus(in: grid.collection, on: 0))
        for _ in 0..<5 { try #require(grid.controller.move(.down)) }
        #expect(grid.focusedID == 20 && grid.offset.y > 0 && grid.focusedIsVisible)
        #expect(grid.controller.move(.up))
        #expect(grid.focusedID == 16)
        expectBounded(grid)
    }

    @Test func explicitIDRevealsTheLastOfTenThousandItems() throws {
        let f = try fixture()
        defer { f.controller.detach(from: f.host) }
        try #require(f.collection.entity(for: 9_999) == nil)
        #expect(try f.controller.requestFocus(in: f.collection, on: 9_999, inViewport: "main"))
        #expect(f.focusedID == 9_999 && f.focusedIsVisible && f.offset.y > 0)
        #expect(f.controller.activateFocusedEntity())
        expectBounded(f)
        #expect(f.configurations.value < 16)
    }

    @Test func guideQueriesNeverRealizeOrWrapTheVisibleSubset() throws {
        let f = try fixture()
        defer { f.controller.detach(from: f.host) }
        f.collection.container.components.set(FocusGroupComponent(id: "collection", wrapsNavigation: true))
        f.host.renderer.flush()
        try #require(try f.controller.requestFocus(in: f.collection, on: 1))
        let key = try #require(f.host.entityFocus.focusedKey)
        let ticket = try #require(f.controller.collectionNavigationTarget(from: key, direction: .next))
        try #require(ticket.realizedEntity == nil)
        let offset = f.offset, configured = f.configurations.value, realized = f.collection.realizedCount
        for _ in 0..<100 {
            #expect(f.controller.navigationDestination(from: key, direction: .next) == nil)
            #expect(f.controller.navigationDestination(from: key, direction: .down) == nil)
        }
        #expect(f.offset == offset && f.configurations.value == configured && f.collection.realizedCount == realized)
        #expect(f.controller.move(.next))
        #expect(f.focusedID == 2)
    }

    @Test func modalRejectionCannotScrollOrRealizeBackgroundItems() throws {
        let f = try fixture()
        defer { f.controller.detach(from: f.host) }
        try #require(try f.controller.requestFocus(in: f.collection, on: 1))
        let source = try #require(f.host.entityFocus.focusedKey)
        let ticket = try #require(f.controller.collectionNavigationTarget(from: source, direction: .down))
        try #require(ticket.realizedEntity == nil)
        let modal = Entity(name: "Dialog", components: FocusGroupComponent(id: "dialog", isModal: true))
        let confirm = Entity(components: SpriteComponent(color: .cyan, size: [40, 40]), InputTargetComponent())
        confirm.position = [120, 80]
        modal.addChild(confirm)
        f.host.world.addEntity(modal)
        f.host.renderer.flush()
        f.controller.refresh()
        try #require(f.controller.focusedEntity === confirm)
        let offset = f.offset, configured = f.configurations.value, realized = f.collection.realizedCount
        #expect(try !f.controller.requestFocus(in: f.collection, on: 9_999))
        #expect(try !f.controller.requestCollectionNavigationFocus(ticket, inViewport: "main"))
        #expect(f.offset == offset && f.configurations.value == configured && f.collection.realizedCount == realized)
        #expect(f.controller.focusedEntity === confirm)
    }

    @Test(arguments: ["group", "collection", "visibility", "input", "focus", "controller", "scroll", "viewport"])
    func policyRejectsBeforeRealization(policy: String) throws {
        let f = try fixture()
        defer { f.controller.detach(from: f.host) }
        switch policy {
        case "group": f.collection.container.components.set(FocusGroupComponent(id: "collection", isEnabled: false))
        case "collection":
            var component = try #require(f.collection.container.components[EntityCollectionComponent.self])
            component.isEnabled = false
            f.collection.container.components.set(component)
        case "visibility": f.collection.container.components.set(VisibilityComponent(isVisible: false))
        case "input": f.collection.container.components.set(InputTargetComponent(isEnabled: false))
        case "focus": f.collection.container.components.set(InputTargetComponent(isFocusEnabled: false))
        case "controller": f.controller.isEnabled = false
        case "scroll":
            var scroll = try #require(f.collection.container.components[ScrollContainerComponent.self])
            scroll.scrollsToFocusedEntity = false
            f.collection.container.components.set(scroll)
        default: break
        }
        f.host.renderer.flush()
        f.controller.refresh()
        let offset = f.offset, configured = f.configurations.value, realized = f.collection.realizedCount
        #expect(try !f.controller.requestFocus(in: f.collection, on: 9_999,
                                              inViewport: policy == "viewport" ? "missing" : "main"))
        #expect(f.offset == offset && f.configurations.value == configured && f.collection.realizedCount == realized)
    }

    @Test func revealOptOutStillAllowsVisibleIDsButNeverScrollsOrRealizesOffscreenIDs() throws {
        let f = try fixture()
        defer { f.controller.detach(from: f.host) }
        f.collection.container.components.set(FocusGroupComponent(id: "collection", wrapsNavigation: true))
        var scroll = try #require(f.collection.container.components[ScrollContainerComponent.self])
        scroll.scrollsToFocusedEntity = false
        f.collection.container.components.set(scroll)
        f.host.renderer.flush()
        f.controller.refresh()
        let offset = f.offset, configured = f.configurations.value, realized = f.collection.realizedCount
        let visibleTicket = try #require(f.collection.navigationTarget(for: 1))
        let unseenTicket = try #require(f.collection.navigationTarget(for: 9_999))
        #expect(visibleTicket.isCurrent && !visibleTicket.canReveal)
        #expect(unseenTicket.isCurrent && !unseenTicket.canReveal && unseenTicket.realizedEntity == nil)
        try #require(try f.controller.requestFocus(in: f.collection, on: 1))
        #expect(f.focusedID == 1 && f.focusedIsVisible)
        let source = try #require(f.host.entityFocus.focusedKey)
        #expect(f.controller.navigationDestination(from: source, direction: .next) == nil)
        #expect(!f.controller.move(.next))
        #expect(!f.controller.move(.down))
        #expect(try !f.controller.requestFocus(in: f.collection, on: 9_999))
        #expect(try !f.controller.requestCollectionNavigationFocus(unseenTicket, inViewport: "main"))
        #expect(f.offset == offset && f.configurations.value == configured && f.collection.realizedCount == realized)
        #expect(f.focusedID == 1 && f.focusedIsVisible)
        #expect(f.controller.activateFocusedEntity())
        expectBounded(f)
        // An application-requested scroll is independent of automatic focus reveal.
        try #require(try f.collection.reveal(9_999) != nil)
        f.host.renderer.flush()
        #expect(try f.controller.requestFocus(in: f.collection, on: 9_999))
        #expect(f.focusedID == 9_999 && f.focusedIsVisible)
    }

    @Test func modelEligibilitySkipsDisabledIDsWithoutRealizingThem() throws {
        let f = try fixture(isFocusable: { $0 != 1 && $0 != 2 && $0 != 9_999 })
        defer { f.controller.detach(from: f.host) }
        let offset = f.offset, configured = f.configurations.value
        #expect(try !f.controller.requestFocus(in: f.collection, on: 9_999))
        #expect(f.offset == offset && f.configurations.value == configured)
        try #require(try f.controller.requestFocus(in: f.collection, on: 0))
        #expect(f.controller.move(.next))
        #expect(f.focusedID == 3 && f.focusedIsVisible)
    }

    @Test(arguments: [false, true])
    func configuredInputPolicyCannotAcquireFocus(focusDisabled: Bool) throws {
        let f = try fixture(configure: { entity, id in
            if id == 1 {
                entity.components.set(InputTargetComponent(isEnabled: focusDisabled, isFocusEnabled: !focusDisabled))
            }
        })
        defer { f.controller.detach(from: f.host) }
        let offset = f.offset, configured = f.configurations.value
        #expect(try !f.controller.requestFocus(in: f.collection, on: 1))
        #expect(f.offset == offset && f.configurations.value == configured)
        #expect(f.focusedID != 1)
    }

    @Test func recycledCellsCancelHeldActivationAndOldPointerCapture() throws {
        let f = try fixture()
        defer { f.controller.detach(from: f.host) }
        try #require(try f.controller.requestFocus(in: f.collection, on: 0))
        let first = try #require(f.controller.focusedEntity)
        let binding = try #require(f.collection.binding(for: first))
        let region = try #require(f.host.renderer.inputFocusRegions().first { $0.entity === first })
        let contact = f.host.beginInput(at: region.activationPoint)
        defer { f.host.endInput(contact) }
        let capture = TargetedInputCapture<Int>()
        let oldValue = try #require(capture.resolve(1, start: region.activationPoint, host: f.host, resolver: { $0 }))
        try #require(oldValue.entity === first)
        var activated = 0
        let token = f.host.world.subscribe(to: InputEvents.Activated.self) { _ in activated += 1 }
        defer { token.cancel() }
        f.controller.beginNativeActivation()
        try #require(try f.controller.requestFocus(in: f.collection, on: 9_999))
        #expect(!f.collection.isCurrent(binding))
        #expect(!f.controller.endNativeActivation())
        #expect(capture.resolve(2, start: region.activationPoint, host: f.host, resolver: { $0 }) == nil)
        #expect(activated == 0)
        #expect(f.controller.activateFocusedEntity())
        #expect(activated == 1)
        // Reacquiring the original logical ID must not revive an old capture.
        try #require(try f.controller.requestFocus(in: f.collection, on: 0))
        #expect(capture.resolve(3, start: region.activationPoint, host: f.host, resolver: { $0 }) == nil)
        #expect(!f.collection.isCurrent(binding))
        expectBounded(f)
    }

    @Test(arguments: [false, true])
    func datasetEditsInvalidateQueuedTicketsEvenWhenTheTargetSurvives(removeTarget: Bool) throws {
        let f = try fixture()
        defer { f.controller.detach(from: f.host) }
        try #require(try f.controller.requestFocus(in: f.collection, on: 1))
        let key = try #require(f.host.entityFocus.focusedKey)
        let ticket = try #require(f.controller.collectionNavigationTarget(from: key, direction: .next))
        try #require(ticket.realizedEntity == nil)
        try f.collection.apply(Array(0..<10_000).filter { $0 != (removeTarget ? 2 : 9_999) })
        f.host.renderer.flush()
        f.controller.refresh()
        let offset = f.offset, configured = f.configurations.value, realized = f.collection.realizedCount
        #expect(!ticket.isCurrent)
        #expect(try !f.controller.requestCollectionNavigationFocus(ticket, inViewport: "main"))
        #expect(f.offset == offset && f.configurations.value == configured && f.collection.realizedCount == realized)
        #expect(f.focusedID != 2)
        #expect(!f.controller.endNativeActivation())
    }

    @Test func controllerFocusSurvivesReorderInsertionAndRemovalAboveTheSelectedID() throws {
        let f = try fixture()
        defer { f.controller.detach(from: f.host) }
        let selectedID = 5_000
        try #require(try f.controller.requestFocus(in: f.collection, on: selectedID))
        let original = try #require(f.controller.focusedEntity)
        let key = try #require(f.host.entityFocus.focusedKey)
        let binding = try #require(f.collection.binding(for: original))
        let activationRevision = original.activationRevision
        var focusChanges: [Bool] = []
        var activatedIDs: [Int] = []
        let tokens = [
            f.host.world.subscribe(to: InputEvents.FocusChanged.self) { event in
                if event.entity === original { focusChanges.append(event.isFocused) }
            },
            f.host.world.subscribe(to: InputEvents.Activated.self) { event in
                activatedIDs.append(f.collection.itemID(for: event.entity) ?? -1)
            }
        ]
        defer { tokens.forEach { $0.cancel() } }
        var reordered = Array(0..<10_000)
        reordered.remove(at: selectedID)
        reordered.insert(selectedID, at: 8_000)
        let insertedAbove = [10_000, 10_001] + reordered
        let removedAbove = insertedAbove.filter { $0 != 10_000 && $0 != 1_234 }
        for (index, ids) in [reordered, insertedAbove, removedAbove].enumerated() {
            try f.collection.apply(ids)
            f.host.renderer.flush()
            f.controller.refresh()
            // Verify the real session and its visible activation witness. The
            // collection's remembered ID or published events alone are insufficient.
            #expect(f.controller.focusedEntity === original)
            #expect(f.host.entityFocus.focusedEntity === original)
            #expect(f.host.entityFocus.focusedKey == key)
            #expect(f.host.entityFocus.isCurrentFocus(key))
            #expect(f.focusedID == selectedID && f.focusedIsVisible)
            #expect(f.controller.focusedViewportID == key.viewportID)
            #expect(original.activationRevision == activationRevision)
            #expect(f.collection.binding(for: original) == binding)
            #expect(f.collection.isCurrent(binding))
            #expect(focusChanges.isEmpty)
            #expect(f.controller.activateFocusedEntity())
            #expect(activatedIDs == Array(repeating: selectedID, count: index + 1))
            #expect(f.collection.realizedCount <= 8 && f.collection.pooledCount <= 16)
        }
        expectBounded(f)
    }

    @Test func removingFocusedIDCannotActivateItsReplacement() throws {
        let f = try fixture()
        defer { f.controller.detach(from: f.host) }
        try #require(try f.controller.requestFocus(in: f.collection, on: 0))
        f.controller.beginNativeActivation()
        var activated = 0
        let token = f.host.world.subscribe(to: InputEvents.Activated.self) { _ in activated += 1 }
        defer { token.cancel() }
        try f.collection.apply(Array(1..<10_000))
        f.host.renderer.flush()
        f.controller.refresh()
        #expect(!f.controller.endNativeActivation())
        #expect(activated == 0 && f.focusedID != 0)
        #expect(try !f.controller.requestFocus(in: f.collection, on: 0))
        // Refresh acquires the surviving visible item. Logical movement then
        // follows the edited dataset, including crossing its realized window.
        try #require(f.focusedID == 1 && f.focusedIsVisible)
        try #require(f.controller.move(.next))
        #expect(f.focusedID == 2 && f.focusedIsVisible)
        try #require(f.controller.move(.down))
        #expect(f.focusedID == 3 && f.focusedIsVisible)
        #expect(f.controller.move(.previous))
        #expect(f.focusedID == 2 && f.focusedIsVisible)
        #expect(!f.controller.endNativeActivation())
        #expect(activated == 0)
        #expect(f.controller.activateFocusedEntity())
        #expect(activated == 1)
    }

    @Test(arguments: [false, true])
    func manualScrollThenReorderDoesNotResurrectBlurredFocus(useExplicitUpdate: Bool) throws {
        // No newly visible item can gain focus and overwrite stale backend
        // bookkeeping. A manual scroll must retire the original focus itself.
        let f = try fixture(isFocusable: { $0 == 0 })
        defer { f.controller.detach(from: f.host) }
        try #require(try f.controller.requestFocus(in: f.collection, on: 0))
        let original = try #require(f.controller.focusedEntity)
        var blurCount = 0
        let token = f.host.world.subscribe(to: InputEvents.FocusChanged.self) { event in
            if event.entity === original && !event.isFocused { blurCount += 1 }
        }
        defer { token.cancel() }
        f.controller.beginNativeActivation()
        if useExplicitUpdate {
            var scroll = try #require(f.collection.container.components[ScrollContainerComponent.self])
            scroll.offset = [0, 8_000]
            f.collection.container.components.set(scroll)
            try f.collection.update()
        } else {
            try #require(f.host.renderer.scroll(f.collection.container, by: [0, 8_000]))
        }
        f.controller.refresh()
        try #require(blurCount > 0)
        try #require(f.controller.focusedEntity == nil)
        try #require(f.collection.entity(for: 0) == nil)
        try #require(f.offset == SIMD2<Float>(0, 8_000))
        #expect(!f.controller.endNativeActivation())
        // ID 200 is the visible anchor at offset 8,000. Moving ID 0 to
        // the end shifts that anchor up one 40-point cell, to offset 7,960.
        // A stale focused ID would instead pin the viewport to the dataset end.
        try f.collection.apply(Array(1..<10_000) + [0])
        f.host.renderer.flush()
        f.controller.refresh()
        #expect(f.offset == SIMD2<Float>(0, 7_960))
        #expect(f.collection.entity(for: 200) != nil)
        #expect(f.collection.entity(for: 0) == nil)
        #expect(f.controller.focusedEntity == nil)
        #expect(!f.controller.activateFocusedEntity())
        expectBounded(f)
    }

    @Test func reentrantClearDuringRevealCancelsTheSelection() throws {
        let f = try fixture()
        defer { f.controller.detach(from: f.host) }
        try #require(try f.controller.requestFocus(in: f.collection, on: 0))
        let first = try #require(f.controller.focusedEntity)
        let token = f.host.world.subscribe(to: InputEvents.FocusChanged.self) { event in
            if event.entity === first && !event.isFocused { f.controller.clearFocus() }
        }
        defer { token.cancel() }
        #expect(try !f.controller.requestFocus(in: f.collection, on: 9_999))
        #expect(f.controller.focusedEntity == nil)
        #expect(!f.controller.activateFocusedEntity())
    }

    private enum ConfigurationFailure: Error { case rejected }

    @Test func throwingRevealUnwindsSelectionAndCannotActivateAParkedCell() throws {
        let f = try fixture(configure: { _, id in
            if id == 9_999 { throw ConfigurationFailure.rejected }
        })
        defer { f.controller.detach(from: f.host) }
        #expect(throws: ConfigurationFailure.self) {
            try f.controller.requestFocus(in: f.collection, on: 9_999)
        }
        #expect(f.focusedID != 9_999)
        #expect(!f.controller.endNativeActivation())
        // A failed configure must not leave the reentrancy guard latched.
        #expect(try f.controller.requestFocus(in: f.collection, on: 0))
        #expect(f.focusedID == 0 && f.focusedIsVisible)
    }

    @Test func keyboardCallbackRevalidatesTicketAfterDatasetEdit() throws {
        let f = try fixture()
        defer { f.controller.detach(from: f.host) }
        f.controller.requestKeyboardFocus = {
            f.controller.requestKeyboardFocus = nil
            try? f.collection.apply(Array(0..<9_999))
            f.host.renderer.flush()
        }
        #expect(try !f.controller.requestFocus(in: f.collection, on: 9_999))
        #expect(f.focusedID != 9_999)
        #expect(!f.controller.endNativeActivation())
    }
}
#endif
