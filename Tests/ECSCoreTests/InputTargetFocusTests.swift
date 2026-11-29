import ECSCore
import Foundation
import Testing

@Suite struct InputTargetFocusTests {
    @Test func existingSnapshotsKeepDefaultFocusEligibility() throws {
        let value = try JSONDecoder().decode(InputTargetComponent.self, from: Data(#"{"isEnabled":true}"#.utf8))
        #expect(value.isEnabled && value.isFocusEnabled)
        let disabled = InputTargetComponent(isFocusEnabled: false)
        #expect(try JSONDecoder().decode(InputTargetComponent.self, from: JSONEncoder().encode(disabled)) == disabled)
    }
    @MainActor @Test func focusOptOutDoesNotChangePointerInheritance() {
        let parent = Entity(components: InputTargetComponent(isFocusEnabled: false))
        let child = Entity(); parent.addChild(child)
        #expect(parent.isInputTarget && child.isInputTarget)
    }
}
