@_spi(Backend) import ECSCore
@_spi(Backend) import SpriteBackend
import Foundation

/// The watch's single point contact, also usable without a native surface in tests.
/// SwiftUI owns recognition; SpriteKit owns the frame loop and manipulation pose.
@MainActor
final class WatchManipulationInput {
    weak var host: GameHost?
    private(set) var contact: InputContact?
    private(set) var session: ManipulationSession?
    private var completedContact: InputContact?
    private var sampleTime: Date?
    private var completedSampleTime: Date?
    private var initialScenePoint = SIMD2<Float>.zero
    private var location = CGPoint.zero
    private var surface = GameSurfaceGeometry(size: .zero)
    private var frame = CGRect.zero
    private var rendererSize = CGSize.zero
    private struct InputTargetStamp: Equatable {
        let entity: ObjectIdentifier
        let activation: UInt64
        let configuration: UInt64?
    }
    private var inputStamp: [InputTargetStamp] = []
    private var attemptedManipulation = false
    private var isBeginning = false
    private var isApplyingSample = false
    private var isCancelling = false
    private var generation: UInt64 = 0
    private var subscriptions: [EventSubscription] = []

    init(host: GameHost) {
        self.host = host
        subscriptions = [
            host.world.subscribe(to: RenderingEvents.DidUpdate.self) { [weak self] _ in
                self?.refreshCapture()
            },
            host.world.subscribe(to: WorldEvents.SimulationDidChange.self) { [weak self] _ in
                self?.validateContact()
            },
            host.world.subscribe(to: WorldEvents.DidChangeEntityActivation.self) { [weak self] _ in
                self?.validateContact()
            },
            host.world.subscribe(to: WorldEvents.WillRemoveEntity.self) { [weak self] event in
                guard let self, let hit = contact?.hit else { return }
                if hit === event.entity || hit.isDescendant(of: event.entity) { cancel() }
            },
            host.world.subscribe(to: VisibilityEvents.DidChange.self) { [weak self] event in
                guard let self, let host = self.host, let contact else { return }
                if let hit = contact.hit,
                   event.excludes(hit, inViewport: contact.viewportID, renderer: host.renderer) {
                    cancel()
                } else if let target = session?.entity,
                          event.excludes(target, inViewport: contact.viewportID, renderer: host.renderer) {
                    cancel()
                } else { validateContact() }
            },
            host.world.subscribe(to: ComponentEvents.DidAdd.self) { [weak self] _ in
                self?.validateContact()
            },
            host.world.subscribe(to: ComponentEvents.WillRemove.self) { [weak self] event in
                guard let self, let hit = contact?.hit else { return }
                if event.entity === hit,
                   event.componentType == InputTargetComponent.self || event.componentType == CollisionComponent.self {
                    cancel()
                } else { validateContact() }
            },
            host.world.subscribe(to: GameSurfaceEvents.DidChange.self) { [weak self] _ in
                self?.validateContact()
            }
        ]
    }

    /// Called by both the host probe and a targeted DragGesture's first sample.
    /// Their callback ordering cannot create two contacts for the same pointer.
    func beginContact(at start: CGPoint, sampleTime: Date? = nil) {
        // A targeted gesture may map the final sample after the probe has lifted.
        // That sample still belongs to the completed contact, not a new pointer.
        if let sampleTime, let completedSampleTime, sampleTime <= completedSampleTime { return }
        guard contact == nil, !isCancelling, !isBeginning, !isApplyingSample, let host,
              !host.isCancellingInputs else { return }
        // Void-valued TapGesture has no point. Only this watch contact may be
        // considered, even when two taps finish within the recent-contact window.
        completedContact?.cancelled = true
        completedContact = nil
        self.sampleTime = sampleTime
        surface = host.surfaceState.geometry; frame = host.viewFrame
        rendererSize = host.renderer.size
        location = start; attemptedManipulation = false
        let allowed = acceptsInput && start.x.isFinite && start.y.isFinite &&
            CGRect(origin: .zero, size: rendererSize).contains(start)
        let id = host.beginInput(at: start, sceneTargetAllowed: allowed)
        contact = host.inputContacts[id]
        if let viewport = host.renderer.viewport(at: start) {
            contact?.viewportLatch = InputViewportLatch(viewport: viewport, renderer: host.renderer)
        }
        inputStamp = contact?.hit.map(stamp) ?? []
        if !allowed { contact?.cancelled = true }
    }

    /// One pointer can translate. Rotation and scale remain programmatic on watch.
    func change(start: CGPoint, location: CGPoint, sampleTime: Date? = nil) {
        guard !isBeginning, !isApplyingSample, !isCancelling else { return }
        beginContact(at: start, sampleTime: sampleTime)
        if let sampleTime { self.sampleTime = max(self.sampleTime ?? sampleTime, sampleTime) }
        guard validateContact(), let contact, let host,
              location.x.isFinite, location.y.isFinite else { return }
        self.location = location
        if session == nil, !attemptedManipulation,
           hypot(location.x - contact.start.x, location.y - contact.start.y) >= 10 {
            attemptedManipulation = true
            guard let scene = host.inputScenePoint(fromView: contact.start, viewportID: contact.viewportID),
                  host.renderer.inputTarget(at: CGPoint(x: CGFloat(scene.x), y: CGFloat(scene.y)),
                                            inViewport: contact.viewportID) === contact.hit else { return }
            let revision = generation
            isBeginning = true
            let created = host.renderer.beginManipulation(at: scene, operations: .translation,
                                                          inViewport: contact.viewportID)
            isBeginning = false
            guard revision == generation, validateContact(), let created, created.isActive else {
                created?.cancel(); return
            }
            initialScenePoint = scene
            session = created
        }
        refreshCapture()
    }

    /// Reproject the held point after the existing renderer frame settles a camera.
    /// No timer or extra World.update is introduced.
    @discardableResult
    func refreshCapture() -> Bool {
        guard !isBeginning, !isApplyingSample, !isCancelling, validateContact(),
              let session, let contact, let host else { return false }
        guard session.isActive,
              let scene = host.inputScenePoint(fromView: location, viewportID: contact.viewportID) else {
            cancel(); return false
        }
        isApplyingSample = true
        let changed = session.update(translation: scene - initialScenePoint)
        isApplyingSample = false
        if self.session === session, !session.isActive { cancel() }
        return changed
    }

    /// A successful lift stays available briefly for a Void-valued TapGesture.
    func finish(cancelled: Bool = false) {
        guard contact != nil, !isBeginning, !isApplyingSample, !isCancelling else { return }
        if cancelled || !validateContact() { cancel() }
        let ended = session
        let contact = contact
        session = nil; self.contact = nil
        attemptedManipulation = false
        completedContact = contact
        completedSampleTime = sampleTime
        if let contact { host?.endInput(contact.id, cancelled: cancelled || contact.cancelled) }
        ended?.end()
    }

    /// Keep a cancelled pointer latched until lift/reset. A still-held finger must
    /// never start another session after a pause, visibility change or host cancel.
    func cancel() {
        guard !isCancelling else { return }
        isCancelling = true
        generation &+= 1
        let cancelled = session
        session = nil
        contact?.cancelled = true
        completedContact?.cancelled = true
        if let contact { host?.endInput(contact.id, cancelled: true) }
        cancelled?.cancel()
        isCancelling = false
    }

    private var acceptsInput: Bool {
        guard let host else { return false }
        return host.isPresentationActive && !host.world.isPaused && host.world.timeScale > 0 &&
            host.world.root.isActive && !host.isCancellingInputs && !host.isDebugPicking &&
            !host.levelInputBlocked && host.attachmentStore.acceptsInput
    }

    @discardableResult
    func validateContact() -> Bool {
        guard let contact = contact ?? completedContact else { return false }
        guard let host, acceptsInput, !contact.cancelled,
              host.inputContacts[contact.id] === contact,
              host.renderer.size == rendererSize, host.viewFrame == frame,
              host.surfaceState.geometry.size == surface.size,
              host.surfaceState.geometry.safeBounds == surface.safeBounds,
              host.surfaceState.geometry.usableRegions() == surface.usableRegions(),
              contact.hasValidViewport(in: host),
              let hit = contact.hit, hit.world === host.world, hit.isInputTarget,
              hit.activationRevision == contact.activationRevision,
              stamp(hit) == inputStamp,
              hit.components[CollisionComponent.self]?.isEnabled != false,
              !host.attachmentStore.blocksInput(at: contact.start), !host.debugBlocksInput(at: contact.start),
              session.map({ $0.isActive && host.renderer.isVisible($0.entity, inViewport: contact.viewportID) }) ?? true else {
            cancel(); return false
        }
        return true
    }

    private func stamp(_ hit: Entity) -> [InputTargetStamp] {
        guard let host else { return [] }
        var result: [InputTargetStamp] = []
        var current: Entity? = hit
        while let entity = current {
            result.append(InputTargetStamp(entity: ObjectIdentifier(entity), activation: entity.activationRevision,
                                           configuration: host.renderer.inputTargetRevision(of: entity)))
            current = entity.parent
        }
        return result
    }
}
