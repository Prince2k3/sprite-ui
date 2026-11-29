import ECSCore
@testable import GameUI
import SpriteBackend
import SwiftUI
import Testing

@MainActor @Suite struct WatchInteractionTests {
    private let start = CGPoint(x: 50, y: 100)

    private func fixture() -> (GameHost, WatchManipulationInput, Entity) {
        let host = GameHost()
        host.renderer.size = CGSize(width: 200, height: 200)
        let entity = Entity(components: SpriteComponent(color: .red, size: [40, 40]),
                            InputTargetComponent(), ManipulationComponent(operations: .translation))
        entity.position = [-50, 0]
        host.world.addEntity(entity); host.renderer.flush()
        return (host, WatchManipulationInput(host: host), entity)
    }

    @Test func tapAndDragObserversShareOneContactInEitherCallbackOrder() throws {
        let (host, input, entity) = fixture()
        let tap = TargetedInputCapture<Void>(), drag = TargetedInputCapture<Int>()
        input.beginContact(at: start) // Outer targeted drag can arrive before probe.
        let id = try #require(input.contact?.id)
        input.change(start: start, location: start)
        input.beginContact(at: start)
        #expect(input.contact?.id == id && host.inputContacts.count == 1)
        #expect(drag.resolve(1, start: start, host: host, resolver: { $0 })?.entity === entity)
        input.finish() // Probe release can precede SwiftUI's Void-valued tap.
        input.finish(cancelled: true) // Successful probe's GestureState resets.
        #expect(tap.resolve((), start: nil, host: host, resolver: { $0 })?.entity === entity)
        #expect(drag.resolve(2, start: start, host: host, resolver: { $0 })?.entity === entity)
        #expect(input.session == nil && entity.position == [-50, 0])
        let old = try #require(host.inputContacts[id])
        input.beginContact(at: start)
        #expect(old.cancelled)
        #expect(input.contact?.id != id)
        input.finish(cancelled: true)
    }

    @Test func rapidVoidTapsEachResolveOnlyTheirOwnContact() {
        let (host, input, entity) = fixture()
        let tap = TargetedInputCapture<Void>()
        for _ in 0..<10 {
            input.change(start: start, location: start)
            input.finish(); input.finish(cancelled: true)
            #expect(tap.resolve((), start: nil, host: host, resolver: { $0 })?.entity === entity)
            tap.end()
        }
    }

    @Test func lateDragMappingCannotReopenTheProbeCompletedContact() throws {
        let (host, input, entity) = fixture()
        let time = Date()
        input.change(start: start, location: CGPoint(x: 70, y: 100), sampleTime: time)
        let original = try #require(input.contact)
        input.finish()
        input.beginContact(at: start, sampleTime: time) // Outer DragGesture maps after probe .onEnded.
        input.finish(cancelled: true)
        #expect(input.contact == nil && !original.cancelled && host.inputContacts.count == 1)
        #expect(TargetedInputCapture<Int>().resolve(1, start: start, host: host, resolver: { $0 })?.entity === entity)
        input.beginContact(at: CGPoint(x: 70, y: 100), sampleTime: time.addingTimeInterval(0.01))
        #expect(original.cancelled && input.contact?.id != original.id)
        input.finish(cancelled: true)
    }

    @Test func cancelledFinalSampleCannotBeRecapturedByLateOuterGesture() throws {
        let (host, input, _) = fixture()
        let time = Date()
        input.change(start: start, location: start, sampleTime: time)
        let contact = try #require(input.contact)
        input.cancel()
        let endTime = time.addingTimeInterval(0.1)
        input.change(start: start, location: start, sampleTime: endTime)
        input.finish()
        input.beginContact(at: start, sampleTime: endTime)
        #expect(contact.cancelled && input.contact == nil && host.inputContacts.count == 1)
        #expect(TargetedInputCapture<Void>().resolve((), start: nil, host: host, resolver: { $0 }) == nil)
    }

    @Test func inputRevisionAndInheritedOwnerChangesCannotReviveActiveOrCompletedContact() throws {
        for inherited in [false, true] {
            for lifted in [false, true] {
                let (host, input, entity) = fixture()
                let owner = Entity(components: InputTargetComponent())
                if inherited {
                    entity.components.remove(InputTargetComponent.self)
                    host.world.addEntity(owner); owner.addChild(entity)
                }
                input.change(start: start, location: start)
                let contact = try #require(input.contact)
                if lifted { input.finish() }
                let target = inherited ? owner : entity
                target.components[InputTargetComponent.self]?.isEnabled = false
                target.components[InputTargetComponent.self]?.isEnabled = true
                // No frame or probe sample between the edit and outer gesture map.
                #expect(!input.validateContact() && contact.cancelled)
                #expect(TargetedInputCapture<Void>().resolve((), start: nil, host: host, resolver: { $0 }) == nil)
                input.finish(cancelled: true)
            }
        }
    }

    @Test func hierarchyChangeBeforeDragThresholdCancelsInheritedInputCapture() throws {
        let (host, input, entity) = fixture()
        let first = Entity(components: InputTargetComponent()), second = Entity(components: InputTargetComponent())
        entity.components.remove(InputTargetComponent.self)
        host.world.addEntity(first); host.world.addEntity(second); first.addChild(entity)
        input.change(start: start, location: start)
        let contact = try #require(input.contact)
        second.addChild(entity)
        #expect(!input.validateContact() && contact.cancelled)
        input.change(start: start, location: CGPoint(x: 70, y: 100))
        #expect(input.session == nil)
        input.finish(cancelled: true)
    }

    @Test func appInactiveAndAbortedGestureCancelPendingTapAndActiveManipulation() throws {
        for dragging in [false, true] {
            for inactive in [false, true] {
                let (host, input, _) = fixture()
                input.change(start: start, location: dragging ? CGPoint(x: 70, y: 100) : start)
                let contact = try #require(input.contact)
                let session = input.session
                if inactive { host.setPresentationAppActive(false); input.validateContact() }
                else { input.finish(cancelled: true) } // Disappear/GestureState abort.
                #expect(contact.cancelled && session?.isActive != true)
                #expect(TargetedInputCapture<Void>().resolve((), start: nil, host: host, resolver: { $0 }) == nil)
            }
        }
    }

    @Test func reentrantBeginCancellationCannotLeakOrRestartBackendSession() {
        let (host, input, entity) = fixture()
        let token = host.world.subscribe(to: ManipulationEvents.Began.self) { _ in
            input.cancel()
            input.change(start: start, location: CGPoint(x: 90, y: 100))
        }
        input.change(start: start, location: CGPoint(x: 70, y: 100))
        #expect(input.session == nil && input.contact?.cancelled == true && entity.position == [-50, 0])
        input.finish(cancelled: true)
        withExtendedLifetime(token) {}
    }

    @Test func dragUsesBackendSessionAndDoesNotRotateOrScale() throws {
        let (host, input, entity) = fixture()
        entity.components[ManipulationComponent.self]?.operations = .all
        var began = 0, ended = 0
        let tokens = [
            host.world.subscribe(to: ManipulationEvents.Began.self) { _ in began += 1 },
            host.world.subscribe(to: ManipulationEvents.Ended.self) { _ in ended += 1 }
        ]
        input.change(start: start, location: CGPoint(x: 54, y: 100))
        #expect(input.session == nil && began == 0)
        input.change(start: start, location: CGPoint(x: 70, y: 90))
        let session = try #require(input.session)
        #expect(session.entity === entity && began == 1)
        #expect(entity.position == [-30, 10] && entity.rotation == 0 && entity.scale == [1, 1])
        input.change(start: start, location: CGPoint(x: 80, y: 80))
        #expect(input.session === session && entity.position == [-20, 20])
        input.finish()
        #expect(!session.isActive && ended == 1)
        withExtendedLifetime(tokens) {}
    }

    @Test func hostCancellationAndPauseCannotRestartAHeldPointer() throws {
        for pause in [false, true] {
            let (host, input, entity) = fixture()
            input.change(start: start, location: CGPoint(x: 70, y: 100))
            let session = try #require(input.session)
            if pause { host.world.isPaused = true; host.world.isPaused = false }
            else { host.cancelInputs() }
            input.change(start: start, location: CGPoint(x: 90, y: 100))
            #expect(!session.isActive && input.session == nil)
            #expect(entity.position == [-30, 0])
            #expect(TargetedInputCapture<Void>().resolve((), start: nil, host: host, resolver: { $0 }) == nil)
            input.finish(cancelled: true)
            let fresh = CGPoint(x: 70, y: 100)
            input.change(start: fresh, location: CGPoint(x: 80, y: 100))
            #expect(input.session?.isActive == true)
            input.finish()
        }
    }

    @Test func removalDisableAndLayoutChangesCancelWithoutAnotherSample() throws {
        for change in 0..<4 {
            let (host, input, entity) = fixture()
            input.change(start: start, location: CGPoint(x: 70, y: 100))
            let session = try #require(input.session)
            switch change {
            case 0: entity.isEnabled = false; entity.isEnabled = true
            case 1: entity.components[InputTargetComponent.self]?.isEnabled = false
            case 2: entity.removeFromParent()
            default: host.updateSurfaceGeometry(GameSurfaceGeometry(size: CGSize(width: 220, height: 200)))
            }
            host.renderer.didFinishUpdate()
            #expect(!session.isActive && input.contact?.cancelled == true)
            input.finish(cancelled: true)
        }
    }

    @Test func currentCameraReprojectsStationaryPointerOnExistingRenderEvent() throws {
        let (host, input, entity) = fixture()
        let camera = Entity(components: CameraComponent())
        host.world.addEntity(camera); host.renderer.flush()
        input.change(start: start, location: CGPoint(x: 70, y: 90))
        let session = try #require(input.session)
        camera.position = [30, 20]
        camera.components[CameraComponent.self]?.zoom = 2
        host.renderer.flush(); host.renderer.didFinishUpdate()
        let projected = try #require(host.renderer.viewPoint(from: entity.scenePosition))
        #expect(abs(projected.x - 70) < 0.001 && abs(projected.y - 90) < 0.001)
        #expect(input.session === session && session.isActive)
        input.finish()
    }

    @Test func disabledTranslationAndForegroundTargetsDoNotClickThrough() {
        for foreground in [false, true] {
            let (host, input, entity) = fixture()
            if foreground {
                let front = Entity(components: SpriteComponent(color: .blue, size: [40, 40]), InputTargetComponent())
                front.position = entity.position; front.transform.zPosition = 10
                host.world.addEntity(front)
            } else { entity.components[ManipulationComponent.self]?.operations = [.rotation, .scale] }
            host.renderer.flush()
            input.change(start: start, location: CGPoint(x: 70, y: 100))
            #expect(input.session == nil && entity.position == [-50, 0])
            #expect(TargetedInputCapture<Void>().resolve((), start: nil, host: host, resolver: { $0 }) != nil)
            input.finish()
        }
    }

    @Test func attachmentsAndDebugPanelBlockBothTargetedAndAutomaticInput() throws {
        for debugPanel in [false, true] {
            let (host, input, entity) = fixture()
            if debugPanel {
                let debug = SceneDebugController()
                host.configureDebugController(debug)
                host.reportDebugPanel(CGRect(x: 30, y: 80, width: 40, height: 40))
            } else {
                host.attachmentStore.configure(["button"])
                let anchor = try #require(host.content.attachments.entity(for: "button"))
                anchor.position = entity.position
                anchor.components[AttachmentComponent.self]?.isInteractive = true
                host.world.addEntity(anchor); host.renderer.flush(); host.attachmentStore.refresh()
                let projection = try #require(host.attachmentStore.presentations.first)
                host.attachmentStore.reportSize(CGSize(width: 40, height: 40), for: projection.id)
            }
            input.change(start: start, location: CGPoint(x: 70, y: 100))
            #expect(input.session == nil && entity.position == [-50, 0])
            #expect(TargetedInputCapture<Void>().resolve((), start: nil, host: host, resolver: { $0 }) == nil)
            input.finish(cancelled: true)
        }
    }

    @Test func publicModifiersAcceptWatchTapAndDragShapes() {
        let entity = Entity()
        _ = Color.clear
            .simultaneousGesture(TapGesture().targetedToEntity(entity).onEnded { _ in })
            .simultaneousGesture(DragGesture().targetedToEntity(entity).onChanged { _ in })
        _ = Color.clear.gesture(TapGesture().targetedToAnyEntity().onEnded { _ in })
        _ = Color.clear.highPriorityGesture(DragGesture().targetedToAnyEntity().onEnded { _ in })
    }
}
