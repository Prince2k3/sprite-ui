import ECSCore
import Foundation
import Testing

@Suite struct FocusNavigationMetadataTests {
    @Test func targetDefaultsPreserveExistingBehavior() {
        let target = InputTargetComponent()
        #expect(target.isEnabled)
        #expect(target.isFocusEnabled)
        #expect(target.focusOrder == 0)
        #expect(!target.isDefaultFocus)
    }

    @Test(arguments: [
        #"{"isEnabled":true}"#,
        #"{"isEnabled":true,"isFocusEnabled":true}"#,
        #"{"isEnabled":true,"focusOrder":null,"isDefaultFocus":null}"#,
    ])
    func legacyTargetsDecodeWithDefaultNavigationMetadata(_ json: String) throws {
        let target = try JSONDecoder().decode(InputTargetComponent.self, from: Data(json.utf8))
        #expect(target == InputTargetComponent())
    }

    @Test func targetMetadataRoundTripsWithoutChangingEnablement() throws {
        let target = InputTargetComponent(isEnabled: false, isFocusEnabled: false,
                                          focusOrder: -12, isDefaultFocus: true)
        let decoded = try JSONDecoder().decode(InputTargetComponent.self, from: JSONEncoder().encode(target))
        #expect(decoded == target)
        let legacy = try JSONDecoder().decode(InputTargetComponent.self,
            from: Data(#"{"isEnabled":false,"isFocusEnabled":false}"#.utf8))
        #expect(legacy == InputTargetComponent(isEnabled: false, isFocusEnabled: false))
    }

    @Test(arguments: [
        #"{"isEnabled":true,"focusOrder":"first"}"#,
        #"{"isEnabled":true,"isDefaultFocus":1}"#,
    ])
    func malformedMetadataDoesNotSilentlyDefault(_ json: String) {
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(InputTargetComponent.self, from: Data(json.utf8))
        }
    }

    @Test func groupDefaultsAndValueSemantics() throws {
        let group = FocusGroupComponent(id: "menu")
        #expect(group.id == "menu")
        #expect(group.isEnabled)
        #expect(!group.isModal)
        #expect(!group.wrapsNavigation)
        #expect(group.priority == 0)
        let configured = FocusGroupComponent(id: "dialog", isEnabled: false, isModal: true,
                                             wrapsNavigation: true, priority: 42)
        let decoded = try JSONDecoder().decode(FocusGroupComponent.self, from: JSONEncoder().encode(configured))
        #expect(decoded == configured)
        #expect(Set([group, decoded, configured]).count == 2)
        var copy = configured
        copy.priority = -1
        #expect(configured.priority == 42)
    }

    @MainActor @Test func groupsAndTargetMetadataAreBuiltInSnapshotComponents() throws {
        #expect(ComponentRegistry.isRegistered(FocusGroupComponent.self))
        #expect(ComponentRegistry.name(of: FocusGroupComponent.self) == "ECSCore.FocusGroupComponent")
        let group = FocusGroupComponent(id: "dialog", isModal: true, wrapsNavigation: true, priority: 7)
        let target = InputTargetComponent(focusOrder: 3, isDefaultFocus: true)
        let parent = Entity(components: group)
        parent.addChild(Entity(components: target))

        let snapshot = try JSONDecoder().decode(EntitySnapshot.self, from: JSONEncoder().encode(parent.snapshot()))
        #expect(snapshot[FocusGroupComponent.self] == group)
        #expect(snapshot.children.first?[InputTargetComponent.self] == target)
        let clone = snapshot.makeEntity()
        #expect(clone.components[FocusGroupComponent.self] == group)
        #expect(clone.children.first?.components[InputTargetComponent.self] == target)
    }

    @MainActor @Test func focusGroupsDoNotChangePointerInheritance() {
        let parent = Entity(components: InputTargetComponent(),
                            FocusGroupComponent(id: "disabled", isEnabled: false, isModal: true))
        let child = Entity(components: FocusGroupComponent(id: "nested", isModal: true))
        let grandchild = Entity()
        parent.addChild(child)
        child.addChild(grandchild)
        #expect(parent.isInputTarget && child.isInputTarget && grandchild.isInputTarget)
        child.components.set(InputTargetComponent(isEnabled: false))
        #expect(!child.isInputTarget && !grandchild.isInputTarget)
        #expect(!Entity(components: FocusGroupComponent(id: "standalone", isModal: true)).isInputTarget)
    }

    @Test(arguments: EntityFocusDirection.allCases)
    func directionsRoundTrip(_ direction: EntityFocusDirection) throws {
        let decoded = try JSONDecoder().decode(EntityFocusDirection.self, from: JSONEncoder().encode(direction))
        #expect(decoded == direction)
        #expect(EntityFocusDirection.allCases.count == 6)
    }

    @MainActor @Test func cancelRequestsCarryOptionalContextAndPublishAsEvents() {
        let empty = InputEvents.CancelRequested()
        #expect(empty.entity == nil && empty.group == nil && empty.viewportID == nil)
        let world = World()
        let group = Entity(components: FocusGroupComponent(id: "dialog", isModal: true))
        let target = Entity(components: InputTargetComponent())
        group.addChild(target)
        world.addEntity(group)
        var received: InputEvents.CancelRequested?
        let subscription = world.subscribe(to: InputEvents.CancelRequested.self) { received = $0 }
        world.publish(InputEvents.CancelRequested(entity: target, group: group, viewportID: "player-one"), from: target)
        #expect(received?.entity === target)
        #expect(received?.group === group)
        #expect(received?.viewportID == "player-one")
        withExtendedLifetime(subscription) {}
    }
}
