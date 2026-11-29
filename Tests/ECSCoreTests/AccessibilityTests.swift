import ECSCore
import Foundation
import Testing

@MainActor @Suite struct AccessibilityTests {
    @Test(arguments: [AccessibilityComponent.Role.text, .image, .button, .adjustable])
    func accessibilitySemanticsAreCodableAndAutomaticallyIncludedInSnapshots(
        _ role: AccessibilityComponent.Role
    ) throws {
        let semantics = AccessibilityComponent(label: "音量", value: "42%", hint: "Adjust volume",
            role: role, isHidden: true, isEnabled: false, isSelected: true, sortPriority: 7.5,
            actions: [.init(id: "reset", label: "Reset volume"), .init(id: "mute", label: "Mute")])
        let data = try JSONEncoder().encode(semantics)
        #expect(try JSONDecoder().decode(AccessibilityComponent.self, from: data) == semantics)

        let world = World()
        let parent = Entity(name: "Settings")
        let entity = Entity(name: "Volume", components: semantics)
        parent.addChild(entity); world.addEntity(parent)
        // No explicit registration: accessibility is a built-in snapshot component.
        let snapshot = try WorldSnapshot(data: world.snapshot().jsonData())
        let savedParent = try #require(snapshot.entities.first)
        let saved = try #require(savedParent.children.first)
        #expect(saved.id == entity.id)
        #expect(saved[AccessibilityComponent.self] == semantics)

        entity.components[AccessibilityComponent.self]?.value = "99%"
        world.restore(snapshot)
        let restored = try #require(world.entity(withID: entity.id))
        #expect(restored !== entity)
        #expect(entity.world == nil)
        #expect(restored.parent?.id == parent.id)
        #expect(restored.components[AccessibilityComponent.self] == semantics)
        let secondSnapshot = try WorldSnapshot(data: world.snapshot().jsonData())
        #expect(secondSnapshot.entities.first?.children.first?[AccessibilityComponent.self] == semantics)
    }
}
