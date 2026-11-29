import ECSCore
@_spi(Backend) @testable import SpriteBackend
import SpriteKit
import Testing

@MainActor @Suite struct InputFocusGeometryTests {
    private func sprite(_ position: SIMD2<Float> = .zero, size: SIMD2<Float> = [20, 20], target: Bool = true) -> Entity {
        let entity = Entity(components: SpriteComponent(color: .white, size: size))
        entity.position = position
        if target { entity.components.set(InputTargetComponent()) }
        return entity
    }

    private func fixture() -> (World, SpriteRenderer) {
        let world = World()
        return (world, SpriteRenderer(world: world, size: CGSize(width: 400, height: 300)))
    }

    private func close(_ actual: CGRect, _ expected: CGRect) -> Bool {
        zip([actual.minX, actual.minY, actual.width, actual.height],
            [expected.minX, expected.minY, expected.width, expected.height]).allSatisfy { abs($0 - $1) < 0.002 }
    }

    private func validWitness(_ region: InputFocusRegion, renderer: SpriteRenderer) -> Bool {
        guard region.frame.contains(region.activationPoint),
              renderer.viewport(at: region.activationPoint)?.id == region.viewportID,
              let scene = renderer.scenePoint(fromView: region.activationPoint, inViewport: region.viewportID),
              let hit = renderer.inputTarget(at: CGPoint(x: CGFloat(scene.x), y: CGFloat(scene.y)), inViewport: region.viewportID),
              renderer.isPointVisible(scene, throughMasksOf: hit) else { return false }
        var current: Entity? = hit
        while let item = current {
            if item.components[InputTargetComponent.self] != nil { return item === region.entity }
            current = item.parent
        }
        return false
    }

    @Test func explicitOwnerGroupsInheritedChildrenButStopsAtEveryExplicitBoundary() throws {
        let (world, renderer) = fixture()
        let parent = Entity(components: InputTargetComponent())
        let left = sprite([-40, 0], target: false), right = sprite([40, 0], target: false)
        let optedOut = sprite([120, 0], size: [100, 100], target: false)
        optedOut.components.set(InputTargetComponent(isEnabled: false))
        let separate = sprite([0, 70])
        optedOut.addChild(separate)
        for child in [left, right, optedOut] { parent.addChild(child) }
        world.addEntity(parent); renderer.flush()
        let regions = renderer.inputFocusRegions()
        #expect(regions.map(\.entity.id) == [parent.id, separate.id].sorted())
        let grouped = try #require(regions.first { $0.entity === parent })
        #expect(close(grouped.frame, CGRect(x: 150, y: 140, width: 100, height: 20)))
        #expect(regions.allSatisfy { validWitness($0, renderer: renderer) })
    }

    @Test func disabledParentTargetStillAllowsExplicitEnabledDescendant() {
        let (world, renderer) = fixture()
        let parent = sprite(target: false)
        parent.components.set(InputTargetComponent(isEnabled: false))
        let inherited = sprite([40, 0], target: false), own = sprite([-40, 0])
        parent.addChild(inherited); parent.addChild(own); world.addEntity(parent); renderer.flush()
        #expect(renderer.inputFocusRegions().map(\.entity.id) == [own.id])
    }

    @Test func focusOptOutKeepsPointerInputAndDoesNotLeakIntoAncestorFrame() throws {
        let (world, renderer) = fixture()
        let parent = sprite([-80, 0])
        let pointerOnly = sprite([80, 0])
        pointerOnly.components[InputTargetComponent.self]?.isFocusEnabled = false
        let inherited = sprite([30, 0], target: false), own = sprite([0, 80])
        pointerOnly.addChild(inherited); pointerOnly.addChild(own); parent.addChild(pointerOnly)
        world.addEntity(parent); renderer.flush()
        #expect(renderer.inputTarget(at: .zero) === pointerOnly)
        let regions = renderer.inputFocusRegions()
        #expect(regions.map(\.entity.id) == [parent.id, own.id].sorted())
        #expect(close(try #require(regions.first { $0.entity === parent }).frame,
                      CGRect(x: 110, y: 140, width: 20, height: 20)))
    }

    @Test func invisibleInactiveLayerCulledAndNativeHiddenTargetsAreExcluded() throws {
        let (world, renderer) = fixture()
        let entities = (-3...3).map { sprite([Float($0 * 45), 0]) }
        for entity in entities { world.addEntity(entity) }
        entities[0].isEnabled = false
        entities[1].components.set(VisibilityComponent(isVisible: false))
        entities[2].components.set(VisibilityComponent(layers: RenderLayer(rawValue: 2)))
        entities[3].components[SpriteComponent.self]?.opacity = 0
        renderer.viewports = [.init(id: "main", cullingMask: .default)]
        renderer.flush()
        try #require(renderer.node(for: entities[4])).isHidden = true
        try #require(renderer.node(for: entities[5])).alpha = 0
        #expect(renderer.inputFocusRegions().map(\.entity.id) == [entities[6].id])
        try #require(renderer.node(for: entities[6])?.childNode(withName: SpriteRenderer.spriteNodeName)).isHidden = true
        #expect(renderer.inputFocusRegions().isEmpty)
    }

    @Test func nativeAncestorOpacityAndCropContentHidingAreRespected() throws {
        let (world, renderer) = fixture()
        let parent = Entity(components: MaskComponent(shape: .rectangle(size: [100, 100])))
        let child = sprite()
        parent.addChild(child); world.addEntity(parent); renderer.flush()
        let node = try #require(renderer.node(for: parent))
        node.alpha = 0
        #expect(renderer.inputFocusRegions().isEmpty)
        node.alpha = 1
        SpriteRenderer.contentRoot(node).isHidden = true
        #expect(renderer.inputFocusRegions().isEmpty)
    }

    @Test func colliderOffsetOverridesVisualBoundsAndSuppressesImplicitChildren() throws {
        let (world, renderer) = fixture()
        let parent = sprite(size: [300, 200])
        parent.components.set(CollisionComponent(shape: .rectangle(size: [20, 30]), offset: [35, -15]))
        let implicit = sprite([-100, 0], size: [100, 100], target: false)
        let explicit = sprite([-80, 70], target: false)
        explicit.components.set(CollisionComponent(shape: .circle(radius: 8)))
        parent.addChild(implicit); parent.addChild(explicit); world.addEntity(parent); renderer.flush()
        let region = try #require(renderer.inputFocusRegions().first)
        #expect(region.entity === parent)
        #expect(close(region.frame, CGRect(x: 112, y: 72, width: 133, height: 108)))
        #expect(validWitness(region, renderer: renderer))
        explicit.components[CollisionComponent.self]?.isEnabled = false
        renderer.flush()
        #expect(close(try #require(renderer.inputFocusRegions().first).frame,
                      CGRect(x: 225, y: 150, width: 20, height: 30)))
        parent.components[CollisionComponent.self]?.isEnabled = false
        renderer.flush()
        #expect(renderer.inputFocusRegions().isEmpty)
    }

    @Test func explicitChildTargetCannotEscapeAncestorColliderSuppressionWithoutItsOwnCollider() {
        let (world, renderer) = fixture()
        let parent = Entity(components: CollisionComponent(shape: .rectangle(size: [20, 20])))
        let child = sprite([60, 0])
        parent.addChild(child); world.addEntity(parent); renderer.flush()
        #expect(renderer.inputFocusRegions().isEmpty)
        child.components.set(CollisionComponent(shape: .rectangle(size: [10, 10])))
        renderer.flush()
        #expect(renderer.inputFocusRegions().map(\.entity.id) == [child.id])
    }

    @Test func physicsShapeIsSelectedWhenNoExplicitColliderExists() throws {
        let (world, renderer) = fixture()
        let entity = sprite(size: [200, 100])
        entity.components.set(PhysicsBodyComponent(shape: .circle(radius: 12)))
        world.addEntity(entity); renderer.flush()
        #expect(close(try #require(renderer.inputFocusRegions().first).frame,
                      CGRect(x: 188, y: 138, width: 24, height: 24)))
    }

    @Test func rotatedCameraProjectionIsClippedPerViewportAndSortedByIdentityThenViewport() throws {
        let (world, renderer) = fixture()
        let camera = Entity(components: CameraComponent(zoom: 2, smoothing: 0))
        camera.transform.rotation = .pi / 2
        let first = sprite([30, 0], size: [40, 20]), second = sprite([-30, 0])
        world.addEntity(camera); world.addEntity(second); world.addEntity(first)
        renderer.viewports = [
            .init(id: "z-left", camera: camera.id, frame: .init(x: 0, y: 0, width: 0.5, height: 1)),
            .init(id: "a-right", camera: camera.id, frame: .init(x: 0.5, y: 0, width: 0.5, height: 1))
        ]
        renderer.flush()
        let regions = renderer.inputFocusRegions()
        #expect(regions.map { "\($0.entity.id):\($0.viewportID)" } ==
                [first, second].sorted { $0.id < $1.id }.flatMap { ["\($0.id):a-right", "\($0.id):z-left"] })
        #expect(close(try #require(regions.first { $0.entity === first && $0.viewportID == "z-left" }).frame,
                      CGRect(x: 80, y: 170, width: 40, height: 80)))
        #expect(regions.allSatisfy { validWitness($0, renderer: renderer) })
        first.position = [70, 0]; renderer.flush()
        #expect(close(try #require(renderer.inputFocusRegions().first { $0.entity === first && $0.viewportID == "z-left" }).frame,
                      CGRect(x: 80, y: 250, width: 40, height: 50)))
    }

    @Test func overlaysBlockCoveredTargetsIncludingNoninteractivePanesAndCombinedCoverage() throws {
        let (world, renderer) = fixture()
        let entity = sprite(size: [100, 100]); world.addEntity(entity); renderer.flush()
        renderer.viewports = [.init(id: "back"), .init(id: "cover", isInteractive: false)]
        #expect(renderer.inputFocusRegions().isEmpty)
        renderer.viewports = [.init(id: "back"), .init(id: "front")]
        #expect(renderer.inputFocusRegions().map(\.viewportID) == ["front"])
        renderer.viewports = [.init(id: "back"),
            .init(id: "left", frame: .init(x: 0, y: 0, width: 0.5, height: 1), isInteractive: false),
            .init(id: "right", frame: .init(x: 0.5, y: 0, width: 0.5, height: 1), isInteractive: false)]
        #expect(renderer.inputFocusRegions().isEmpty)
        renderer.viewports.removeLast()
        let region = try #require(renderer.inputFocusRegions().first)
        #expect(region.viewportID == "back")
        #expect(region.activationPoint.x >= 200)
        #expect(validWitness(region, renderer: renderer))
    }

    @Test func emptyMasksAndHolesRequireAVisibleWitnessPerContribution() throws {
        let (world, renderer) = fixture()
        let parent = Entity(components: InputTargetComponent())
        let visible = sprite([-70, 0], target: false)
        let blocked = sprite([60, 0], size: [180, 180], target: false)
        blocked.components.set(MaskComponent(.empty))
        parent.addChild(visible); parent.addChild(blocked); world.addEntity(parent); renderer.flush()
        #expect(close(try #require(renderer.inputFocusRegions().first).frame,
                      CGRect(x: 120, y: 140, width: 20, height: 20)))
        parent.components.set(MaskComponent(.empty)); renderer.flush()
        #expect(renderer.inputFocusRegions().isEmpty)
        parent.components[MaskComponent.self]?.isEnabled = false; renderer.flush()
        #expect(renderer.inputFocusRegions().count == 1)
        // Opposite winding makes a hole that rejects the frame's center.
        let hole = ShapeGeometry.path(VectorPath(elements: [
            .move(to: [-50, -50]), .line(to: [50, -50]), .line(to: [50, 50]), .line(to: [-50, 50]), .close,
            .move(to: [-20, -20]), .line(to: [-20, 20]), .line(to: [20, 20]), .line(to: [20, -20]), .close
        ]))
        let ring = sprite(size: [100, 100]); ring.components.set(MaskComponent(shape: hole))
        world.addEntity(ring); renderer.flush()
        let region = try #require(renderer.inputFocusRegions().first { $0.entity === ring })
        #expect(region.activationPoint != CGPoint(x: 200, y: 150))
        #expect(validWitness(region, renderer: renderer))
    }

    @Test func shapeStrokeAndTextUseOwnBoundsWithoutChildAccumulation() throws {
        let (world, renderer) = fixture()
        let shape = Entity(components: ShapeComponent(.circle(radius: 20), fill: .clear, stroke: .white, lineWidth: 10), InputTargetComponent())
        let separate = sprite([150, 0]); shape.addChild(separate)
        let text = Entity(components: TextComponent("Focus", font: .named("Helvetica", size: 20)), InputTargetComponent())
        text.position = [-100, 0]
        world.addEntity(shape); world.addEntity(text); renderer.flush()
        let regions = renderer.inputFocusRegions()
        #expect(close(try #require(regions.first { $0.entity === shape }).frame,
                      CGRect(x: 175, y: 125, width: 50, height: 50)))
        #expect(regions.contains { $0.entity === text })
        #expect(regions.allSatisfy { validWitness($0, renderer: renderer) })
    }

    @Test func queryUsesDisplayedTransformsWithoutFlushingOrMutating() throws {
        let (world, renderer) = fixture()
        let entity = sprite(); world.addEntity(entity); renderer.flush()
        let node = try #require(renderer.node(for: entity))
        node.position = CGPoint(x: 35, y: 15)
        entity.position = [100, 100]
        var updates = 0
        let token = world.subscribe(to: WorldEvents.Update.self) { _ in updates += 1 }
        let camera = renderer.camera, size = renderer.size
        let region = try #require(renderer.inputFocusRegions().first)
        #expect(close(region.frame, CGRect(x: 225, y: 125, width: 20, height: 20)))
        #expect(node.position == CGPoint(x: 35, y: 15))
        #expect(entity.position == [100, 100])
        #expect(renderer.camera === camera && renderer.size == size && updates == 0)
        let constructed = InputFocusRegion(entity: entity, viewportID: "test", frame: region.frame, activationPoint: region.activationPoint)
        #expect(constructed.activationPoint == region.activationPoint)
        token.cancel()
    }

    @Test func fullyCoveredTargetsDoNotBorrowAnotherTargetsWitness() {
        let (world, renderer) = fixture()
        let behind = sprite(), front = sprite()
        world.addEntity(behind); world.addEntity(front); renderer.flush()
        #expect(renderer.inputFocusRegions().map(\.entity.id) == [front.id])
    }

    @Test func maskHoleCanFullyBlockATargetAndNarrowFragmentsFailClosed() {
        let (world, renderer) = fixture()
        let entity = sprite(size: [20, 20])
        let ring = VectorPath(elements: [
            .move(to: [-50, -50]), .line(to: [50, -50]), .line(to: [50, 50]), .line(to: [-50, 50]), .close,
            .move(to: [-20, -20]), .line(to: [-20, 20]), .line(to: [20, 20]), .line(to: [20, -20]), .close
        ])
        entity.components.set(MaskComponent(shape: .path(ring)))
        world.addEntity(entity); renderer.flush()
        #expect(renderer.inputFocusRegions().isEmpty)
        entity.components.set(MaskComponent(shape: .rectangle(size: [0.01, 20]), transform: Transform(translation: [0.25, 0])))
        renderer.flush()
        #expect(renderer.inputTarget(at: CGPoint(x: 0.25, y: 0)) === entity)
        #expect(renderer.inputFocusRegions().isEmpty)
    }

    @Test func tileBoundsContributeOnlyAfterAnInputWitnessExists() throws {
        let (world, renderer) = fixture()
        let map = TileMapComponent(tileSize: [20, 20], tiles: [.init(name: "floor")], legend: [".": 0], rows: ["....."])
        let entity = Entity(components: map, InputTargetComponent())
        world.addEntity(entity); renderer.flush()
        // HitTesting currently has no tile-only fallback: fail closed.
        #expect(renderer.inputFocusRegions().isEmpty)
        entity.components.set(SpriteComponent(color: .white, size: [20, 20]))
        renderer.flush()
        let region = try #require(renderer.inputFocusRegions().first)
        #expect(close(region.frame, CGRect(x: 150, y: 140, width: 100, height: 20)))
        #expect(validWitness(region, renderer: renderer))
    }
}
