import ECSCore
import Foundation
@_spi(Backend) @testable import SpriteBackend
import SpriteKit
import Testing

@MainActor @Suite struct EntityLayoutRenderingTests {
    private func fixture() -> (World, SpriteRenderer) {
        let world = World()
        return (world, SpriteRenderer(world: world, size: CGSize(width: 400, height: 300)))
    }

    private func item(_ position: SIMD2<Float> = .zero, size: SIMD2<Float> = [20, 20]) -> Entity {
        let entity = Entity(components: SpriteComponent(color: .white, size: size),
            InputTargetComponent(), AccessibilityComponent(label: "Item"))
        entity.position = position
        return entity
    }

    private func close(_ actual: CGPoint, _ expected: CGPoint) -> Bool {
        abs(actual.x - expected.x) < 0.002 && abs(actual.y - expected.y) < 0.002
    }

    private func close(_ actual: CGRect, _ expected: CGRect) -> Bool {
        close(actual.origin, expected.origin)
            && abs(actual.width - expected.width) < 0.002 && abs(actual.height - expected.height) < 0.002
    }

    private func scenePosition(_ entity: Entity, renderer: SpriteRenderer) throws -> CGPoint {
        try #require(renderer.node(for: entity)).convert(.zero, to: renderer)
    }

    @Test(arguments: [EntityLayoutComponent.Arrangement.row, .column, .grid(columns: 2)])
    func flushLaysOutExplicitSizesWithoutChangingScaleRotationOrZ(_ arrangement: EntityLayoutComponent.Arrangement) throws {
        let (world, renderer) = fixture()
        let container = Entity(components: EntityLayoutComponent(arrangement: arrangement,
            itemSize: [20, 10], spacing: [4, 6], padding: 2))
        // Deliberately different artwork bounds: layout must use explicit sizes.
        let children = [item(size: [200, 100]), item(size: [100, 300]), item(size: [300, 200])]
        children[1].components.set(EntityLayoutItemComponent(size: [10, 30]))
        children[2].components.set(EntityLayoutItemComponent(size: [30, 20]))
        for (index, child) in children.enumerated() {
            child.transform = Transform(translation: [100, 200], rotation: Float(index + 1) * 0.2,
                scale: [Float(index + 2), 0.5], zPosition: Float(index + 3))
            container.addChild(child)
        }
        world.addEntity(container)
        world.isPaused = true
        renderer.flush()
        let expected: [SIMD2<Float>]
        switch arrangement {
        case .row: expected = [[-24, 10], [-5, 0], [19, 5]]
        case .column: expected = [[-5, 31], [-10, 5], [0, -26]]
        case .grid: expected = [[-12, 23], [17, 13], [-7, -18]]
        }
        for (index, child) in children.enumerated() {
            let native = try #require(renderer.node(for: child))
            #expect(child.position == expected[index])
            #expect(close(native.position, CGPoint(x: CGFloat(expected[index].x), y: CGFloat(expected[index].y))))
            #expect(child.transform.scale == [Float(index + 2), 0.5])
            #expect(child.transform.rotation == Float(index + 1) * 0.2)
            #expect(child.transform.zPosition == Float(index + 3))
            #expect(abs(native.zRotation - CGFloat(child.transform.rotation)) < 0.00001)
            #expect(native.xScale == CGFloat(index + 2) && native.yScale == 0.5)
            #expect(native.zPosition == CGFloat(index + 3))
        }
    }

    @Test func excludedAndDisabledChildrenDoNotReserveSlotsAndReactivationRefreshesLayout() {
        let (world, renderer) = fixture()
        let container = Entity(components: EntityLayoutComponent(arrangement: .row, itemSize: [10, 20], spacing: [2, 0]))
        let first = item(), excluded = item([90, 80]), disabled = item([70, 60]), last = item()
        excluded.components.set(EntityLayoutItemComponent(size: [500, 500], isExcluded: true))
        disabled.isEnabled = false
        for child in [first, excluded, disabled, last] { container.addChild(child) }
        world.addEntity(container)
        renderer.flush()
        #expect(first.position == [-6, 0] && last.position == [6, 0])
        #expect(excluded.position == [90, 80] && disabled.position == [70, 60])
        disabled.isEnabled = true
        renderer.flush()
        #expect(first.position == [-12, 0] && disabled.position == [0, 0] && last.position == [12, 0])
        container.components[EntityLayoutComponent.self]?.isEnabled = false
        first.position = [123, 45]
        renderer.flush()
        #expect(first.position == [123, 45])
    }

    @Test func flushRefreshesAfterResizeReorderAndRemovalWithoutSimulation() throws {
        let (world, renderer) = fixture()
        let container = Entity(components: EntityLayoutComponent(arrangement: .row, itemSize: [20, 20], spacing: [4, 0]))
        let a = item(), b = item(), c = item()
        for child in [a, b, c] { container.addChild(child) }
        world.addEntity(container)
        renderer.flush()
        #expect([a.position, b.position, c.position] == [[-24, 0], [0, 0], [24, 0]])
        b.components.set(EntityLayoutItemComponent(size: [40, 20]))
        renderer.flush()
        #expect([a.position, b.position, c.position] == [[-34, 0], [0, 0], [34, 0]])
        a.removeFromParent()
        container.addChild(a)
        renderer.flush()
        #expect(container.children.map(\.id) == [b.id, c.id, a.id])
        #expect([b.position, c.position, a.position] == [[-24, 0], [10, 0], [34, 0]])
        c.removeFromParent()
        renderer.flush()
        #expect(b.position == [-12, 0] && a.position == [22, 0])
        renderer.flush()
        #expect(close(try scenePosition(a, renderer: renderer), CGPoint(x: 22, y: 0)))
    }

    @Test func scrollingMovesChildPresentationWhileOwnArtworkAndModelPoseStayFixed() throws {
        let (world, renderer) = fixture()
        let container = Entity(components: SpriteComponent(color: .white, size: [140, 100]),
            ScrollContainerComponent(size: [100, 60], contentSize: [200, 180], axes: .both, offset: [30, 40]))
        let child = item([15, 25])
        container.addChild(child)
        world.addEntity(container)
        renderer.flush()
        let node = try #require(renderer.node(for: container))
        let artwork = try #require(SpriteRenderer.contentRoot(node).childNode(withName: SpriteRenderer.spriteNodeName))
        let childNode = try #require(renderer.node(for: child))
        let model = child.transform
        let artworkBefore = artwork.convert(.zero, to: renderer)
        #expect(close(try scenePosition(child, renderer: renderer), CGPoint(x: 35, y: 5)))
        #expect(renderer.scroll(container, by: [10, 15]))
        #expect(close(try scenePosition(child, renderer: renderer), CGPoint(x: 25, y: 20)))
        #expect(child.transform == model && childNode.position == CGPoint(x: 15, y: 25))
        #expect(artwork.convert(.zero, to: renderer) == artworkBefore)
        // Only the children are clipped; the owner's background extends farther.
        #expect(renderer.entities(at: CGPoint(x: 65, y: 0)).contains { $0 === container })
        #expect(container.components[ScrollContainerComponent.self]?.offset == [40, 55])
    }

    @Test func inferredOverflowReclampsStoredOffsetAfterDisableResizeAndRemoval() {
        let (world, renderer) = fixture()
        let container = Entity(components:
            EntityLayoutComponent(itemSize: [20, 40], spacing: [0, 10]),
            ScrollContainerComponent(size: [40, 60], offset: [999, 999]))
        let a = item(), b = item(), c = item()
        for child in [a, b, c] { container.addChild(child) }
        world.addEntity(container)
        renderer.flush()
        #expect(container.components[ScrollContainerComponent.self]?.offset == [0, 80])
        #expect(!renderer.scroll(container, by: [99, 99]))
        c.isEnabled = false
        renderer.flush()
        #expect(container.components[ScrollContainerComponent.self]?.offset == [0, 30])
        container.components[ScrollContainerComponent.self]?.size = [40, 80]
        renderer.flush()
        #expect(container.components[ScrollContainerComponent.self]?.offset == [0, 10])
        b.removeFromParent()
        renderer.flush()
        #expect(container.components[ScrollContainerComponent.self]?.offset == .zero)
        #expect(!renderer.scroll(container, by: [0, 1]))
    }

    @Test(arguments: [true, false], [true, false])
    func maskAndScrollSurviveEitherAdditionAndRemovalOrder(maskFirst: Bool, removeScrollFirst: Bool) throws {
        let (world, renderer) = fixture()
        let container = Entity(components: SpriteComponent(color: .white, size: [6, 6]))
        let child = item(size: [60, 60])
        child.components.set(CollisionComponent(shape: .rectangle(size: [60, 60])))
        child.components.set(PhysicsBodyComponent(shape: .circle(radius: 3), isDynamic: false))
        container.addChild(child)
        world.addEntity(container)
        renderer.flush()
        let node = try #require(renderer.node(for: container))
        let childNode = try #require(renderer.node(for: child))
        let body = try #require(childNode.physicsBody)
        let artwork = try #require(node.childNode(withName: SpriteRenderer.spriteNodeName))
        childNode.run(.wait(forDuration: 100), withKey: "layout-test-sentinel")
        let mask = MaskComponent(shape: .rectangle(size: [10, 80]))
        let scroll = ScrollContainerComponent(size: [40, 40], contentSize: [40, 80], offset: [0, 20])
        if maskFirst { container.components.set(mask) } else { container.components.set(scroll) }
        renderer.flush()
        if maskFirst { container.components.set(scroll) } else { container.components.set(mask) }
        renderer.flush()
        // New children must enter the same clipped subtree as existing children.
        let lateChild = item([0, 15], size: [2, 2])
        container.addChild(lateChild)
        renderer.flush()
        #expect(renderer.inputTarget(at: .zero) === child)
        #expect(renderer.inputTarget(at: CGPoint(x: 15, y: 0)) == nil)
        #expect(renderer.inputTarget(at: CGPoint(x: 25, y: 0)) == nil)
        #expect(renderer.inputTarget(at: CGPoint(x: 0, y: 15)) === lateChild)
        if removeScrollFirst {
            container.components.remove(ScrollContainerComponent.self)
            renderer.flush()
            #expect(renderer.inputTarget(at: CGPoint(x: 15, y: 0)) == nil)
            #expect(childNode.parent === SpriteRenderer.contentRoot(node))
            container.components.remove(MaskComponent.self)
        } else {
            container.components.remove(MaskComponent.self)
            renderer.flush()
            #expect(renderer.inputTarget(at: CGPoint(x: 15, y: 0)) === child)
            #expect(renderer.inputTarget(at: CGPoint(x: 25, y: 0)) == nil)
            container.components.remove(ScrollContainerComponent.self)
        }
        renderer.flush()
        #expect(renderer.inputTarget(at: CGPoint(x: 25, y: 0)) === child)
        #expect(renderer.node(for: container) === node && renderer.node(for: child) === childNode)
        #expect(childNode.physicsBody === body && childNode.action(forKey: "layout-test-sentinel") != nil)
        #expect(childNode.parent === node && artwork.parent === node)
        #expect(renderer.node(for: lateChild)?.parent === node)
        #expect(container.children.map(\.id) == [child.id, lateChild.id])
    }

    @Test func disablingScrollRestoresHierarchyWhileMaskStillClipsAndReenablingRestoresOffset() throws {
        let (world, renderer) = fixture()
        let container = Entity(components:
            ScrollContainerComponent(size: [40, 40], contentSize: [40, 100], offset: [0, 30]),
            MaskComponent(shape: .rectangle(size: [80, 10])))
        let child = item(size: [80, 80])
        container.addChild(child)
        world.addEntity(container)
        renderer.flush()
        let parentNode = try #require(renderer.node(for: container))
        let childNode = try #require(renderer.node(for: child))
        container.components[ScrollContainerComponent.self]?.isEnabled = false
        renderer.flush()
        #expect(childNode.parent === SpriteRenderer.contentRoot(parentNode))
        #expect(renderer.inputTarget(at: CGPoint(x: 30, y: 0)) === child)
        #expect(renderer.inputTarget(at: CGPoint(x: 0, y: 15)) == nil)
        #expect(!renderer.scroll(container, by: [0, 1]))
        container.components[ScrollContainerComponent.self]?.isEnabled = true
        renderer.flush()
        #expect(renderer.node(for: child) === childNode)
        #expect(renderer.inputTarget(at: CGPoint(x: 30, y: 0)) == nil)
        #expect(renderer.inputTarget(at: .zero) === child)
        #expect(container.components[ScrollContainerComponent.self]?.offset == [0, 30])
        container.components.remove(MaskComponent.self)
        renderer.flush()
        #expect(renderer.inputTarget(at: CGPoint(x: 0, y: 15)) === child)
        #expect(renderer.inputTarget(at: CGPoint(x: 30, y: 0)) == nil)
    }

    @Test func clippedColliderRejectsPointerInputButModelPhysicsQueriesStillFindIt() {
        let (world, renderer) = fixture()
        let container = Entity(components: ScrollContainerComponent(size: [40, 40]))
        let child = Entity(components: CollisionComponent(shape: .circle(radius: 20)), InputTargetComponent())
        child.position = [30, 0]
        container.addChild(child)
        world.addEntity(container)
        renderer.flush()
        #expect(renderer.inputTarget(at: CGPoint(x: 15, y: 0)) === child)
        #expect(renderer.entities(at: CGPoint(x: 30, y: 0)).isEmpty)
        #expect(renderer.inputTarget(at: CGPoint(x: 30, y: 0)) == nil)
        #expect(world.raycast(from: [0, 0], to: [60, 0]).first?.entity === child)
        #expect(world.overlaps(shape: .circle(radius: 2), transform: .init(tx: 30)).first?.entity === child)
        container.components[ScrollContainerComponent.self]?.isEnabled = false
        renderer.flush()
        #expect(renderer.inputTarget(at: CGPoint(x: 30, y: 0)) === child)
        #expect(child.position == [30, 0])
        #expect(world.raycast(from: [0, 0], to: [60, 0]).first?.entity === child)
    }

    @Test func focusAndAccessibilityUseClippedFragmentsWhileNavigationCanRevealOffscreenContent() throws {
        let (world, renderer) = fixture()
        let container = Entity(components: ScrollContainerComponent(size: [100, 60], contentSize: [100, 180]))
        let partial = item([0, 40], size: [40, 40]), hidden = item([0, -40], size: [40, 40])
        container.addChild(partial)
        container.addChild(hidden)
        world.addEntity(container)
        renderer.flush()
        let fragment = CGRect(x: 180, y: 150, width: 40, height: 30)
        let focus = try #require(renderer.inputFocusRegions().first { $0.entity === partial })
        let semantic = try #require(renderer.accessibilityRegions().first { $0.entity === partial })
        #expect(close(focus.frame, fragment) && close(semantic.frame, fragment))
        #expect(focus.frame.contains(focus.activationPoint) && semantic.frame.contains(semantic.activationPoint))
        #expect(!renderer.inputFocusRegions().contains { $0.entity === hidden })
        #expect(!renderer.accessibilityRegions().contains { $0.entity === hidden })
        #expect(renderer.navigationFocusRegions().contains { $0.entity === hidden })
        let model = hidden.transform
        #expect(renderer.revealForFocus(hidden, inViewport: "main"))
        #expect(container.components[ScrollContainerComponent.self]?.offset == [0, 90])
        let revealed = try #require(renderer.inputFocusRegions().first { $0.entity === hidden })
        #expect(close(revealed.frame, CGRect(x: 180, y: 140, width: 40, height: 40)))
        let scene = try #require(renderer.scenePoint(fromView: revealed.activationPoint, inViewport: "main"))
        #expect(renderer.inputTarget(at: CGPoint(x: CGFloat(scene.x), y: CGFloat(scene.y))) === hidden)
        #expect(hidden.transform == model)
        #expect(renderer.accessibilityRegions().contains { $0.entity === hidden })
        #expect(renderer.revealForFocus(hidden, inViewport: "main"))
        #expect(container.components[ScrollContainerComponent.self]?.offset == [0, 90])
        hidden.components.set(MaskComponent(.empty))
        renderer.flush()
        #expect(!renderer.navigationFocusRegions().contains { $0.entity === hidden })
        #expect(!renderer.revealForFocus(hidden, inViewport: "main"))
    }

    @Test func nestedViewportsIntersectForHitsAndSemanticFramesAndStillRespectMasks() throws {
        let (world, renderer) = fixture()
        let outer = Entity(components: ScrollContainerComponent(size: [100, 80]))
        let inner = Entity(components: ScrollContainerComponent(size: [80, 60]))
        inner.position = [30, 10]
        let child = item(size: [80, 80])
        inner.addChild(child)
        outer.addChild(inner)
        world.addEntity(outer)
        renderer.flush()
        #expect(renderer.inputTarget(at: CGPoint(x: -5, y: 0)) === child)
        #expect(renderer.inputTarget(at: CGPoint(x: 60, y: 0)) == nil) // Inner only.
        #expect(renderer.inputTarget(at: CGPoint(x: 0, y: -25)) == nil) // Outer only.
        let intersection = CGRect(x: 190, y: 110, width: 60, height: 60)
        #expect(close(try #require(renderer.inputFocusRegions().first).frame, intersection))
        #expect(close(try #require(renderer.accessibilityRegions().first).frame, intersection))
        outer.components.set(MaskComponent(shape: .rectangle(size: [20, 200]),
            transform: Transform(translation: [20, 0])))
        renderer.flush()
        #expect(renderer.inputTarget(at: CGPoint(x: 20, y: 0)) === child)
        #expect(renderer.inputTarget(at: CGPoint(x: -5, y: 0)) == nil)
        #expect(renderer.inputTarget(at: CGPoint(x: 60, y: 0)) == nil)
        inner.components.set(MaskComponent(.empty))
        renderer.flush()
        #expect(renderer.inputFocusRegions().isEmpty && renderer.accessibilityRegions().isEmpty)
        #expect(renderer.navigationFocusRegions().isEmpty)
        inner.components.remove(MaskComponent.self)
        outer.components.remove(MaskComponent.self)
        renderer.flush()
        #expect(close(try #require(renderer.inputFocusRegions().first).frame, intersection))
    }

    @Test func nestedRevealAdjustsBothAncestorsWithoutChangingModelPositions() throws {
        let (world, renderer) = fixture()
        let outer = Entity(components: ScrollContainerComponent(size: [100, 80], contentSize: [100, 240]))
        let inner = Entity(components: ScrollContainerComponent(size: [80, 60], contentSize: [80, 180]))
        inner.position = [0, -20]
        let child = item([0, -40])
        inner.addChild(child)
        outer.addChild(inner)
        world.addEntity(outer)
        renderer.flush()
        #expect(renderer.inputFocusRegions().isEmpty)
        #expect(renderer.navigationFocusRegions().contains { $0.entity === child })
        #expect(renderer.revealForFocus(child, inViewport: "main"))
        #expect(inner.components[ScrollContainerComponent.self]?.offset == [0, 80])
        #expect(outer.components[ScrollContainerComponent.self]?.offset == [0, 90])
        #expect(inner.position == [0, -20] && child.position == [0, -40])
        #expect(close(try #require(renderer.inputFocusRegions().first).frame,
            CGRect(x: 190, y: 170, width: 20, height: 20)))
        #expect(renderer.revealForFocus(child, inViewport: "main"))
        #expect(inner.components[ScrollContainerComponent.self]?.offset == [0, 80])
        #expect(outer.components[ScrollContainerComponent.self]?.offset == [0, 90])
    }

    @Test func emptyScrollPickingPrefersNestedHierarchyOverCreationIDAndRequiresOverflow() throws {
        let (world, renderer) = fixture()
        // Inner is deliberately older: ID order must not select the outer viewport.
        let inner = Entity(components: ScrollContainerComponent(size: [60, 40], contentSize: [60, 100]))
        let outer = Entity(components: ScrollContainerComponent(size: [100, 80], contentSize: [100, 160]))
        inner.position = [0, 40]
        outer.addChild(inner)
        world.addEntity(outer)
        renderer.flush()
        let point = CGPoint(x: 200, y: 150)
        #expect(renderer.scrollContainer(atView: point) === inner)
        inner.components[ScrollContainerComponent.self]?.contentSize = [60, 40]
        renderer.flush()
        #expect(renderer.scrollContainer(atView: point) === outer)
        outer.components[ScrollContainerComponent.self]?.contentSize = [100, 80]
        renderer.flush()
        #expect(renderer.scrollContainer(atView: point) == nil)
    }

    @Test func finiteOffsetAdditionSaturatesAtOverflowInsteadOfWrappingToZero() {
        let (world, renderer) = fixture()
        let huge = Float.greatestFiniteMagnitude
        let container = Entity(components: ScrollContainerComponent(size: [10, 10],
            contentSize: [huge, huge], axes: .both, offset: [huge / 2, huge / 2]))
        world.addEntity(container)
        renderer.flush()
        #expect(renderer.scroll(container, by: [huge, huge]))
        #expect(container.components[ScrollContainerComponent.self]?.offset == [huge, huge])
        #expect(!renderer.scroll(container, by: [huge, huge]))
        #expect(container.components[ScrollContainerComponent.self]?.offset == [huge, huge])
    }

    @Test func outOfRangeLayoutAnchorDoesNotPoisonScrollPresentation() throws {
        let (world, renderer) = fixture()
        let container = Entity(components:
            EntityLayoutComponent(anchorPoint: [Float.greatestFiniteMagnitude, -Float.greatestFiniteMagnitude]),
            ScrollContainerComponent(size: [40, 40], contentSize: [80, 100], axes: .both, offset: [10, 20]))
        let child = item([2, 3])
        container.addChild(child)
        world.addEntity(container)
        renderer.flush()
        #expect(child.position == [2, 3]) // Invalid layout must leave the authored pose alone.
        #expect(close(try scenePosition(child, renderer: renderer), CGPoint(x: 12, y: -7)))
    }

    @Test func nestedLayoutsKeepLocalPlacementsAndComposeScrollPresentation() throws {
        let (world, renderer) = fixture()
        let outer = Entity(components:
            EntityLayoutComponent(arrangement: .row, itemSize: [80, 60], spacing: [20, 0]),
            ScrollContainerComponent(size: [80, 60], axes: .horizontal, offset: [20, 0]))
        let inner = Entity(components:
            EntityLayoutComponent(itemSize: [20, 10], spacing: [0, 4]),
            ScrollContainerComponent(size: [40, 20], contentSize: [40, 60], offset: [0, 15]))
        let sibling = Entity()
        let a = item(), b = item()
        inner.addChild(a)
        inner.addChild(b)
        outer.addChild(inner)
        outer.addChild(sibling)
        world.addEntity(outer)
        renderer.flush()
        #expect(inner.position == [-50, 0] && sibling.position == [50, 0])
        #expect(a.position == [0, 7] && b.position == [0, -7])
        #expect(close(try scenePosition(a, renderer: renderer), CGPoint(x: -20, y: 2)))
        #expect(close(try scenePosition(b, renderer: renderer), CGPoint(x: -20, y: -12)))
        #expect(renderer.scroll(outer, by: [10, 0]))
        #expect(renderer.scroll(inner, by: [0, 5]))
        #expect(close(try scenePosition(a, renderer: renderer), CGPoint(x: -30, y: 7)))
        #expect(inner.position == [-50, 0] && a.position == [0, 7] && b.position == [0, -7])
    }

    @Test func viewGestureConvertsThroughSelectedCameraAndTransformedContainer() throws {
        let (world, renderer) = fixture()
        let camera = Entity(components: CameraComponent(zoom: 2, smoothing: 0))
        camera.transform = Transform(translation: [20, 30], rotation: .pi / 2)
        let parent = Entity()
        parent.transform = Transform(translation: [20, 30], rotation: .pi / 6, scale: [1.5, 0.75])
        let container = Entity(components: ScrollContainerComponent(size: [60, 40],
            contentSize: [300, 240], axes: .both, offset: [40, 50]))
        container.transform = Transform(rotation: -.pi / 4, scale: [2, 0.5])
        parent.addChild(container)
        world.addEntity(parent)
        world.addEntity(camera)
        renderer.viewports = [
            .init(id: "left", frame: .init(x: 0, y: 0, width: 0.5, height: 1)),
            .init(id: "right", camera: camera.id, frame: .init(x: 0.5, y: 0, width: 0.5, height: 1))
        ]
        renderer.flush()
        let node = try #require(renderer.node(for: container))
        // Project a known local movement forward; the gesture API must recover
        // that movement, including local y-up versus positive downward scrolling.
        let startScene = node.convert(.zero, to: renderer)
        let endScene = node.convert(CGPoint(x: 12, y: -18), to: renderer)
        let start = try #require(renderer.viewPoint(from: [Float(startScene.x), Float(startScene.y)], inViewport: "right"))
        let end = try #require(renderer.viewPoint(from: [Float(endScene.x), Float(endScene.y)], inViewport: "right"))
        #expect(renderer.viewport(at: start)?.id == "right")
        #expect(renderer.scrollContainer(atView: start) === container)
        #expect(renderer.scroll(container, byViewDelta: [Float(end.x - start.x), Float(end.y - start.y)], atView: start))
        let offset = try #require(container.components[ScrollContainerComponent.self]?.offset)
        #expect(abs(offset.x - 52) < 0.002 && abs(offset.y - 68) < 0.002)
        let outsideScene = node.convert(CGPoint(x: 40, y: 0), to: renderer)
        let outside = try #require(renderer.viewPoint(from: [Float(outsideScene.x), Float(outsideScene.y)], inViewport: "right"))
        #expect(renderer.scrollContainer(atView: outside) == nil)
    }

    @Test func snapshotAndCloneRetainLayoutItemMetadataAndIndependentScrollOffsets() throws {
        let (world, renderer) = fixture()
        let layout = EntityLayoutComponent(itemSize: [20, 40], spacing: [0, 10])
        let source = Entity(components: layout, ScrollContainerComponent(size: [40, 60], offset: [0, 35]))
        let children = [item(), item(), item()]
        children[1].components.set(EntityLayoutItemComponent(size: [30, 40]))
        for child in children { source.addChild(child) }
        let excluded = item([12, 13])
        excluded.components.set(EntityLayoutItemComponent(size: [500, 500], isExcluded: true))
        source.addChild(excluded)
        source.position = [-100, 0]
        world.addEntity(source)
        renderer.flush()
        let encoded = try JSONEncoder().encode(source.snapshot())
        let restored = try JSONDecoder().decode(EntitySnapshot.self, from: encoded).makeEntity()
        let cloned = source.clone()
        restored.position = .zero
        cloned.position = [100, 0]
        world.addEntity(restored)
        world.addEntity(cloned)
        renderer.flush()
        for copy in [restored, cloned] {
            #expect(copy.id != source.id && copy.children.count == 4)
            #expect(copy.components[EntityLayoutComponent.self] == layout)
            #expect(copy.components[ScrollContainerComponent.self]?.offset == [0, 35])
            #expect(copy.children.map(\.position) == source.children.map(\.position))
            for (originalChild, copiedChild) in zip(source.children, copy.children) {
                #expect(originalChild.id != copiedChild.id)
                #expect(copiedChild.components[EntityLayoutItemComponent.self] == originalChild.components[EntityLayoutItemComponent.self])
            }
            let native = try #require(renderer.node(for: copy.children[0]))
            let owner = try #require(renderer.node(for: copy))
            // Content is 140 high; offset 35 leaves a -5 presentation shift.
            #expect(close(native.convert(.zero, to: owner), CGPoint(x: -10, y: 45)))
        }
        #expect(renderer.scroll(cloned, by: [0, 10]))
        #expect(cloned.components[ScrollContainerComponent.self]?.offset == [0, 45])
        #expect(source.components[ScrollContainerComponent.self]?.offset == [0, 35])
        #expect(restored.components[ScrollContainerComponent.self]?.offset == [0, 35])
    }
}
