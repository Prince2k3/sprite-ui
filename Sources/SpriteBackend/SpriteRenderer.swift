@_spi(Backend) import ECSCore
import Dispatch
import SpriteKit
import SwiftUI

public enum RenderingEvents {
    /// Presented transforms are current, after actions, physics, constraints, cameras and the
    /// final component flush. Also delivered while simulation is paused.
    public struct DidUpdate: Event { public let scene: World }
}

/// The SpriteKit side of a ``World``: one `SKNode` per entity, kept in sync each frame.
///
/// Frame order:
/// 1. `update(_:)` runs update events and simulation systems, then pushes changed components onto nodes,
///    turning changes made inside `withAnimation` into `SKAction`s, then resolves joints after all bodies exist.
/// 2. SpriteKit evaluates actions and simulates physics.
/// 3. `didSimulatePhysics()` copies simulation results back into ``Transform`` and
///    ``PhysicsBodyComponent`` without marking them changed, then publishes the step's
///    ``PhysicsEvents``.
/// 4. `didFinishUpdate()` runs presentation systems, flushes their writes, evaluates
///    transform constraints, moves cameras (see ``CameraComponent``), and flushes again.
/// 5. SpriteKit renders.
///
/// Component changes are batched: they reach the nodes when ``flush()`` runs, not immediately.
@MainActor
public final class SpriteRenderer: SKScene {
    /// Shows one component type on a node.
    ///
    /// `apply` receives the new value (`nil` when the component was removed) and the value
    /// it last applied (`nil` the first time), so it can touch only what changed.
    /// `present` reads the value currently on screen, for `entity.presentation`.
    /// Visual bindings receive the entity's content container, which can be an
    /// identity crop wrapper when masked. Built-in transform/physics/camera bindings
    /// keep using the stable entity node returned by node(for:).
    public struct Binding<T: Component> {
        public var apply: @MainActor (_ new: T?, _ old: T?, _ node: SKNode, _ animator: Animator) -> Void
        public var present: (@MainActor (_ node: SKNode, _ model: T) -> T)?

        public init(
            apply: @escaping @MainActor (_ new: T?, _ old: T?, _ node: SKNode, _ animator: Animator) -> Void,
            present: (@MainActor (_ node: SKNode, _ model: T) -> T)? = nil
        ) {
            self.apply = apply
            self.present = present
        }
    }

    private struct AnyBinding {
        let apply: @MainActor (_ new: (any Component)?, _ old: (any Component)?, SKNode, Animator) -> Void
        let present: (@MainActor (SKNode, any Component) -> any Component)?
    }

    /// A component's value at the end of a run of changes made in one transaction.
    private struct Change {
        let transaction: ActionTransaction?
        var value: (any Component)?
    }

    private struct RunningAction {
        let token: Int
        let transaction: ActionTransaction?
    }

    public let world: World
    /// Ordered views into this scene. Empty retains the original full-view camera.
    /// Rectangles use normalized top-left coordinates; later views draw on top.
    /// The native multi-viewport host advances this scene once before drawing them.
    public var viewports: [GameViewport] = []
    /// Host accessibility preferences. Changes refresh motion effects immediately,
    /// including while paused, without advancing simulation.
    /// Turning Reduce Motion off first flushes pending component changes.
    /// Writes from flush callbacks coalesce; the last request wins after the flush.
    public var accessibilitySettings: GameAccessibilitySettings {
        get { storedAccessibilitySettings }
        set {
            pendingAccessibilitySettings = newValue
            guard !isUpdatingAccessibilitySettings else { return }
            isUpdatingAccessibilitySettings = true
            defer { isUpdatingAccessibilitySettings = false }

            if storedAccessibilitySettings.reduceMotion && !newValue.reduceMotion {
                flush()
            }
            let requested = pendingAccessibilitySettings ?? newValue
            pendingAccessibilitySettings = nil
            guard storedAccessibilitySettings != requested else { return }
            if storedAccessibilitySettings.reduceMotion && !requested.reduceMotion {
                // Completions can enqueue more changes after flush's dirty batch.
                // Record remaining burst transitions without draining callback chains.
                let particleType = ObjectIdentifier(ParticleEmitterComponent.self)
                for (id, types) in dirty {
                    var previous = applied[id]?[particleType] as? ParticleEmitterComponent
                    for change in types[particleType] ?? [] {
                        let emitter = change.value as? ParticleEmitterComponent
                        if let emitter,
                           previous.map({ $0.burstID != emitter.burstID }) ?? (emitter.burstID != 0) {
                            recordSuppressedParticleBurst(emitter, for: id)
                        }
                        previous = emitter
                    }
                }
            }
            storedAccessibilitySettings = requested
            refreshReducedMotionCameraPresentation()
            refreshReducedMotionParticles()
        }
    }
    private var storedAccessibilitySettings = GameAccessibilitySettings()
    private var pendingAccessibilitySettings: GameAccessibilitySettings?
    private var isUpdatingAccessibilitySettings = false
    var reportedSurfaceGeometry: GameSurfaceGeometry?
    var viewportRenderSurfaceSize: CGSize?
    private var viewportPhysicsSuspended = false
    var renderVisibilityOverrides: [ObjectIdentifier: VisibilityOverride] = [:]
    var activeRenderVisibilityMask: RenderLayer?
    var visibilityRevisions: [Entity.ID: UInt64] = [:]
    var nextVisibilityRevision: UInt64 = 0
    var knownVisibility: [Entity.ID: VisibilityComponent] = [:]
    var knownCameraVisibility: [Entity.ID: CameraVisibility] = [:]
    var backgroundPresentations: [BackgroundPresentation] = []
    var backgroundContext: BackgroundContext?
    var backgroundTiles: [Entity.ID: BackgroundTiles] = [:]
    var backgroundEntities: Set<Entity.ID> = []

    private var nodes: [Entity.ID: SKNode] = [:]
    /// Which entity each node shows, for mapping physics contacts back.
    private var entityIDs: [ObjectIdentifier: Entity.ID] = [:]
    /// Entities whose node has a physics body.
    var bodies: Set<Entity.ID> = []
    var cameraEntityIDs: Set<Entity.ID> = []
    var jointEntries: [Entity.ID: PhysicsJointEntry] = [:]
    var jointStatuses: [Entity.ID: PhysicsJointStatus] = [:]
    var physicsShapes: [Entity.ID: PhysicsShapeConfiguration] = [:]
    var needsLightingRefresh = false
    var scrollCrops: [Entity.ID: EntityScrollCrop] = [:]
    var layoutAndScrollOwners: Set<Entity.ID> = []
    var collectionSources: [Entity.ID: WeakEntityCollectionSource] = [:]
    var updatingCollections = false
    var constraintEvaluations: [Entity.ID: TransformConstraintEvaluation] = [:]
    /// Contacts reported during the current simulation step, published after it.
    private struct QueuedContact {
        let event: any Event
        let a: Entity
        let b: Entity
        let revisionA: UInt64
        let revisionB: UInt64
    }
    private var contacts: [QueuedContact] = []
    /// Pending changes per entity and component type. A new entry starts whenever the
    /// transaction changes, so a nested `withAnimation(.disabled)` doesn't affect properties
    /// the outer animation changed.
    private var dirty: [Entity.ID: [ObjectIdentifier: [Change]]] = [:]
    private var bindings: [ObjectIdentifier: AnyBinding] = [:]
    /// The model values last pushed to each node.
    private var applied: [Entity.ID: [ObjectIdentifier: any Component]] = [:]
    private var running: [Entity.ID: [String: RunningAction]] = [:]
    /// Transactions whose actions were dropped outside a flush; ended at the next flush.
    private var droppedTransactions: [ActionTransaction] = []
    private var nextToken = 0
    /// Adds ``ContactEffectComponent`` effects as contacts are published.
    private var contactEffects: EventSubscription?
    private var knownFocusGroups: [Entity.ID: FocusGroupComponent] = [:]
    private var focusGroupRevisions: [Entity.ID: UInt64] = [:]
    @_spi(Backend) public func focusGroupRevision(of entity: Entity) -> UInt64? {
        entity.world === world ? focusGroupRevisions[entity.id, default: 0] : nil
    }
    private var knownAccessibility: [Entity.ID: AccessibilityComponent] = [:]
    private var accessibilityRevisions: [Entity.ID: UInt64] = [:]
    @_spi(Backend) public func accessibilityRevision(of entity: Entity) -> UInt64? {
        entity.world === world ? accessibilityRevisions[entity.id, default: 0] : nil
    }
    private var knownInputTargets: [Entity.ID: InputTargetComponent] = [:]
    private var inputTargetRevisions: [Entity.ID: UInt64] = [:]
    /// Detects target disable/re-enable and replacement even between presented frames.
    @_spi(Backend) public func inputTargetRevision(of entity: Entity) -> UInt64? {
        entity.world === world ? inputTargetRevisions[entity.id, default: 0] : nil
    }
    var manipulationSessions: [UUID: ManipulationSession] = [:]
    var validatingManipulations = false
    var cancellingManipulations = false
    private var lastUpdateTime: TimeInterval?
    private var nextFixedStepDeltaTime: TimeInterval?
    var fixedPresentedPoses: [Entity.ID: FixedPresentedPose] = [:]
    private var lastDeltaTime: TimeInterval = 0
    private var currentFrame: WorldFrame?
    private var profileFrame: EngineProfileToken?
    private var profileUpdateFinishedClock: UInt64?
    private var isPublishingRenderUpdate = false
    /// Capture must not render a partially updated native scene from a callback.
    @_spi(Backend) public private(set) var isUpdatingPresentation = false
    private var simulationTime: TimeInterval = 0
    var attachedDebugController: SceneDebugController?
    var debugLayer: SKNode?
    var debugDrawNodes: [String: SKShapeNode] = [:]
    var debugPriorProfiling: Bool?
    var debugLastSampleTime: TimeInterval = -.infinity
    var debugFrameNumber: UInt64 = 0
    var debugSimulationFrameNumber: UInt64 = 0
    var debugFPS: Double = 0
    var pendingDebugStep = false
    var debugStepPrimed = false
    var steppingThisFrame = false

    public init(world: World, size: CGSize = CGSize(width: 1, height: 1)) {
        self.world = world
        super.init(size: size)
        anchorPoint = CGPoint(x: 0.5, y: 0.5)
        scaleMode = .resizeFill
        backgroundColor = .black

        Self.registerComponents()
        register(Transform.self, Self.transformBinding)
        register(SpriteComponent.self, Self.spriteBinding)
        register(TextComponent.self, Self.textBinding)
        register(ShapeComponent.self, Self.shapeBinding)
        register(MaskComponent.self, Self.maskBinding)
        register(LightComponent.self, Self.lightBinding)
        register(RenderGroupComponent.self, Self.renderGroupBinding)
        register(PhysicsBodyComponent.self, Self.physicsBinding)
        register(CollisionComponent.self, Self.collisionBinding)
        register(CameraComponent.self, Self.cameraBinding)
        register(TileMapComponent.self, Self.tileMapBinding)
        register(RepeatingBackgroundComponent.self, Self.repeatingBackgroundBinding)
        register(ParticleEmitterComponent.self, Self.particleBinding)
        register(AudioComponent.self, Self.audioBinding)
        physicsWorld.contactDelegate = self

        world.addSystem(LifetimeSystem.self)
        world.addSystem(PlaybackSystem.self)
        contactEffects = world.subscribe(to: PhysicsEvents.ContactBegan.self) { [weak self] contact in
            self?.addContactEffects(contact)
        }

        world.observer = self
        // Mirror the root too: its transform defines scene-space conversions,
        // and its node provides a single action clock for the entire hierarchy.
        self.world(world, didAdd: world.root)
        for entity in world.entities {
            entity.visit { self.world(world, didAdd: $0) }
        }
        worldSimulationDidChange(world)
        updateEntityLayoutAndScroll()
        synchronizePhysicsJoints()
    }

    @available(*, unavailable)
    required init?(coder aDecoder: NSCoder) {
        fatalError("SpriteRenderer is created in code.")
    }

    isolated deinit {
        restoreFixedTransformPresentation()
        restoreRenderVisibility()
        if let currentFrame { world.cancelFrame(currentFrame) }
        if let profileFrame { world.profiler.cancelRendererFrame(profileFrame) }
        if let prior = debugPriorProfiling { world.isProfilingEnabled = prior }
        attachedDebugController?.rendererWasDestroyed()
    }

    /// Teaches the renderer how to show a component type. Later registrations replace earlier ones.
    public func register<T: Component>(_ type: T.Type, _ binding: Binding<T>) {
        let apply = binding.apply
        var present: (@MainActor (SKNode, any Component) -> any Component)?
        if let typedPresent = binding.present {
            present = { node, model in typedPresent(node, model as! T) }
        }
        bindings[ObjectIdentifier(type)] = AnyBinding(
            apply: { new, old, node, animator in
                apply(new as? T, old as? T, node, animator)
            },
            present: present
        )
    }

    /// The node backing an entity. An escape hatch for things the ECS doesn't cover yet.
    public func node(for entity: Entity) -> SKNode? {
        nodes[entity.id]
    }

    // MARK: Frame loop

    /// Rebase the display clock when a viewport host resumes. Simulation time,
    /// action state and physics settings are preserved.
    @_spi(Backend) public func resetFrameClock() {
        if let profileFrame { world.profiler.cancelRendererFrame(profileFrame) }
        profileFrame = nil; profileUpdateFinishedClock = nil
        restoreFixedTransformPresentation()
        nextFixedStepDeltaTime = nil
        world.resetFixedStepClock()
        lastUpdateTime = nil
        lastDeltaTime = 0
    }

    /// Supplies one display interval before the native driver's clock is capped.
    /// Consumed by the next update, including a paused or priming frame.
    @_spi(Backend) public func setNextFixedStepDeltaTime(_ raw: TimeInterval) {
        nextFixedStepDeltaTime = raw
    }

    /// Seeds a replacement presentation driver from the scene's existing clock.
    /// Reading this does not advance simulation, actions, or physics.
    @_spi(Backend) public var presentationClockTime: TimeInterval? { lastUpdateTime }

    /// SpriteKit may step physics even when its timestamp is unchanged. A
    /// resumed viewport still delivers its zero-delta ECS/presentation frame,
    /// but keeps native bodies frozen until the next advancing clock tick.
    @_spi(Backend) public func withViewportPhysicsSuspended<T>(_ body: () -> T) -> T {
        let previous = viewportPhysicsSuspended
        viewportPhysicsSuspended = true
        worldSimulationDidChange(world)
        defer {
            viewportPhysicsSuspended = previous
            worldSimulationDidChange(world)
        }
        return body()
    }

    #if os(watchOS)
    // watchOS SKNode inherits NSObject, so its callbacks lack the main-actor
    // annotations inherited from UIResponder/NSResponder on other platforms.
    // SpriteKit delivers scene callbacks on the main thread; keep this bridge
    // synchronous so the ECS finishes each phase before SpriteKit continues.
    // The local reference bridges the non-Sendable native superclass only for
    // the duration of assumeIsolated's runtime-checked main-actor access.
    public nonisolated override func update(_ currentTime: TimeInterval) {
        nonisolated(unsafe) let renderer = self
        MainActor.assumeIsolated { renderer.updateFrame(currentTime) }
    }
    #else
    public override func update(_ currentTime: TimeInterval) { updateFrame(currentTime) }
    #endif

    private func updateFrame(_ currentTime: TimeInterval) {
        let profileStart = world.profiler.isRecording ? DispatchTime.now().uptimeNanoseconds : nil
        // A native driver may abandon a frame before didFinishUpdate (and
        // headless callers may supply only update). Explicitly retire our own
        // frame before opening another; never overwrite the world's ownership
        // marker while an unrelated backend frame is still unfinished.
        if let currentFrame {
            world.cancelFrame(currentFrame)
            self.currentFrame = nil
            if steppingThisFrame {
                steppingThisFrame = false
                worldSimulationDidChange(world)
            }
        }
        restoreFixedTransformPresentation()
        isUpdatingPresentation = true
        restoreRenderVisibility()
        let interval = lastUpdateTime.map { currentTime - $0 } ?? 0
        let fixedDeltaTime = nextFixedStepDeltaTime ?? interval
        profileFrame = profileStart == nil ? nil : world.profiler.beginRendererFrame(interval: fixedDeltaTime)
        profileUpdateFinishedClock = nil
        defer {
            if let token = profileFrame, let profileStart {
                let end = DispatchTime.now().uptimeNanoseconds
                world.profiler.recordRendererUpdate(token, duration: Double(end >= profileStart ? end - profileStart : 0) / 1_000_000_000)
                profileUpdateFinishedClock = end
            }
        }
        nextFixedStepDeltaTime = nil
        let deltaTime = min(interval, 1.0 / 15.0)
        lastUpdateTime = currentTime
        if pendingDebugStep && (!world.isPaused || !world.root.isActive) { cancelDebugStep() }
        let step = pendingDebugStep && world.isPaused && world.root.isActive && deltaTime.isFinite && deltaTime > 0
        if step && !debugStepPrimed {
            // SpriteKit rebases an action's clock on its first unpaused update.
            // Prime that clock at zero speed with physics frozen; the following
            // callback advances exactly one simulation/action/physics frame.
            debugStepPrimed = true
            worldSimulationDidChange(world)
            currentFrame = nil
        } else {
            currentFrame = world.beginFrame(deltaTime: deltaTime, debugStep: step, fixedDeltaTime: fixedDeltaTime)
        }
        steppingThisFrame = currentFrame?.isDebugStep == true
        if steppingThisFrame { pendingDebugStep = false; debugStepPrimed = false; worldSimulationDidChange(world) }
        lastDeltaTime = currentFrame?.deltaTime ?? 0
        simulationTime += lastDeltaTime
        recordDebugFrame(interval: interval, simulated: currentFrame != nil)
        flush()
    }

    /// Evaluates final constraints and cameras after actions, physics and presentation systems.
    #if os(watchOS)
    public nonisolated override func didFinishUpdate() {
        nonisolated(unsafe) let renderer = self
        MainActor.assumeIsolated { renderer.finishFrame() }
    }
    #else
    public override func didFinishUpdate() { finishFrame() }
    #endif

    private func finishFrame() {
        let profileToken = profileFrame
        let profileStart = profileToken.map { _ in DispatchTime.now().uptimeNanoseconds }
        profileFrame = nil; profileUpdateFinishedClock = nil
        defer {
            if let profileToken, let profileStart {
                sampleProfileWorkload(profileToken)
                let end = DispatchTime.now().uptimeNanoseconds
                world.profiler.finishRendererFrame(profileToken, duration: Double(end >= profileStart ? end - profileStart : 0) / 1_000_000_000)
            }
        }
        defer { isUpdatingPresentation = false }
        validateManipulations()
        if let currentFrame { world.finishFrame(currentFrame) }
        currentFrame = nil
        // Completions may enqueue more component writes or no-op transactions.
        // Drain them before capturing constraint input; bound reentrant user code.
        var passes = 0
        repeat { flush(); passes += 1 }
        while passes < 32 && (!dirty.isEmpty || !droppedTransactions.isEmpty || ActionTransaction.hasPendingSeals)
        let settled = dirty.isEmpty && droppedTransactions.isEmpty && !ActionTransaction.hasPendingSeals
        if steppingThisFrame || (!world.isPaused && world.timeScale > 0) {
            if settled {
                updateTransformConstraints(deltaTime: lastDeltaTime, allowPaused: steppingThisFrame)
                updateCameras(deltaTime: lastDeltaTime, time: simulationTime)
            } else {
                world.root.visit { entity in
                    if let component = entity.components[TransformConstraintComponent.self] {
                        constraintEvaluations[entity.id] = .init(statuses: component.constraints.map { _ in .pendingChanges })
                    }
                }
            }
        }
        flush()
        if settled { applyFixedTransformPresentation() }
        finishDebugFrame()
        do {
            let wasPublishing = isPublishingRenderUpdate
            isPublishingRenderUpdate = true
            defer { isPublishingRenderUpdate = wasPublishing }
            world.publish(RenderingEvents.DidUpdate(scene: world))
        }
        applyRenderVisibility(visibilityMask() ?? .all)
        applyBackgroundPresentation(camera: camera, size: size)
    }

    /// Constraints write only owned channels, keeping other animation targets and
    /// their native actions intact. Copy-back updates the binding cache too.
    func commitPresentedPose(_ pose: Transform, channels: Set<AnimationChannel>, entity: Entity) {
        restoreFixedTransformPresentation()
        guard let node = node(for: entity) else { return }
        var model = entity.transform
        var previous = applied[entity.id]?[Self.transformKey] as? Transform ?? model
        if channels.contains(.position) {
            model.translation = pose.translation; previous.translation = pose.translation
            node.position = CGPoint(x: CGFloat(pose.translation.x), y: CGFloat(pose.translation.y))
        }
        if channels.contains(.rotation) {
            model.rotation = pose.rotation; previous.rotation = pose.rotation; node.zRotation = CGFloat(pose.rotation)
        }
        entity._setWithoutNotifying(model)
        applied[entity.id, default: [:]][Self.transformKey] = previous
    }

    func commitScrollComponent(_ component: ScrollContainerComponent, entity: Entity) {
        entity._setWithoutNotifying(component)
    }

    /// Pushes pending component changes, resolves body connections, then lets
    /// transactions that started no actions complete.
    public func flush() {
        let preserveDisplayed = isPublishingRenderUpdate && !fixedPresentedPoses.isEmpty
        restoreFixedTransformPresentation()
        defer { if preserveDisplayed { applyFixedTransformPresentation() } }
        restoreRenderVisibility()
        validateManipulations()
        updateEntityCollections()
        if !dirty.isEmpty {
            let pending = dirty
            dirty.removeAll(keepingCapacity: true)
            for (id, types) in pending {
                guard let node = nodes[id], let entity = world.entity(withID: id) else { continue }
                for (type, changes) in types {
                    for change in changes {
                        apply(type, value: change.value, of: entity, to: node, transaction: change.transaction)
                    }
                }
            }
        }
        updateEntityLayoutAndScroll()
        synchronizePhysicsJoints()
        refreshLightingIfNeeded()
        if !droppedTransactions.isEmpty {
            let dropped = droppedTransactions
            droppedTransactions.removeAll()
            for transaction in dropped { transaction.endAction() }
        }
        ActionTransaction.sealPending()
    }

    private func apply(_ type: ObjectIdentifier, value: (any Component)?, of entity: Entity, to node: SKNode, transaction: ActionTransaction?) {
        guard let binding = bindings[type] else { return }
        let animator = Animator(renderer: self, entityID: entity.id, transaction: transaction)
        let old = applied[entity.id]?[type]
        binding.apply(value, old, Self.bindingRoot(type, node: node), animator)
        applied[entity.id, default: [:]][type] = value
        if type == Self.physicsKey {
            if node.physicsBody != nil { bodies.insert(entity.id) } else { bodies.remove(entity.id) }
        }
    }

    // MARK: Physics

    private static let physicsKey = ObjectIdentifier(PhysicsBodyComponent.self)
    private static let transformKey = ObjectIdentifier(Transform.self)

    /// Copies each dynamic body's position, rotation and velocity back into its entity,
    /// then publishes the contacts the step reported.
    #if os(watchOS)
    public nonisolated override func didSimulatePhysics() {
        nonisolated(unsafe) let renderer = self
        MainActor.assumeIsolated { renderer.finishPhysics() }
    }
    #else
    public override func didSimulatePhysics() { finishPhysics() }
    #endif

    private func finishPhysics() {
        if let token = profileFrame, let start = profileUpdateFinishedClock, currentFrame != nil, !viewportPhysicsSuspended {
            let end = DispatchTime.now().uptimeNanoseconds
            world.profiler.recordSpriteKitInterval(token, duration: Double(end >= start ? end - start : 0) / 1_000_000_000)
            profileUpdateFinishedClock = nil
        }
        restoreFixedTransformPresentation()
        guard !viewportPhysicsSuspended else { contacts.removeAll(); return }
        guard world.isDebugStepping || (!world.isPaused && world.timeScale > 0) else { contacts.removeAll(); return }
        for id in bodies { copyPhysicsResult(id) }
        publishContacts()
    }

    private func copyPhysicsResult(_ id: Entity.ID) {
        guard let node = nodes[id], let body = node.physicsBody, body.isDynamic,
              let entity = world.entity(withID: id)
        else { return }
        // A change made during the step (say, by a contact handler) wins over the simulation.
        let pending = dirty[id]
        if pending?[Self.transformKey] == nil {
            var transform = entity.transform
            transform.translation = [Float(node.position.x), Float(node.position.y)]
            transform.rotation = Float(node.zRotation)
            if transform != entity.transform {
                entity._setWithoutNotifying(transform)
                applied[id, default: [:]][Self.transformKey] = transform
            }
        }
        if pending?[Self.physicsKey] == nil, var physics = entity.components[PhysicsBodyComponent.self] {
            physics.velocity = [Float(body.velocity.dx), Float(body.velocity.dy)]
            physics.angularVelocity = Float(body.angularVelocity)
            if physics != entity.components[PhysicsBodyComponent.self] {
                entity._setWithoutNotifying(physics)
                applied[id, default: [:]][Self.physicsKey] = physics
            }
        }
    }

    /// Publishes the queued contacts, skipping any whose entities have left the world.
    func publishContacts() {
        guard !contacts.isEmpty else { return }
        let reported = contacts
        contacts.removeAll()
        for contact in reported {
            guard contact.a.isActive, contact.b.isActive,
                  contact.a.activationRevision == contact.revisionA, contact.b.activationRevision == contact.revisionB else { continue }
            switch contact.event {
            case let began as PhysicsEvents.ContactBegan:
                guard began.entityA.world === world, began.entityB.world === world else { continue }
                world.publish(began, from: [began.entityA, began.entityB])
            case let ended as PhysicsEvents.ContactEnded:
                guard ended.entityA.world === world, ended.entityB.world === world else { continue }
                world.publish(ended, from: [ended.entityA, ended.entityB])
            default:
                break
            }
        }
    }

    /// Queues a contact between two nodes for publishing after the step.
    func reportContact(between nodeA: SKNode?, and nodeB: SKNode?, began: Bool,
                       point: CGPoint = .zero, normal: CGVector = .zero, impulse: CGFloat = 0) {
        guard let nodeA, let nodeB,
              let idA = entityIDs[ObjectIdentifier(nodeA)], let idB = entityIDs[ObjectIdentifier(nodeB)],
              let a = world.entity(withID: idA), let b = world.entity(withID: idB), a.isActive, b.isActive
        else { return }
        let event: any Event
        if began {
            event = PhysicsEvents.ContactBegan(
                entityA: a, entityB: b,
                point: [Float(point.x), Float(point.y)],
                normal: [Float(normal.dx), Float(normal.dy)],
                impulse: Float(impulse)
            )
        } else {
            event = PhysicsEvents.ContactEnded(entityA: a, entityB: b)
        }
        contacts.append(QueuedContact(event: event, a: a, b: b, revisionA: a.activationRevision, revisionB: b.activationRevision))
    }

    // MARK: Running actions (used by Animator)

    func hasFixedInterpolationNativeConflict(_ node: SKNode, includingEntityChildren: Bool) -> Bool {
        if node.physicsBody != nil || node.hasActions()
            || node.constraints?.contains(where: { $0.enabled }) == true { return true }
        return node.children.contains { child in
            if !includingEntityChildren && entityIDs[ObjectIdentifier(child)] != nil { return false }
            return hasFixedInterpolationNativeConflict(child, includingEntityChildren: includingEntityChildren)
        }
    }

    private static let animationKeys: [AnimationChannel: String] = [
        .position: "transform.position", .rotation: "transform.rotation",
        .scale: "transform.scale"
    ]
    func isAnimationControlled(_ key: String, entityID: Entity.ID) -> Bool {
        let opacity = VisualOpacityTarget.allCases.first { $0.key == key }
        guard let channel = opacity == nil ? Self.animationKeys.first(where: { $0.value == key })?.key : .opacity else { return false }
        return world.entity(withID: entityID)?.components[PlaybackStorage.self]?.controllers.contains {
            guard let animation = $0 as? AnimationPlaybackController else { return false }
            return !animation.isTerminal && animation.resource.channels.contains(channel)
                && (opacity == nil || animation.baseline.opacityTarget == opacity)
        } ?? false
    }
    func cancelAnimationActions(_ channels: Set<AnimationChannel>, for entity: Entity, opacityTarget: VisualOpacityTarget?) {
        guard let node = node(for: entity) else { return }
        for channel in channels {
            guard let key = channel == .opacity ? opacityTarget?.key : Self.animationKeys[channel] else { continue }
            let target = channel == .opacity ? opacityTarget.flatMap { Self.contentRoot(node).childNode(withName: $0.nodeName) } : node
            if let target { cancelAction(key, entityID: entity.id, node: target) }
        }
    }

    func runAction(_ action: SKAction, key: String, entityID: Entity.ID, node: SKNode, transaction: ActionTransaction, finite: Bool) {
        nextToken += 1
        let token = nextToken
        if finite {
            transaction.beginAction()
            node.run(.sequence([action, .run { [weak self] in
                self?.actionFinished(key, entityID: entityID, token: token)
            }]), withKey: key)
        } else {
            node.run(action, withKey: key)
        }
        running[entityID, default: [:]][key] = RunningAction(token: token, transaction: finite ? transaction : nil)
    }

    func cancelAction(_ key: String, entityID: Entity.ID, node: SKNode) {
        guard let previous = running[entityID]?.removeValue(forKey: key) else { return }
        node.removeAction(forKey: key)
        previous.transaction?.endAction()
    }

    private func actionFinished(_ key: String, entityID: Entity.ID, token: Int) {
        guard let current = running[entityID]?[key], current.token == token else { return }
        running[entityID]?[key] = nil
        current.transaction?.endAction()
    }

    // MARK: Built-in bindings

    static let transformBinding = Binding<Transform>(
        apply: { new, old, node, animator in
            let t = new ?? .identity
            let position = CGPoint(x: CGFloat(t.translation.x), y: CGFloat(t.translation.y))
            let rotation = CGFloat(t.rotation)
            let scale = (x: CGFloat(t.scale.x), y: CGFloat(t.scale.y))

            if old?.translation != t.translation {
                let start = node.position
                animator.update("transform.position", on: node,
                    to: { .move(to: position, duration: $0) },
                    from: { .move(to: start, duration: $0) },
                    set: { node.position = position })
            }
            if old?.rotation != t.rotation {
                let start = node.zRotation
                animator.update("transform.rotation", on: node,
                    to: { .rotate(toAngle: rotation, duration: $0, shortestUnitArc: false) },
                    from: { .rotate(toAngle: start, duration: $0, shortestUnitArc: false) },
                    set: { node.zRotation = rotation })
            }
            if old?.scale != t.scale {
                let start = (x: node.xScale, y: node.yScale)
                animator.update("transform.scale", on: node,
                    to: { .scaleX(to: scale.x, y: scale.y, duration: $0) },
                    from: { .scaleX(to: start.x, y: start.y, duration: $0) },
                    set: { node.xScale = scale.x; node.yScale = scale.y })
            }
            if old?.zPosition != t.zPosition {
                node.zPosition = CGFloat(t.zPosition)
            }
        },
        present: { node, model in
            var t = model
            t.translation = [Float(node.position.x), Float(node.position.y)]
            t.rotation = Float(node.zRotation)
            t.scale = [Float(node.xScale), Float(node.yScale)]
            t.zPosition = Float(node.zPosition)
            return t
        }
    )

    static let spriteNodeName = "__sprite"
    static let spriteKeys = ["sprite.opacity", "sprite.size", "sprite.color"]

    static func makeTexture(_ image: SpriteImage) -> SKTexture? {
        let data = Data(image.pixels) as CFData
        guard let provider = CGDataProvider(data: data),
              let cgImage = CGImage(
                width: image.width, height: image.height,
                bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: image.width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                provider: provider, decode: nil, shouldInterpolate: image.smoothsScaling,
                intent: .defaultIntent
              )
        else { return nil }
        let texture = SKTexture(cgImage: cgImage)
        texture.filteringMode = image.smoothsScaling ? .linear : .nearest
        return texture
    }

    static let spriteBinding = Binding<SpriteComponent>(
        apply: { new, old, node, animator in
            let existing = node.childNode(withName: spriteNodeName) as? SKSpriteNode
            guard let sprite = new else {
                animator.renderer.removeBackgroundTiles(for: animator.entityID)
                if let existing {
                    for key in spriteKeys { animator.cancel(key, on: existing) }
                    existing.removeFromParent()
                }
                return
            }

            let spriteNode: SKSpriteNode
            var old = old
            if let existing {
                spriteNode = existing
            } else {
                spriteNode = SKSpriteNode()
                spriteNode.name = spriteNodeName
                node.addChild(spriteNode)
                old = nil   // a fresh node has none of the old values
            }

            let imageChanged = old == nil || old?.imageName != sprite.imageName || old?.image != sprite.image || old?.texture != sprite.texture
            if imageChanged {
                if let texture = sprite.texture {
                    spriteNode.texture = texture.nativeTexture
                } else if let image = sprite.image {
                    spriteNode.texture = makeTexture(image)
                } else {
                    spriteNode.texture = sprite.imageName.map { SKTexture(imageNamed: $0) }
                }
            }
            if old?.anchorPoint != sprite.anchorPoint {
                spriteNode.anchorPoint = CGPoint(x: CGFloat(sprite.anchorPoint.x), y: CGFloat(sprite.anchorPoint.y))
            }
            if sprite.material.apply(to: spriteNode, previous: old?.material,
                                     isActive: animator.renderer.world.entity(withID: animator.entityID)?.isActive ?? false) {
                animator.renderer.needsLightingRefresh = true
            }

            // A fresh sprite has nothing to animate from, so its first values are set directly.
            let animator = old == nil
                ? Animator(renderer: animator.renderer, entityID: animator.entityID, transaction: nil)
                : animator

            if old?.opacity != sprite.opacity {
                let alpha = CGFloat(sprite.opacity)
                let start = spriteNode.alpha
                animator.update("sprite.opacity", on: spriteNode,
                    to: { .fadeAlpha(to: alpha, duration: $0) },
                    from: { .fadeAlpha(to: start, duration: $0) },
                    set: { spriteNode.alpha = alpha })
            }
            if old?.color != sprite.color || old?.colorBlendFactor != sprite.colorBlendFactor {
                let color = SKColor(sprite.color)
                let blend = CGFloat(sprite.colorBlendFactor)
                let start = (spriteNode.color, spriteNode.colorBlendFactor)
                animator.update("sprite.color", on: spriteNode,
                    to: { .colorize(with: color, colorBlendFactor: blend, duration: $0) },
                    from: { .colorize(with: start.0, colorBlendFactor: start.1, duration: $0) },
                    set: { spriteNode.color = color; spriteNode.colorBlendFactor = blend })
            }
            let size = sprite.size.map { CGSize(width: CGFloat($0.x), height: CGFloat($0.y)) }
                ?? sprite.texture.map { CGSize(width: CGFloat($0.size.x), height: CGFloat($0.size.y)) }
                ?? spriteNode.texture?.size()
            if let size, old?.size != sprite.size || imageChanged {
                let start = spriteNode.size
                animator.update("sprite.size", on: spriteNode,
                    to: { .resize(toWidth: size.width, height: size.height, duration: $0) },
                    from: { .resize(toWidth: start.width, height: start.height, duration: $0) },
                    set: { spriteNode.size = size })
            }
        },
        present: { node, model in
            guard let spriteNode = node.childNode(withName: spriteNodeName) as? SKSpriteNode else { return model }
            var sprite = model
            sprite.opacity = Float(spriteNode.alpha)
            sprite.colorBlendFactor = Float(spriteNode.colorBlendFactor)
            if model.size != nil {
                sprite.size = [Float(spriteNode.size.width), Float(spriteNode.size.height)]
            }
            return sprite
        }
    )
}

// MARK: - WorldObserver

extension SpriteRenderer: WorldObserver {
    public func worldWillPublishEvent(_ world: World) {
        restoreRenderVisibility()
    }

    public func worldSimulationDidChange(_ world: World) {
        restoreFixedTransformPresentation()
        restoreRenderVisibility()
        let priming = debugStepPrimed && pendingDebugStep && world.isPaused && world.root.isEnabledInHierarchy
        let paused = (!world.isDebugStepping && !priming && (world.isPaused || world.timeScale == 0)) || !world.root.isEnabledInHierarchy
        node(for: world.root)?.isPaused = paused
        let rate = priming ? 0 : world.isDebugStepping ? 1 : world.timeScale
        node(for: world.root)?.speed = CGFloat(rate)
        physicsWorld.speed = paused || viewportPhysicsSuspended ? 0 : CGFloat(rate)
        let gravity = world.physics.gravity
        physicsWorld.gravity = CGVector(dx: CGFloat(gravity.x), dy: CGFloat(gravity.y))
        chooseCamera()
    }

    public func world(_ world: World, activationDidChange entity: Entity) {
        restoreFixedTransformPresentation()
        restoreRenderVisibility()
        validateManipulations()
        guard let node = nodes[entity.id] else { return }
        if !entity.isActive {
            copyPhysicsResult(entity.id)
            removePhysicsJoints(involving: [entity.id])
        }
        node.isHidden = !entity.isEnabledInHierarchy
        node.isPaused = !entity.isEnabledInHierarchy || (entity === world.root && !world.isDebugStepping && (world.isPaused || world.timeScale == 0))
        synchronizeLightingActivation(entity, node: node)
        applyPhysics(entity.components[PhysicsBodyComponent.self], previous: nil, entity: entity, node: node)
        if entity === world.root { worldSimulationDidChange(world) }
        chooseCamera()
    }

    /// A pool release is a new use of the entity, not an ordinary pause. Cancel
    /// old actions without delivering their completion into a later lease.
    func resetPooledPresentation(_ root: Entity, preparing: Bool = true) {
        restoreFixedTransformPresentation()
        root.visit { entity in
            constraintEvaluations[entity.id] = nil
            guard let node = nodes[entity.id] else { return }
            let pending = dirty.removeValue(forKey: entity.id) ?? [:]
            for change in pending.values.flatMap({ $0 }) { change.transaction?.cancelCompletion() }
            if let actions = running.removeValue(forKey: entity.id) {
                for action in actions.values {
                    action.transaction?.cancelCompletion()
                    action.transaction?.endAction()
                }
            }
            @MainActor func clear(_ node: SKNode) {
                node.removeAllActions()
                if let crop = node as? MaskCropNode { clear(crop.artwork) }
                for child in node.children where entityIDs[ObjectIdentifier(child)] == nil { clear(child) }
            }
            // Do not clear descendant entity nodes here; each is processed below.
            node.removeAllActions()
            for child in node.children where entityIDs[ObjectIdentifier(child)] == nil { clear(child) }
            // Also remove retired streams whose component was removed while
            // particles were still fading (their reserved name is already nil).
            for child in Self.contentRoot(node).children where child is SKEmitterNode {
                child.removeFromParent()
            }
            let keys = Set(applied[entity.id]?.keys.map { $0 } ?? []).union(entity.componentKeys)
            applied[entity.id] = nil
            for key in keys {
                if !preparing && (key == ObjectIdentifier(AudioComponent.self) || key == ObjectIdentifier(ParticleEmitterComponent.self)) { continue }
                apply(key, value: entity.component(forKey: key), of: entity, to: node, transaction: nil)
            }
        }
    }

    public func worldActiveCamera(_ world: World) -> Entity? { activeCamera }

    public func world(_ world: World, didAdd entity: Entity) {
        restoreFixedTransformPresentation()
        restoreRenderVisibility()
        validateManipulations()
        guard nodes[entity.id] == nil else { return }
        // A stable backing node can opt into compositing later without replacing
        // physics bodies, entity references, hierarchy links, or running actions.
        let node = SKEffectNode()
        node.shouldEnableEffects = false
        node.shouldRasterize = false
        node.shouldCenterFilter = false
        node.name = entity.name.isEmpty ? "entity-\(entity.id)" : entity.name
        nodes[entity.id] = node
        entityIDs[ObjectIdentifier(node)] = entity.id
        updateCameraMembership(entity)

        let parentNode: SKNode = entity.parent.flatMap { nodes[$0.id] } ?? self
        Self.childRoot(parentNode).addChild(node)
        node.isHidden = !entity.isEnabledInHierarchy
        node.isPaused = !entity.isEnabledInHierarchy

        // New nodes get every component set directly so nothing pops in a frame late
        // or animates in from the origin.
        for key in entity.componentKeys {
            apply(key, value: entity.component(forKey: key), of: entity, to: node, transaction: nil)
        }
        knownVisibility[entity.id] = entity.components[VisibilityComponent.self]
        knownInputTargets[entity.id] = entity.components[InputTargetComponent.self]
        knownAccessibility[entity.id] = entity.components[AccessibilityComponent.self]
        knownFocusGroups[entity.id] = entity.components[FocusGroupComponent.self]
        updateLayoutMembership(entity)
        updateCollectionMembership(entity)
        knownCameraVisibility[entity.id] = entity.components[CameraComponent.self].map { .init(mask: $0.cullingMask, active: $0.isActive) }
        updateBackgroundMembership(entity)
    }

    public func world(_ world: World, willRemove entity: Entity) {
        scrollCrops[entity.id] = nil
        collectionSources[entity.id] = nil
        layoutAndScrollOwners.remove(entity.id)
        restoreFixedTransformPresentation()
        restoreRenderVisibility()
        removeBackgroundTiles(for: entity.id)
        backgroundEntities.remove(entity.id)
        cancelManipulations(involving: entity)
        attachedDebugController?.removed(entity)
        // Cancellation handlers may edit components while the entity is still
        // attached. Clear policy caches after those callbacks, like dirty state.
        knownVisibility[entity.id] = nil
        knownCameraVisibility[entity.id] = nil
        visibilityRevisions[entity.id] = nil
        knownInputTargets[entity.id] = nil
        inputTargetRevisions[entity.id] = nil
        accessibilityRevisions[entity.id] = nil
        knownAccessibility[entity.id] = nil
        knownFocusGroups[entity.id] = nil; focusGroupRevisions[entity.id] = nil
        var subtree: Set<Entity.ID> = []
        entity.visit { subtree.insert($0.id) }
        removePhysicsJoints(involving: subtree)
        jointStatuses[entity.id] = nil
        constraintEvaluations[entity.id] = nil
        dirty[entity.id] = nil
        applied[entity.id] = nil
        bodies.remove(entity.id)
        cameraEntityIDs.remove(entity.id)
        physicsShapes[entity.id] = nil
        // Completions waiting on this entity's actions run at the next flush, not in the
        // middle of a removal.
        if let actions = running.removeValue(forKey: entity.id) {
            droppedTransactions.append(contentsOf: actions.values.compactMap(\.transaction))
        }
        if let node = nodes.removeValue(forKey: entity.id) {
            entityIDs[ObjectIdentifier(node)] = nil
            node.removeFromParent()
            if let camera, camera.inParentHierarchy(node) { chooseCamera() }
        }
    }

    public func world(
        _ world: World,
        entity: Entity,
        didChange componentType: any Component.Type,
        transaction: ActionTransaction?
    ) {
        if componentType == CameraComponent.self { updateCameraMembership(entity) }
        if componentType == Transform.self || componentType == TransformInterpolationComponent.self
            || componentType == PhysicsBodyComponent.self || componentType == CameraComponent.self
            || componentType == CharacterControllerComponent.self || componentType == TransformConstraintComponent.self
            || componentType == PlaybackStorage.self {
            // An unrelated edit during DidUpdate must not remove the displayed
            // poses later attachment/input subscribers are about to consume.
            restoreFixedTransformPresentation(affecting: entity,
                includingHierarchy: componentType != Transform.self && componentType != TransformInterpolationComponent.self)
        }
        restoreRenderVisibility()
        let key = ObjectIdentifier(componentType)
        if componentType == EntityLayoutComponent.self || componentType == ScrollContainerComponent.self {
            updateLayoutMembership(entity)
        }
        if componentType == EntityCollectionStorage.self || componentType == EntityCollectionComponent.self {
            updateCollectionMembership(entity)
        }
        if componentType == FocusGroupComponent.self {
            let next = entity.components[FocusGroupComponent.self]
            if knownFocusGroups[entity.id] != next {
                focusGroupRevisions[entity.id, default: 0] &+= 1
                knownFocusGroups[entity.id] = next
            }
        }
        if componentType == AccessibilityComponent.self {
            let next = entity.components[AccessibilityComponent.self]
            let old = knownAccessibility[entity.id]
            if next?.isHidden != old?.isHidden || next?.isEnabled != old?.isEnabled
                || next?.role != old?.role || next?.actions != old?.actions {
                accessibilityRevisions[entity.id, default: 0] &+= 1
            }
            knownAccessibility[entity.id] = next
        }
        if componentType == InputTargetComponent.self {
            let next = entity.components[InputTargetComponent.self]
            if next != knownInputTargets[entity.id] {
                inputTargetRevisions[entity.id, default: 0] &+= 1
                knownInputTargets[entity.id] = next
            }
        }
        if componentType == ParallaxComponent.self || componentType == RepeatingBackgroundComponent.self {
            updateBackgroundMembership(entity)
        }
        if componentType == TransformConstraintComponent.self { constraintEvaluations[entity.id] = nil }
        let value = entity.component(forKey: key)
        if let last = dirty[entity.id]?[key]?.last, last.transaction === transaction {
            dirty[entity.id]![key]![dirty[entity.id]![key]!.count - 1].value = value
        } else {
            dirty[entity.id, default: [:]][key, default: []].append(Change(transaction: transaction, value: value))
        }
        recordVisibilityChange(entity, type: componentType)
        validateManipulations()
    }

    public func world(_ world: World, presentationValueOf componentType: any Component.Type, for entity: Entity) -> (any Component)? {
        let key = ObjectIdentifier(componentType)
        guard let present = bindings[key]?.present,
              let node = nodes[entity.id],
              let model = entity.component(forKey: key)
        else { return nil }
        return present(Self.bindingRoot(key, node: node), model)
    }
}

// MARK: - SKPhysicsContactDelegate

// SpriteKit reports contacts on the main thread, during the simulation step.

extension SpriteRenderer: @preconcurrency SKPhysicsContactDelegate {
    public func didBegin(_ contact: SKPhysicsContact) {
        reportContact(between: contact.bodyA.node, and: contact.bodyB.node, began: true,
                      point: contact.contactPoint, normal: contact.contactNormal, impulse: contact.collisionImpulse)
    }

    public func didEnd(_ contact: SKPhysicsContact) {
        reportContact(between: contact.bodyA.node, and: contact.bodyB.node, began: false)
    }
}
