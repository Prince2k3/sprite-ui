import ECSCore
@_spi(Backend) @testable import SpriteBackend
import SpriteKit
import Testing

@MainActor @Suite struct AccessibilityGeometryTests {
    private func fixture() -> (World, SpriteRenderer) {
        let world = World()
        return (world, SpriteRenderer(world: world, size: CGSize(width: 400, height: 300)))
    }

    private func sprite(_ position: SIMD2<Float> = .zero, size: SIMD2<Float> = [20, 20]) -> Entity {
        let entity = Entity(components: SpriteComponent(color: .white, size: size))
        entity.position = position
        return entity
    }

    private func close(_ actual: CGRect, _ expected: CGRect) -> Bool {
        zip([actual.minX, actual.minY, actual.width, actual.height],
            [expected.minX, expected.minY, expected.width, expected.height]).allSatisfy { abs($0 - $1) < 0.002 }
    }

    private func validWitness(_ region: EntityAccessibilityRegion, renderer: SpriteRenderer,
                              artwork: Entity? = nil) -> Bool {
        guard region.frame.contains(region.activationPoint),
              let viewport = renderer.viewportRect(id: region.viewportID),
              viewport.contains(region.activationPoint),
              renderer.viewport(at: region.activationPoint)?.id == region.viewportID,
              let scene = renderer.scenePoint(fromView: region.activationPoint, inViewport: region.viewportID)
        else { return false }
        return renderer.isPointVisible(scene, throughMasksOf: artwork ?? region.entity)
    }

    @Test func semanticsUseArtworkWithoutAnInputTargetOrCollider() throws {
        let (world, renderer) = fixture()
        let entity = sprite([30, 20], size: [40, 60])
        let semantics = AccessibilityComponent(label: "Launch", hint: "Starts the game", role: .button)
        entity.components.set(semantics)
        world.addEntity(entity); renderer.flush()
        let regions = renderer.accessibilityRegions()
        #expect(regions.count == 1)
        let region = try #require(regions.first)
        #expect(region.entity === entity && region.viewportID == "main")
        #expect(region.component == semantics)
        #expect(close(region.frame, CGRect(x: 210, y: 100, width: 40, height: 60)))
        #expect(validWitness(region, renderer: renderer))
        #expect(entity.components[InputTargetComponent.self] == nil)
        #expect(entity.components[CollisionComponent.self] == nil)
        #expect(renderer.inputFocusRegions().isEmpty)

        // Artwork owns the frame; a collider supplies fallback geometry when artwork is absent.
        entity.components.set(CollisionComponent(shape: .rectangle(size: [300, 200])))
        renderer.flush()
        #expect(close(try #require(renderer.accessibilityRegions().first).frame, region.frame))
        entity.components.remove(SpriteComponent.self); renderer.flush()
        let fallback = try #require(renderer.accessibilityRegions().first)
        #expect(fallback.entity === entity)
        #expect(close(fallback.frame, CGRect(x: 80, y: 30, width: 300, height: 200)))
        #expect(validWitness(fallback, renderer: renderer))
        entity.components.remove(CollisionComponent.self); renderer.flush()
        #expect(renderer.accessibilityRegions().isEmpty)
    }

    @Test func colliderOnlySemanticsMatchNativeFocusGeometryWithoutRequiringAnInputTarget() throws {
        let (world, renderer) = fixture()
        let entity = Entity(components:
            CollisionComponent(shape: .rectangle(size: [20, 30]), offset: [35, -15]),
            AccessibilityComponent(label: "Play", role: .button))
        world.addEntity(entity); renderer.flush()
        let semantic = try #require(renderer.accessibilityRegions().first)
        #expect(semantic.entity === entity)
        #expect(semantic.component.role == .button)
        #expect(close(semantic.frame, CGRect(x: 225, y: 150, width: 20, height: 30)))
        #expect(validWitness(semantic, renderer: renderer))
        #expect(entity.components[InputTargetComponent.self] == nil)
        #expect(renderer.inputFocusRegions().isEmpty)

        entity.components.set(InputTargetComponent()); renderer.flush()
        let native = try #require(renderer.inputFocusRegions().first)
        #expect(native.entity === semantic.entity && native.viewportID == semantic.viewportID)
        #expect(close(native.frame, semantic.frame))
        #expect(native.activationPoint == semantic.activationPoint)
        entity.components[CollisionComponent.self]?.isEnabled = false; renderer.flush()
        #expect(renderer.accessibilityRegions().isEmpty)
        #expect(renderer.inputFocusRegions().isEmpty)
    }

    @Test func aColliderCannotRestoreSemanticsOfTransparentArtwork() {
        let (world, renderer) = fixture()
        let entity = sprite()
        entity.components.set(AccessibilityComponent(label: "Hidden artwork", role: .button))
        entity.components.set(CollisionComponent(shape: .rectangle(size: [60, 60])))
        world.addEntity(entity); renderer.flush()
        #expect(renderer.accessibilityRegions().count == 1)
        entity.components[SpriteComponent.self]?.opacity = 0
        renderer.flush()
        #expect(renderer.accessibilityRegions().isEmpty)
        // A deliberately collider-only semantic control still has geometry.
        entity.components.remove(SpriteComponent.self); renderer.flush()
        #expect(renderer.accessibilityRegions().count == 1)
    }

    @Test func groupsUnionInheritedArtworkAndStopAtNestedSemanticsEvenWhenDisabled() throws {
        let (world, renderer) = fixture()
        let group = Entity(components: AccessibilityComponent(label: "Group"))
        let left = sprite([-40, 0]), right = sprite([40, 0])
        let nested = sprite([120, 0], size: [40, 40])
        nested.components.set(AccessibilityComponent(label: "Nested", role: .button, isEnabled: false))
        let nestedArtwork = sprite([0, 50])
        nested.addChild(nestedArtwork)
        group.addChild(left); group.addChild(right); group.addChild(nested)
        world.addEntity(group); renderer.flush()
        let regions = renderer.accessibilityRegions()
        #expect(Set(regions.map(\.entity.id)) == Set([group.id, nested.id]))
        let parentRegion = try #require(regions.first { $0.entity === group })
        let childRegion = try #require(regions.first { $0.entity === nested })
        #expect(close(parentRegion.frame, CGRect(x: 150, y: 140, width: 100, height: 20)))
        #expect(close(childRegion.frame, CGRect(x: 300, y: 90, width: 40, height: 80)))
        #expect(!childRegion.component.isEnabled)
        #expect(validWitness(parentRegion, renderer: renderer))
        #expect(validWitness(childRegion, renderer: renderer))
    }

    @Test func hiddenSemanticsPruneTheirEntireSubtreeWithoutHidingSiblings() throws {
        let (world, renderer) = fixture()
        let group = Entity(components: AccessibilityComponent(label: "Group"))
        let ownArtwork = sprite([-60, 0])
        let nested = sprite([60, 0])
        nested.components.set(AccessibilityComponent(label: "Hidden", isHidden: true))
        let descendant = sprite([0, 60])
        descendant.components.set(AccessibilityComponent(label: "Descendant"))
        nested.addChild(descendant); group.addChild(ownArtwork); group.addChild(nested)
        world.addEntity(group); renderer.flush()
        #expect(renderer.accessibilityRegions().map(\.entity.id) == [group.id])
        #expect(close(try #require(renderer.accessibilityRegions().first).frame,
                      CGRect(x: 130, y: 140, width: 20, height: 20)))
        nested.components[AccessibilityComponent.self]?.isHidden = false; renderer.flush()
        #expect(renderer.accessibilityRegions().count == 3)
        group.components[AccessibilityComponent.self]?.isHidden = true; renderer.flush()
        #expect(renderer.accessibilityRegions().isEmpty)
        // An explicitly visible nested item cannot escape a hidden semantic ancestor.
        descendant.components[AccessibilityComponent.self]?.isHidden = false
        #expect(renderer.accessibilityRegions().isEmpty)
    }

    @Test func rotatedZoomedCameraProjectsAndClipsFramesSeparatelyForEachViewport() throws {
        let (world, renderer) = fixture()
        let camera = Entity(components: CameraComponent(zoom: 2, smoothing: 0))
        camera.transform.rotation = .pi / 2
        let entity = sprite([30, 0], size: [40, 20])
        entity.components.set(AccessibilityComponent(label: "Marker"))
        world.addEntity(camera); world.addEntity(entity)
        renderer.viewports = [
            .init(id: "left", camera: camera.id, frame: .init(x: 0, y: 0, width: 0.5, height: 1)),
            .init(id: "right", camera: camera.id, frame: .init(x: 0.5, y: 0, width: 0.5, height: 1))
        ]
        renderer.flush()
        let regions = renderer.accessibilityRegions()
        #expect(regions.map(\.viewportID) == ["left", "right"])
        #expect(close(try #require(regions.first { $0.viewportID == "left" }).frame,
                      CGRect(x: 80, y: 170, width: 40, height: 80)))
        #expect(close(try #require(regions.first { $0.viewportID == "right" }).frame,
                      CGRect(x: 280, y: 170, width: 40, height: 80)))
        #expect(regions.allSatisfy { validWitness($0, renderer: renderer) })
        entity.position = [70, 0]; renderer.flush()
        let clipped = renderer.accessibilityRegions()
        #expect(clipped.count == 2)
        #expect(close(try #require(clipped.first { $0.viewportID == "left" }).frame,
                      CGRect(x: 80, y: 250, width: 40, height: 50)))
        #expect(close(try #require(clipped.first { $0.viewportID == "right" }).frame,
                      CGRect(x: 280, y: 250, width: 40, height: 50)))
        #expect(clipped.allSatisfy { validWitness($0, renderer: renderer) })
        entity.position = [200, 0]; renderer.flush()
        #expect(renderer.accessibilityRegions().isEmpty)
    }

    @Test func projectedInheritedMasksRequireAWitnessEvenWhenTheFrameCenterIsClippedOut() throws {
        let (world, renderer) = fixture()
        let camera = Entity(components: CameraComponent(zoom: 2, smoothing: 0))
        camera.transform.rotation = .pi / 2
        let parent = Entity(components: MaskComponent(shape: .rectangle(size: [20, 80]),
                                                      transform: Transform(translation: [30, 0])))
        let entity = sprite(size: [100, 100])
        entity.components.set(AccessibilityComponent(label: "Masked artwork"))
        parent.addChild(entity); world.addEntity(camera); world.addEntity(parent); renderer.flush()
        let region = try #require(renderer.accessibilityRegions().first)
        #expect(close(region.frame, CGRect(x: 100, y: 50, width: 200, height: 200)))
        #expect(region.activationPoint != CGPoint(x: region.frame.midX, y: region.frame.midY))
        #expect(!renderer.isPointVisible(.zero, throughMasksOf: entity))
        #expect(validWitness(region, renderer: renderer))
        let witness = try #require(renderer.scenePoint(fromView: region.activationPoint, inViewport: region.viewportID))
        #expect(witness.x >= 20 && witness.x <= 40)
        #expect(abs(witness.y) <= 40)
        parent.components.set(MaskComponent(.empty)); renderer.flush()
        #expect(renderer.accessibilityRegions().isEmpty)
        parent.components[MaskComponent.self]?.isEnabled = false; renderer.flush()
        #expect(renderer.accessibilityRegions().count == 1)
    }

    @Test func maskedOutChildCannotEnlargeTheSemanticGroupFrame() throws {
        let (world, renderer) = fixture()
        let group = Entity(components: AccessibilityComponent(label: "Group"))
        let visible = sprite([-70, 0])
        let blocked = sprite([60, 0], size: [180, 180])
        blocked.components.set(MaskComponent(.empty))
        group.addChild(visible); group.addChild(blocked); world.addEntity(group); renderer.flush()
        let region = try #require(renderer.accessibilityRegions().first)
        #expect(region.entity === group)
        #expect(close(region.frame, CGRect(x: 120, y: 140, width: 20, height: 20)))
        #expect(validWitness(region, renderer: renderer, artwork: visible))
    }

    @Test func viewportAndCameraVisibilityMasksIntersectForSemanticItems() throws {
        let (world, renderer) = fixture()
        let map = RenderLayer(rawValue: 2)
        let camera = Entity(components: CameraComponent(cullingMask: [.default, map]))
        let entity = sprite()
        entity.components.set(AccessibilityComponent(label: "Map only"))
        entity.components.set(VisibilityComponent(layers: map))
        world.addEntity(camera); world.addEntity(entity)
        renderer.viewports = [
            .init(id: "world", camera: camera.id, frame: .init(x: 0, y: 0, width: 0.5, height: 1), cullingMask: .default),
            .init(id: "map", camera: camera.id, frame: .init(x: 0.5, y: 0, width: 0.5, height: 1), cullingMask: map)
        ]
        renderer.flush()
        let region = try #require(renderer.accessibilityRegions().first)
        #expect(renderer.accessibilityRegions().map(\.viewportID) == ["map"])
        #expect(validWitness(region, renderer: renderer))
        camera.components[CameraComponent.self]?.cullingMask = .default; renderer.flush()
        #expect(renderer.accessibilityRegions().isEmpty)
        camera.components[CameraComponent.self]?.cullingMask = .all
        entity.components[VisibilityComponent.self]?.isVisible = false; renderer.flush()
        #expect(renderer.accessibilityRegions().isEmpty)
    }

    @Test func readOnlyPanesAndCoveredViewportsDoNotDuplicateSemanticItems() throws {
        let (world, renderer) = fixture()
        let entity = sprite(size: [100, 100])
        entity.components.set(AccessibilityComponent(label: "Item"))
        world.addEntity(entity); renderer.flush()
        renderer.viewports = [.init(id: "back"), .init(id: "mirror", isInteractive: false)]
        #expect(renderer.accessibilityRegions().isEmpty)
        renderer.viewports = [.init(id: "back"), .init(id: "front")]
        #expect(renderer.accessibilityRegions().map(\.viewportID) == ["front"])
        renderer.viewports = [.init(id: "back"),
            .init(id: "mirror", frame: .init(x: 0, y: 0, width: 0.5, height: 1), isInteractive: false)]
        let region = try #require(renderer.accessibilityRegions().first)
        #expect(region.viewportID == "back")
        #expect(region.activationPoint.x >= 200)
        #expect(validWitness(region, renderer: renderer))
    }

    @Test func overlappingArtworkDoesNotEraseAnIndependentSemanticItem() {
        let (world, renderer) = fixture()
        let behind = sprite(), front = sprite()
        behind.components.set(AccessibilityComponent(label: "Behind"))
        front.components.set(AccessibilityComponent(label: "Front"))
        world.addEntity(behind); world.addEntity(front); renderer.flush()
        #expect(Set(renderer.accessibilityRegions().map(\.entity.id)) == Set([behind.id, front.id]))
    }

    @Test func queryReadsDisplayedTransformsWithoutFlushingOrAdvancingSimulation() throws {
        let (world, renderer) = fixture()
        let entity = sprite()
        entity.components.set(AccessibilityComponent(label: "Displayed"))
        world.addEntity(entity); renderer.flush()
        let node = try #require(renderer.node(for: entity))
        node.position = CGPoint(x: 35, y: 15)
        entity.position = [100, 100]
        var updates = 0
        let token = world.subscribe(to: WorldEvents.Update.self) { _ in updates += 1 }
        defer { token.cancel() }
        let camera = renderer.camera, size = renderer.size
        let region = try #require(renderer.accessibilityRegions().first)
        #expect(close(region.frame, CGRect(x: 225, y: 125, width: 20, height: 20)))
        #expect(node.position == CGPoint(x: 35, y: 15))
        #expect(entity.position == [100, 100])
        #expect(renderer.camera === camera && renderer.size == size)
        #expect(updates == 0)
    }

    @Test func valueUpdatesKeepTheSemanticRevisionWhileActionChangesInvalidateIt() throws {
        let (world, renderer) = fixture()
        let entity = sprite()
        entity.components.set(AccessibilityComponent(label: "Volume", value: "1", role: .adjustable))
        world.addEntity(entity); renderer.flush()
        let revision = renderer.accessibilityRevision(of: entity)
        let before = try #require(renderer.accessibilityRegions().first)
        entity.components[AccessibilityComponent.self]?.value = "2"
        renderer.flush()
        let after = try #require(renderer.accessibilityRegions().first)
        #expect(after.component.value == "2")
        #expect(after.component != before.component)
        #expect(after.entity === before.entity && after.frame == before.frame)
        #expect(renderer.accessibilityRevision(of: entity) == revision)
        entity.components[AccessibilityComponent.self]?.actions = [.init(id: "reset", label: "Reset")]
        #expect(renderer.accessibilityRevision(of: entity) != revision)
    }
}
