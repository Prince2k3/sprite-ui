import ECSCore
import Foundation
@testable import SpriteBackend
import SpriteKit
import Testing

@MainActor @Suite struct ReducedMotionTests {
    private func particles(_ renderer: SpriteRenderer, _ entity: Entity) throws -> [SKEmitterNode] {
        let node = try #require(renderer.node(for: entity))
        return SpriteRenderer.contentRoot(node).children.compactMap { $0 as? SKEmitterNode }
    }

    @Test func settingsDefaultToFullMotionAndRoundTrip() throws {
        #expect(!GameAccessibilitySettings().reduceMotion)
        let settings = GameAccessibilitySettings(reduceMotion: true)
        let data = try JSONEncoder().encode(settings)
        #expect(try JSONDecoder().decode(GameAccessibilitySettings.self, from: data) == settings)
        #expect(Set([settings, settings, GameAccessibilitySettings()]).count == 2)
        #expect(!SpriteRenderer(world: World()).accessibilitySettings.reduceMotion)
    }

    @Test func shakeIsSuppressedWhileTraumaDecaysAndFollowingContinues() throws {
        let world = World()
        let renderer = SpriteRenderer(world: world)
        let target = Entity(name: "target")
        target.position = [40, 20]
        let camera = Entity(components: CameraComponent(
            target: .named("target"), smoothing: 0, trauma: 1, traumaDecay: 1, maxShake: 10))
        world.addEntity(target)
        world.addEntity(camera)
        renderer.accessibilitySettings.reduceMotion = true

        renderer.updateCameras(deltaTime: 0.25, time: 0.4)
        renderer.flush()
        #expect(camera.position == target.position)
        #expect(camera.components[CameraComponent.self]?.trauma == 0.75)
        #expect(try #require(renderer.camera).position == .zero)

        renderer.accessibilitySettings.reduceMotion = false
        renderer.updateCameras(deltaTime: 0.25, time: 0.8)
        let component = try #require(camera.components[CameraComponent.self])
        let expected = component.shakeOffset(at: 0.8)
        #expect(component.trauma == 0.5)
        #expect(expected != .zero)
        #expect(renderer.camera?.position == CGPoint(x: CGFloat(expected.x), y: CGFloat(expected.y)))
        #expect(camera.position == target.position)
    }

    @Test func enablingWhilePausedImmediatelyClearsEveryCameraWithoutDecayingTrauma() throws {
        let world = World()
        let renderer = SpriteRenderer(world: world)
        let cameras = (0..<2).map { _ in
            Entity(components: CameraComponent(trauma: 1, traumaDecay: 1))
        }
        for camera in cameras { world.addEntity(camera) }
        renderer.updateCameras(deltaTime: 0.25, time: 0.4)
        let nodes = try cameras.map { entity in
            try #require(renderer.node(for: entity)?.childNode(withName: SpriteRenderer.cameraNodeName))
        }
        #expect(nodes.allSatisfy { $0.position != .zero })
        cameras[1].isEnabled = false
        world.isPaused = true
        renderer.accessibilitySettings.reduceMotion = true
        #expect(nodes.allSatisfy { $0.position == .zero })
        #expect(cameras.allSatisfy { $0.components[CameraComponent.self]?.trauma == 0.75 })
        #expect(world.isPaused)
    }

    @Test func enablingClearsLiveParticlesAndResumesOnlyTheStream() throws {
        let world = World()
        let renderer = SpriteRenderer(world: world)
        let entity = Entity(components: ParticleEmitterComponent.smoke())
        world.addEntity(entity)
        entity.components[ParticleEmitterComponent.self]?.burst(8)
        renderer.flush()
        let previous = try particles(renderer, entity)
        #expect(previous.count == 2)

        world.isPaused = true
        renderer.accessibilitySettings.reduceMotion = true
        #expect(try particles(renderer, entity).isEmpty)
        #expect(previous.allSatisfy { $0.parent == nil && $0.particleBirthRate == 0 && !$0.hasActions() })
        #expect(entity.components[ParticleEmitterComponent.self]?.isEmitting == true)
        #expect(entity.components[ParticleEmitterComponent.self]?.burstCount == 8)

        entity.components[ParticleEmitterComponent.self]?.birthRate = 47
        entity.components[ParticleEmitterComponent.self]?.speed = 77
        entity.components[ParticleEmitterComponent.self]?.burst(12)
        renderer.flush()
        #expect(try particles(renderer, entity).isEmpty)
        renderer.accessibilitySettings.reduceMotion = false
        let resumed = try particles(renderer, entity)
        #expect(resumed.count == 1)
        let stream = try #require(resumed.first)
        #expect(stream.name == SpriteRenderer.emitterNodeName)
        #expect(stream.particleBirthRate == 47 && stream.particleSpeed == 77)
        #expect(world.isPaused)

        entity.components[ParticleEmitterComponent.self]?.burst(3)
        renderer.flush()
        let bursts = try particles(renderer, entity).filter { $0.name == SpriteRenderer.burstNodeName }
        #expect(bursts.map(\.numParticlesToEmit) == [3])
    }

    @Test func suppressedInitialAndUnflushedBurstsNeverReplay() throws {
        let world = World()
        let renderer = SpriteRenderer(world: world)
        renderer.accessibilitySettings.reduceMotion = true
        let entity = Entity.oneShot(particles: .sparks(), count: 6, at: .zero)
        world.addEntity(entity)
        #expect(try particles(renderer, entity).isEmpty)
        entity.components[ParticleEmitterComponent.self]?.burst(9)
        // Deliberately leave the burst pending when turning Reduce Motion off.
        renderer.accessibilitySettings.reduceMotion = false
        renderer.flush()
        #expect(try particles(renderer, entity).isEmpty)
        entity.components[ParticleEmitterComponent.self]?.speed = 55
        renderer.flush()
        #expect(try particles(renderer, entity).isEmpty)

        entity.components[ParticleEmitterComponent.self]?.burst(4)
        renderer.flush()
        #expect(try particles(renderer, entity).map(\.numParticlesToEmit) == [4])
    }

    @Test func completionQueuedBurstsStayConsumedAfterSuppressionEnds() throws {
        let world = World()
        let renderer = SpriteRenderer(world: world)
        let entity = Entity(components: ParticleEmitterComponent.sparks())
        world.addEntity(entity)
        renderer.accessibilitySettings.reduceMotion = true
        var completions = 0
        ActionTransaction.perform(nil, completion: {
            completions += 1
            #expect(renderer.accessibilitySettings.reduceMotion)
            // Distinct transactions retain both IDs in the pending dirty batch.
            ActionTransaction.perform(nil, completion: nil) {
                entity.components[ParticleEmitterComponent.self]?.burst(8)
            }
            ActionTransaction.perform(nil, completion: nil) {
                entity.components[ParticleEmitterComponent.self]?.burst(9)
            }
        }) {
            entity.components[ParticleEmitterComponent.self]?.speed = 55
        }

        renderer.accessibilitySettings.reduceMotion = false
        #expect(completions == 1)
        #expect(!renderer.accessibilitySettings.reduceMotion)
        #expect(try particles(renderer, entity).isEmpty)
        renderer.flush()
        #expect(try particles(renderer, entity).isEmpty)
        entity.components[ParticleEmitterComponent.self]?.speed = 66
        renderer.flush()
        #expect(try particles(renderer, entity).isEmpty)

        // A consumed ID must not suppress the same ID in a fresh emitter lifetime.
        entity.components[ParticleEmitterComponent.self] = nil
        renderer.flush()
        var fresh = ParticleEmitterComponent.sparks()
        fresh.burst(4)
        entity.components.set(fresh)
        renderer.flush()
        #expect(try particles(renderer, entity).map(\.numParticlesToEmit) == [4])

        entity.components[ParticleEmitterComponent.self]?.burst(4)
        renderer.flush()
        #expect(try particles(renderer, entity).map(\.numParticlesToEmit) == [4, 4])
    }

    @Test(arguments: [false, true])
    func reentrantPreferencesCoalesceWithoutDrainingCompletionChains(_ finalReduceMotion: Bool) throws {
        let world = World()
        let renderer = SpriteRenderer(world: world)
        let entity = Entity(components: ParticleEmitterComponent.smoke())
        world.addEntity(entity)
        renderer.accessibilitySettings.reduceMotion = true
        var firstCompletions = 0
        var deferredCompletions = 0
        ActionTransaction.perform(nil, completion: {
            firstCompletions += 1
            #expect(renderer.accessibilitySettings.reduceMotion)
            ActionTransaction.perform(nil, completion: { deferredCompletions += 1 }) {
                entity.components[ParticleEmitterComponent.self]?.burst(9)
            }
            renderer.accessibilitySettings = .init(reduceMotion: false)
            renderer.accessibilitySettings.reduceMotion = !finalReduceMotion
            renderer.accessibilitySettings.reduceMotion = finalReduceMotion
            #expect(deferredCompletions == 0)
            // Reads during the callback still see the active suppression policy.
            #expect(renderer.accessibilitySettings.reduceMotion)
        }) {}

        renderer.accessibilitySettings.reduceMotion = false
        #expect(firstCompletions == 1 && deferredCompletions == 0)
        #expect(renderer.accessibilitySettings.reduceMotion == finalReduceMotion)
        let resumed = try particles(renderer, entity)
        #expect(resumed.count == (finalReduceMotion ? 0 : 1))
        #expect(resumed.allSatisfy { $0.name == SpriteRenderer.emitterNodeName })

        renderer.flush()
        #expect(deferredCompletions == 1)
        #expect(try particles(renderer, entity).allSatisfy { $0.name == SpriteRenderer.emitterNodeName })
    }

    @Test func retiredStreamsAndMaskedAndRootEmittersAreSuppressed() throws {
        let world = World()
        let renderer = SpriteRenderer(world: world)
        let retired = Entity(components: ParticleEmitterComponent.smoke())
        let masked = Entity(components: MaskComponent(shape: .circle(radius: 20)),
                            ParticleEmitterComponent.smoke())
        world.addEntity(retired)
        world.addEntity(masked)
        world.root.components.set(ParticleEmitterComponent.smoke())
        renderer.flush()
        let retiring = try #require(particles(renderer, retired).first)
        retired.components[ParticleEmitterComponent.self] = nil
        renderer.flush()
        #expect(retiring.parent != nil && retiring.name == nil)
        #expect(try particles(renderer, masked).count == 1)
        #expect(try particles(renderer, world.root).count == 1)

        renderer.accessibilitySettings.reduceMotion = true
        #expect(retiring.parent == nil)
        #expect(try particles(renderer, masked).isEmpty)
        #expect(try particles(renderer, world.root).isEmpty)
        renderer.accessibilitySettings.reduceMotion = false
        #expect(try particles(renderer, retired).isEmpty)
        #expect(try particles(renderer, masked).count == 1)
        #expect(try particles(renderer, world.root).count == 1)
    }

    @Test func togglingDoesNotAdvanceLifetimeOrChangePhysicsAndClocks() throws {
        let world = World()
        world.timeScale = 0.5
        let renderer = SpriteRenderer(world: world)
        let entity = Entity(components: LifetimeComponent(2),
            PhysicsBodyComponent(shape: .circle(radius: 10), velocity: [5, 6]))
        world.addEntity(entity)
        let body = try #require(renderer.node(for: entity)?.physicsBody)
        let physics = world.physics
        let velocity = body.velocity
        let speed = renderer.speed
        let physicsSpeed = renderer.physicsWorld.speed

        renderer.accessibilitySettings.reduceMotion = true
        renderer.accessibilitySettings.reduceMotion = false
        #expect(entity.components[LifetimeComponent.self]?.remaining == 2)
        #expect(world.timeScale == 0.5 && !world.isPaused)
        #expect(world.physics == physics)
        #expect(renderer.speed == speed && renderer.physicsWorld.speed == physicsSpeed)
        #expect(renderer.node(for: entity)?.physicsBody === body)
        #expect(body.velocity == velocity)

        renderer.accessibilitySettings.reduceMotion = true
        world.update(deltaTime: 0.5)
        #expect(entity.components[LifetimeComponent.self]?.remaining == 1.75)
    }
}
