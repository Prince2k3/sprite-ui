@_spi(Backend) import ECSCore
import Foundation
@testable import GameUI
import SpriteBackend
import SpriteKit
import Testing
#if canImport(UIKit) && !os(tvOS) && !os(watchOS)
import UIKit
#endif

@MainActor @Suite struct EntityScrollInputTests {
    /// The same route is exercised by native touch, wheel and watch adapters.
    @MainActor private final class Routing {
        var entity = Entity()
        var available = true
        var generation = 0
        var viewport = "main"
        var moves = true
        var lookups: [CGPoint] = []
        var deltas: [SIMD2<Float>] = []
        var anchors: [CGPoint] = []
        var claims = 0
        var onLookup: (() -> Void)?
        var onValidate: (() -> Void)?
        var onClaim: (() -> Void)?
        var onScroll: (() -> Void)?

        func route(at point: CGPoint) -> EntityScrollInput.Route? {
            lookups.append(point)
            onLookup?()
            guard available else { return nil }
            let stamp = generation, pane = viewport, target = entity
            return .init(entity: target, viewportID: pane, isValid: { [self] _ in
                onValidate?()
                return available && generation == stamp && viewport == pane && entity === target
            }, scroll: { [self] delta, anchor in
                deltas.append(delta); anchors.append(anchor); onScroll?(); return moves
            }, claim: { [self] in claims += 1; onClaim?() })
        }

        func input() -> EntityScrollInput { EntityScrollInput(routeAt: { point in self.route(at: point) }) }
    }

    @Test func admissionYieldsWithoutATargetAndDoesNotClaimTaps() {
        let routing = Routing(), input: EntityScrollInput
        input = routing.input()
        routing.available = false
        #expect(!input.begin(at: .zero))
        routing.available = true
        #expect(!input.drag(to: CGPoint(x: 10, y: 10)))
        #expect(input.begin(at: .zero))
        #expect(input.drag(to: .zero))
        input.end()
        #expect(routing.claims == 0 && routing.deltas.isEmpty)
        #expect(!input.drag(to: CGPoint(x: 5, y: 5)))
    }

    @Test func admissionProbeNeitherCapturesNorChangesTheCurrentDrag() {
        let routing = Routing(), input: EntityScrollInput
        input = routing.input()
        #expect(input.canBegin(at: .zero))
        #expect(!input.drag(to: CGPoint(x: 0, y: -10)))
        #expect(input.begin(at: CGPoint(x: 30, y: 40)))
        #expect(input.canBegin(at: CGPoint(x: 100, y: 100)))
        #expect(input.drag(to: CGPoint(x: 20, y: 20)))
        #expect(routing.deltas == [[10, 20]])
        #expect(routing.anchors == [CGPoint(x: 30, y: 40)])
        routing.available = false
        #expect(!input.canBegin(at: .zero))
        #expect(!input.canBegin(at: CGPoint(x: CGFloat.nan, y: 0)))
    }

    @Test func touchFollowsFingerUsingIncrementalDeltasAndInitialPaneAnchor() {
        let routing = Routing(), input: EntityScrollInput
        input = routing.input()
        let start = CGPoint(x: 100, y: 80)
        #expect(input.begin(at: start))
        #expect(input.drag(to: CGPoint(x: 90, y: 50)))
        #expect(input.drag(to: CGPoint(x: 95, y: 70)))
        #expect(routing.deltas == [[10, 30], [-5, -20]])
        #expect(routing.anchors == [start, start])
        #expect(routing.lookups == [start] && routing.claims == 1)
    }

    @Test func capturedDragKeepsOwnershipWhenClampedAtAnEdge() {
        let routing = Routing(), input: EntityScrollInput
        input = routing.input(); routing.moves = false
        #expect(input.begin(at: .zero))
        #expect(input.drag(to: CGPoint(x: 20, y: 0)))
        routing.moves = true
        #expect(input.drag(to: CGPoint(x: 10, y: 0)))
        #expect(routing.deltas == [[-20, 0], [10, 0]])
        #expect(routing.claims == 1)
    }

    @Test func cancellationAndEndRequireAFreshBegin() {
        let routing = Routing(), input: EntityScrollInput
        input = routing.input()
        for cancel in [true, false] {
            #expect(input.begin(at: .zero))
            if cancel { input.cancel() } else { input.end() }
            #expect(!input.drag(to: CGPoint(x: 0, y: -10)))
        }
        #expect(input.begin(at: CGPoint(x: 50, y: 50)))
        #expect(input.drag(to: CGPoint(x: 40, y: 30)))
        #expect(routing.deltas == [[10, 20]])
    }

    @Test func invalidatedEntityHostOrViewportCannotResumeOldDrag() {
        for change in 0..<4 {
            let routing = Routing(), input: EntityScrollInput
            input = routing.input()
            #expect(input.begin(at: .zero))
            switch change {
            case 0: routing.available = false
            case 1: routing.generation += 1
            case 2: routing.viewport = "other"
            default: routing.entity = Entity()
            }
            #expect(!input.drag(to: CGPoint(x: 0, y: -5)))
            routing.available = true; routing.viewport = "main"
            #expect(!input.drag(to: CGPoint(x: 0, y: -10)))
            #expect(routing.deltas.isEmpty && routing.claims == 0)
        }
    }

    @Test func wheelPreservesNormalizedSignsAndYieldsWhenRendererDoesNotMove() {
        let routing = Routing(), input: EntityScrollInput
        input = routing.input()
        let location = CGPoint(x: 30, y: 40)
        #expect(input.scrollWheel(delta: CGPoint(x: -2, y: 7), at: location))
        routing.moves = false
        #expect(!input.scrollWheel(delta: CGPoint(x: 0, y: -4), at: location))
        routing.available = false
        #expect(!input.scrollWheel(delta: CGPoint(x: 0, y: 1), at: location))
        #expect(routing.deltas == [[-2, 7], [0, -4]])
        #expect(routing.anchors == [location, location] && routing.claims == 0)
    }

    @Test func nonfiniteAndUnrepresentableSamplesNeverReachRenderer() {
        let routing = Routing(), input: EntityScrollInput
        input = routing.input()
        for point in [CGPoint(x: CGFloat.nan, y: 0), CGPoint(x: 0, y: CGFloat.infinity),
                      CGPoint(x: CGFloat.greatestFiniteMagnitude, y: 0)] {
            #expect(!input.scrollWheel(delta: point, at: .zero))
            #expect(input.begin(at: .zero))
            #expect(!input.drag(to: point))
        }
        #expect(!input.begin(at: CGPoint(x: CGFloat.nan, y: 0)))
        #expect(!input.scrollWheel(delta: .zero, at: .zero))
        #expect(!input.scrollWheel(delta: CGPoint(x: 1, y: 1), at: CGPoint(x: CGFloat.nan, y: 0)))
        #expect(routing.deltas.isEmpty && routing.claims == 0)
    }

    @Test func reentrantCancellationDuringAdmissionValidationOrClaimStopsDelivery() {
        for stage in 0..<3 {
            let routing = Routing(), input: EntityScrollInput
            input = routing.input()
            if stage == 0 {
                routing.onLookup = { input.cancel() }
                #expect(!input.begin(at: .zero))
            } else {
                #expect(input.begin(at: .zero))
                if stage == 1 { routing.onValidate = { input.cancel() } }
                else { routing.onClaim = { input.cancel() } }
                #expect(!input.drag(to: CGPoint(x: 0, y: -10)))
            }
            #expect(routing.deltas.isEmpty)
            #expect(!input.drag(to: CGPoint(x: 0, y: -20)))
        }
    }

    @Test func reentrantScrollCannotStartOrDeliverAnotherSample() {
        let routing = Routing(), input: EntityScrollInput
        input = routing.input()
        routing.onScroll = {
            #expect(!input.begin(at: .zero))
            #expect(!input.drag(to: CGPoint(x: 0, y: -100)))
            #expect(!input.scrollWheel(delta: CGPoint(x: 0, y: 1), at: .zero))
            input.cancel()
        }
        #expect(input.begin(at: .zero))
        #expect(!input.drag(to: CGPoint(x: 0, y: -10)))
        #expect(routing.deltas == [[0, 10]])
    }

    private let center = CGPoint(x: 120, y: 120)

    private func fixture() -> (GameHost, Entity, EntityScrollInput) {
        let host = GameHost()
        host.updateSurfaceGeometry(.init(size: CGSize(width: 240, height: 240)))
        let entity = Entity(components: ScrollContainerComponent(size: [120, 120], contentSize: [400, 400], axes: .both))
        host.world.addEntity(entity); host.renderer.flush()
        return (host, entity, EntityScrollInput(host: host))
    }

    @Test func realHostScrollsAutomaticallyAndCancelsTapContactOnlyAfterMovement() {
        let (host, entity, input) = fixture()
        let contact = host.beginInput(at: center)
        #expect(input.begin(at: center))
        #expect(host.inputContacts[contact]?.cancelled == false)
        #expect(input.drag(to: CGPoint(x: 110, y: 100)))
        #expect(entity.components[ScrollContainerComponent.self]?.offset == [10, 20])
        #expect(host.inputContacts[contact]?.cancelled == true)
        #expect(input.drag(to: CGPoint(x: 100, y: 90)))
        #expect(entity.components[ScrollContainerComponent.self]?.offset == [20, 30])
        input.end()
    }

    @Test func realHostHonorsComponentAxesAndWheelBoundaryYield() {
        let (host, entity, input) = fixture()
        entity.components[ScrollContainerComponent.self]?.axes = .vertical
        #expect(input.scrollWheel(delta: CGPoint(x: 20, y: 30), at: center))
        #expect(entity.components[ScrollContainerComponent.self]?.offset == [0, 30])
        #expect(!input.scrollWheel(delta: CGPoint(x: 20, y: 0), at: center))
        entity.components[ScrollContainerComponent.self]?.isEnabled = false
        host.renderer.flush()
        #expect(!input.begin(at: center))
    }

    @Test func realHostRejectsPauseInactivePresentationAndCancellationGates() {
        let (host, entity, input) = fixture()
        for blocker in 0..<5 {
            #expect(input.begin(at: center))
            switch blocker {
            case 0: host.world.isPaused = true
            case 1: host.world.timeScale = 0
            case 2: host.setPresentationAppActive(false)
            case 3: host.isCancellingInputs = true
            default: host.debugInput.isActive = false
            }
            #expect(!input.drag(to: CGPoint(x: 120, y: 100)))
            #expect(!input.begin(at: center))
            #expect(!input.scrollWheel(delta: CGPoint(x: 0, y: 10), at: center))
            host.world.isPaused = false; host.world.timeScale = 1
            host.setPresentationAppActive(true); host.isCancellingInputs = false; host.debugInput.isActive = true
            #expect(!input.drag(to: CGPoint(x: 120, y: 90)))
        }
        #expect(entity.components[ScrollContainerComponent.self]?.offset == .zero)
    }

    @Test func realHostInvalidatesEntityIncarnationAndScrollPolicy() {
        let (host, entity, input) = fixture()
        #expect(input.begin(at: center))
        entity.isEnabled = false; entity.isEnabled = true
        #expect(!input.drag(to: CGPoint(x: 120, y: 100)))
        #expect(input.begin(at: center))
        entity.components[ScrollContainerComponent.self]?.axes = .horizontal
        #expect(!input.drag(to: CGPoint(x: 100, y: 120)))
        #expect(input.begin(at: center))
        let component = entity.components[ScrollContainerComponent.self]
        entity.components.remove(ScrollContainerComponent.self)
        entity.components[ScrollContainerComponent.self] = component
        #expect(!input.drag(to: CGPoint(x: 100, y: 120)))
        #expect(input.begin(at: center))
        host.world.removeEntity(entity); host.world.addEntity(entity)
        #expect(!input.drag(to: CGPoint(x: 100, y: 120)))
    }

    @Test func realHostInvalidatesViewportAndSurfaceChanges() {
        let (host, _, input) = fixture()
        #expect(input.begin(at: center))
        host.renderer.viewports = [.init(id: "replacement")]
        #expect(!input.drag(to: CGPoint(x: 120, y: 100)))
        #expect(input.begin(at: center))
        host.updateSurfaceGeometry(.init(size: CGSize(width: 260, height: 240)))
        #expect(!input.drag(to: CGPoint(x: 120, y: 100)))
    }

    @Test func realHostInvalidatesPresentedContainerAndCameraTransforms() throws {
        let (host, entity, input) = fixture()
        #expect(input.begin(at: center))
        let node = try #require(host.renderer.node(for: entity))
        node.zRotation = 0.2
        #expect(!input.drag(to: CGPoint(x: 120, y: 100)))
        node.zRotation = 0
        let camera = Entity(components: CameraComponent())
        host.world.addEntity(camera); host.renderer.flush()
        #expect(input.begin(at: center))
        camera.position.x = 8
        host.renderer.flush()
        #expect(!input.drag(to: CGPoint(x: 120, y: 100)))
        #expect(entity.components[ScrollContainerComponent.self]?.offset == .zero)
    }

    @Test func realHostYieldsToAccessibilityOwner() throws {
        let (host, _, input) = fixture()
        let button = Entity(components: SpriteComponent(color: .cyan, size: [30, 30]),
                            AccessibilityComponent(label: "Control", role: .button))
        button.position = [90, 90]
        host.world.addEntity(button); host.renderer.flush(); host.entityAccessibility.refresh()
        let key = try #require(host.entityAccessibility.entries.first?.id)
        #expect(input.begin(at: center))
        host.entityAccessibility.focus(key)
        try #require(host.entityAccessibility.ownsInteraction)
        #expect(!input.canBegin(at: center))
        #expect(!input.drag(to: CGPoint(x: 120, y: 100)))
        #expect(!input.scrollWheel(delta: CGPoint(x: 0, y: 20), at: center))
    }

    @Test func realHostYieldsToModalScope() {
        let (host, _, input) = fixture()
        let controller = EntityFocusController()
        #expect(controller.attach(to: host))
        defer { controller.detach(from: host) }
        #expect(input.begin(at: center))
        let modal = Entity(components: FocusGroupComponent(id: "dialog", isModal: true))
        host.world.addEntity(modal); host.renderer.flush()
        #expect(!input.canBegin(at: center))
        #expect(!input.drag(to: CGPoint(x: 120, y: 100)))
        #expect(!input.scrollWheel(delta: CGPoint(x: 0, y: 20), at: center))
    }

    @Test func realHostRejectsEmptyAxesAndNonoverflowingContent() {
        let (host, entity, input) = fixture()
        entity.components[ScrollContainerComponent.self]?.axes = []
        host.renderer.flush()
        #expect(!input.canBegin(at: center))
        #expect(!input.begin(at: center))
        entity.components[ScrollContainerComponent.self]?.axes = .both
        entity.components[ScrollContainerComponent.self]?.contentSize = [120, 120]
        host.renderer.flush()
        #expect(!input.canBegin(at: center))
        #expect(!input.begin(at: center))
    }

#if canImport(UIKit) && !os(tvOS) && !os(watchOS)
    @Test func nativeAttachmentInstallsOnePanAndDetachesCleanly() throws {
        let (host, _, input) = fixture()
        let view = GameSKView(frame: CGRect(origin: .zero, size: host.renderer.size))
        view.host = host
        let baseline = view.gestureRecognizers?.count ?? 0
        input.attach(to: view); input.attach(to: view)
        #expect(view.gestureRecognizers?.count == baseline + 1)
        let pan = try #require(view.gestureRecognizers?.last as? UIPanGestureRecognizer)
        #expect(pan.maximumNumberOfTouches == 1 && pan.cancelsTouchesInView)
        #expect(input.begin(at: center))
        input.detach()
        #expect(view.gestureRecognizers?.count == baseline)
        #expect(!input.drag(to: CGPoint(x: 120, y: 100)))
    }
#endif
}
