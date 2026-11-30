@_spi(Backend) import ECSCore
import Foundation
import SpriteKit

/// Makes an entity the camera: what's at its position shows in the middle of the view.
///
/// Put it on a top-level entity. Each frame, after physics, the renderer moves that
/// entity toward its ``target``, keeps the view inside ``bounds`` and applies shake.
/// Move the entity yourself when there's no target. With several cameras, the first
/// active one found is used. Without a camera the view centers on the origin, as before.
///
/// ```swift
/// let camera = Entity(name: "camera", components: CameraComponent(
///     target: .named("player"), zoom: 1.5, smoothing: 0.2,
///     bounds: .init(min: [-800, -400], max: [800, 400])
/// ))
/// content.add(camera)
/// camera.components[CameraComponent.self]?.shake(0.6)   // on a hard landing
/// ```
public struct CameraComponent: Component, Hashable, Codable, Sendable {
    /// What the camera follows.
    public enum Target: Hashable, Codable, Sendable {
        /// An entity, by ``Entity/id``.
        case entity(Entity.ID)
        /// The first entity with this name, searched each frame.
        case named(String)
    }

    /// The rectangle the view has to stay inside, in scene space.
    public struct Bounds: Hashable, Codable, Sendable {
        public var min: SIMD2<Float>
        public var max: SIMD2<Float>

        public init(min: SIMD2<Float>, max: SIMD2<Float>) {
            self.min = min
            self.max = max
        }

        public init(center: SIMD2<Float>, size: SIMD2<Float>) {
            self.init(min: center - size / 2, max: center + size / 2)
        }

        public var center: SIMD2<Float> { (min + max) / 2 }
        public var size: SIMD2<Float> { max - min }
    }

    public var target: Target?
    /// Added to the target's position, to look ahead of it or above it.
    public var offset: SIMD2<Float>
    /// How much bigger things look: 2 shows half as much of the scene, twice as large.
    /// Animates inside `withAnimation`.
    public var zoom: Float
    /// Roughly how many seconds the camera takes to catch up with its target.
    /// 0 locks onto it.
    public var smoothing: Float
    /// Keeps the view inside this rectangle. A view bigger than the bounds on an axis
    /// centers on them along it.
    public var bounds: Bounds?
    /// Whether this is the camera the view uses.
    public var isActive: Bool

    /// How much the view is shaking, from 0 to 1. Raise it with ``shake(_:)``.
    public var trauma: Float
    /// How much ``trauma`` drops each second.
    public var traumaDecay: Float
    /// How far, in points, the view moves at full trauma. Shake grows with trauma squared,
    /// so small bumps barely show.
    public var maxShake: Float
    /// Render categories this camera sees. Independent of physics/light masks.
    public var cullingMask: RenderLayer

    public init(
        target: Target? = nil,
        offset: SIMD2<Float> = .zero,
        zoom: Float = 1,
        smoothing: Float = 0.15,
        bounds: Bounds? = nil,
        isActive: Bool = true,
        trauma: Float = 0,
        traumaDecay: Float = 1.5,
        maxShake: Float = 14,
        cullingMask: RenderLayer = .all
    ) {
        self.target = target
        self.offset = offset
        self.zoom = zoom
        self.smoothing = smoothing
        self.bounds = bounds
        self.isActive = isActive
        self.trauma = trauma
        self.traumaDecay = traumaDecay
        self.maxShake = maxShake
        self.cullingMask = cullingMask
    }

    private enum CodingKeys: String, CodingKey {
        case target, offset, zoom, smoothing, bounds, isActive, trauma, traumaDecay, maxShake, cullingMask
    }
    /// Older saved scenes predate render layers and continue to see all content.
    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(target: try c.decodeIfPresent(Target.self, forKey: .target),
                  offset: try c.decodeIfPresent(SIMD2<Float>.self, forKey: .offset) ?? .zero,
                  zoom: try c.decodeIfPresent(Float.self, forKey: .zoom) ?? 1,
                  smoothing: try c.decodeIfPresent(Float.self, forKey: .smoothing) ?? 0.15,
                  bounds: try c.decodeIfPresent(Bounds.self, forKey: .bounds),
                  isActive: try c.decodeIfPresent(Bool.self, forKey: .isActive) ?? true,
                  trauma: try c.decodeIfPresent(Float.self, forKey: .trauma) ?? 0,
                  traumaDecay: try c.decodeIfPresent(Float.self, forKey: .traumaDecay) ?? 1.5,
                  maxShake: try c.decodeIfPresent(Float.self, forKey: .maxShake) ?? 14,
                  cullingMask: try c.decodeIfPresent(RenderLayer.self, forKey: .cullingMask) ?? .all)
    }

    /// Adds to ``trauma``, up to 1.
    public mutating func shake(_ amount: Float) {
        trauma = Swift.min(1, Swift.max(0, trauma + amount))
    }

    // MARK: Math

    /// The part of the scene a view of `viewSize` shows at this zoom.
    public func visibleSize(in viewSize: SIMD2<Float>) -> SIMD2<Float> {
        viewSize / Swift.max(zoom, 1e-3)
    }

    /// The camera position nearest to `position` that keeps the view inside ``bounds``.
    public func clamped(_ position: SIMD2<Float>, viewSize: SIMD2<Float>) -> SIMD2<Float> {
        guard let bounds else { return position }
        let half = visibleSize(in: viewSize) / 2
        var result = position
        for axis in 0..<2 {
            let low = bounds.min[axis] + half[axis]
            let high = bounds.max[axis] - half[axis]
            result[axis] = low > high ? bounds.center[axis] : Swift.min(Swift.max(position[axis], low), high)
        }
        return result
    }

    /// Where the camera moves this frame, from `position` toward `goal` (`nil` stays put).
    /// The result stays inside ``bounds``.
    public func step(
        from position: SIMD2<Float>,
        toward goal: SIMD2<Float>?,
        viewSize: SIMD2<Float>,
        deltaTime: Float
    ) -> SIMD2<Float> {
        var next = position
        if let goal {
            let aim = goal + offset
            // Exponential smoothing: the same feel at any frame rate.
            let t = smoothing > 0 ? 1 - exp(-Swift.max(deltaTime, 0) / smoothing) : 1
            next = position + (aim - position) * t
        }
        return clamped(next, viewSize: viewSize)
    }

    /// How far the view is pushed off the camera's position at `time`, for this ``trauma``.
    /// Smooth over time, so it wobbles rather than jitters.
    public func shakeOffset(at time: Double) -> SIMD2<Float> {
        guard trauma > 0, maxShake > 0 else { return .zero }
        let t = Float(time.truncatingRemainder(dividingBy: 1000))
        let wobble = SIMD2<Float>(
            sin(t * 47) * 0.6 + sin(t * 83 + 1.3) * 0.4,
            sin(t * 53 + 2.1) * 0.6 + sin(t * 97 + 0.7) * 0.4
        )
        return wobble * (maxShake * trauma * trauma)
    }
}

// MARK: - Renderer support

extension SpriteRenderer {
    static let cameraNodeName = "__camera"
    static let cameraZoomKey = "camera.zoom"

    static let cameraBinding = Binding<CameraComponent>(
        apply: { new, old, node, animator in
            let existing = node.childNode(withName: cameraNodeName) as? SKCameraNode
            guard let camera = new else {
                if let existing {
                    animator.cancel(cameraZoomKey, on: existing)
                    existing.removeFromParent()
                }
                animator.renderer.chooseCamera()
                return
            }
            let cameraNode: SKCameraNode
            var old = old
            if let existing {
                cameraNode = existing
            } else {
                cameraNode = SKCameraNode()
                cameraNode.name = cameraNodeName
                node.addChild(cameraNode)
                old = nil
            }
            if old?.zoom != camera.zoom {
                let scale = CGFloat(1 / max(camera.zoom, 1e-3))
                let start = cameraNode.xScale
                let animator = old == nil
                    ? Animator(renderer: animator.renderer, entityID: animator.entityID, transaction: nil)
                    : animator
                animator.update(cameraZoomKey, on: cameraNode,
                    to: { .scale(to: scale, duration: $0) },
                    from: { .scale(to: start, duration: $0) },
                    set: { cameraNode.setScale(scale) })
            }
            if old?.isActive != camera.isActive {
                animator.renderer.chooseCamera()
            }
        },
        present: { node, model in
            guard let cameraNode = node.childNode(withName: cameraNodeName) else { return model }
            var camera = model
            camera.zoom = Float(1 / max(cameraNode.xScale, 1e-6))
            return camera
        }
    )

    /// The entity whose camera the view uses, if any.
    public var activeCamera: Entity? {
        if let id = world.selectedCameraID, let entity = world.entity(withID: id),
           entity.isActive, entity.components[CameraComponent.self]?.isActive == true, node(for: entity) != nil { return entity }
        return cameraEntities().first { $0.components[CameraComponent.self]?.isActive == true && node(for: $0) != nil }
    }

    /// Points it the scene at the first active camera.
    func chooseCamera() {
        camera = activeCamera.flatMap { node(for: $0)?.childNode(withName: Self.cameraNodeName) as? SKCameraNode }
        // Positional sounds are heard from the camera.
        listener = camera
    }

    private func cameraEntities() -> [Entity] {
        cameraEntityIDs.compactMap { world.entity(withID: $0) }
            .filter { $0.isActive && $0.components.has(CameraComponent.self) }
            .sorted { $0.id < $1.id }
    }

    /// Track membership at mutation time, while continuing to read live camera
    /// values and ancestor activation when resolving a camera. Point projection
    /// must not scan every unrelated entity for each corner and hit-test sample.
    func updateCameraMembership(_ entity: Entity) {
        if entity !== world.root, entity.world === world,
           entity.components.has(CameraComponent.self) {
            cameraEntityIDs.insert(entity.id)
        } else {
            cameraEntityIDs.remove(entity.id)
        }
    }

    /// Moves every camera toward its target, keeps it in bounds and applies shake.
    /// Runs after physics, so it follows where bodies ended up this frame.
    func updateCameras(deltaTime: TimeInterval, time: TimeInterval) {
        let cameras = cameraEntities()
        let ids = Set(cameras.map(\.id))
        var dependencies: [Entity.ID: Set<Entity.ID>] = [:]
        func addAncestors(_ entity: Entity?, to id: Entity.ID) {
            var current = entity
            while let entity = current {
                if ids.contains(entity.id) { dependencies[id, default: []].insert(entity.id) }
                current = entity.parent
            }
        }
        for entity in cameras {
            addAncestors(entity.parent, to: entity.id)
            if let target = entity.components[CameraComponent.self]?.target.flatMap(target(of:)) { addAncestors(target, to: entity.id) }
        }
        var remaining = cameras, completed: Set<Entity.ID> = []
        while let index = remaining.firstIndex(where: { (dependencies[$0.id] ?? []).isSubset(of: completed) }) {
            let entity = remaining.remove(at: index); completed.insert(entity.id)
            guard let camera = entity.components[CameraComponent.self] else { continue }
            let goal = camera.target.flatMap(target(of:)).map {
                proposedFixedTargetPosition(of: $0) ?? presentedSceneMatrix(of: $0).apply(to: .zero)
            }
            let position = presentedSceneMatrix(of: entity).apply(to: .zero)
            let next = camera.step(from: position, toward: goal, viewSize: viewportSize(for: entity), deltaTime: Float(deltaTime))
            if next != position, let inverse = presentedSceneMatrix(of: entity.parent).inverted() {
                let local = inverse.apply(to: next)
                if local.x.isFinite, local.y.isFinite {
                    var pose = entity.presentation.transform; pose.translation = local
                    commitPresentedPose(pose, channels: [.position], entity: entity)
                }
            }
        }
        // Camera feedback (including following one's own descendant) has no
        // well-defined order. Leave cyclic cameras and their dependents in place,
        // but continue their independent shake clock so displacement cannot stick.
        for entity in cameras {
            guard var camera = entity.components[CameraComponent.self] else { continue }
            if camera.trauma > 0 {
                camera.trauma = max(0, camera.trauma - camera.traumaDecay * Float(deltaTime))
                entity.components.set(camera)
            }
            if let cameraNode = node(for: entity)?.childNode(withName: Self.cameraNodeName) {
                let shake = accessibilitySettings.reduceMotion ? .zero : camera.shakeOffset(at: time)
                cameraNode.position = CGPoint(x: CGFloat(shake.x), y: CGFloat(shake.y))
            }
        }
    }

    /// Clear displacement even for disabled cameras or a paused world. Trauma is
    /// simulation state and continues to decay only in the normal camera update.
    func refreshReducedMotionCameraPresentation() {
        guard accessibilitySettings.reduceMotion else { return }
        for entity in [world.root] + Array(world.allEntities) {
            node(for: entity)?.childNode(withName: Self.cameraNodeName)?.position = .zero
        }
    }

    private func target(of target: CameraComponent.Target) -> Entity? {
        switch target {
        case .entity(let id): world.entity(withID: id).flatMap { $0.isActive ? $0 : nil }
        case .named(let name): world.root.findEntity(named: name).flatMap { $0 === world.root || !$0.isActive ? nil : $0 }
        }
    }

    /// The scene-space point under a point in the view, taking the camera into account.
    /// View points have their origin at the top left, like SwiftUI's.
    public func scenePoint(fromView point: CGPoint) -> SIMD2<Float> {
        if !viewports.isEmpty {
            guard let viewport = viewport(at: point) else { return .zero }
            return scenePoint(fromView: point, inViewport: viewport.id) ?? .zero
        }
        let viewSize = SIMD2(Float(size.width), Float(size.height))
        var local = SIMD2(Float(point.x), Float(point.y)) - viewSize / 2
        local.y = -local.y
        guard let camera else { return local }
        let point = camera.convert(CGPoint(x: CGFloat(local.x), y: CGFloat(local.y)), to: self)
        return [Float(point.x), Float(point.y)]
    }

    /// Projects a scene point (nil reference) or an entity-local point into the
    /// view's top-left coordinate space, using presented nodes and camera shake.
    /// Returns nil for a foreign/detached entity or a nonfinite conversion.
    public func viewPoint(from point: SIMD2<Float>, relativeTo entity: Entity? = nil) -> CGPoint? {
        if !viewports.isEmpty {
            guard let viewport = resolvedViewports.first else { return nil }
            return viewPoint(from: point, relativeTo: entity, inViewport: viewport.id)
        }
        guard point.x.isFinite, point.y.isFinite else { return nil }
        var native = CGPoint(x: CGFloat(point.x), y: CGFloat(point.y))
        if let entity {
            guard entity.world === world, let node = node(for: entity) else { return nil }
            native = node.convert(native, to: self)
        }
        if let camera { native = camera.convert(native, from: self) }
        let result = CGPoint(x: native.x + size.width / 2, y: size.height / 2 - native.y)
        return result.x.isFinite && result.y.isFinite ? result : nil
    }

}

extension CameraComponent: EntityReferencingComponent {
    /// Makes named targets inside a cloned subtree instance-specific; external names stay global.
    @MainActor public mutating func remapEntityReferences(_ context: EntityReferenceRemapping) {
        switch target {
        case .entity(let id): target = .entity(context.id(for: id))
        case .named(let name) where context.operation == .clone:
            if let copy = context.entity(named: name) { target = .entity(copy.id) }
        default: break
        }
    }
}
