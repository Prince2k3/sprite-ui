@testable import SpriteUIGameCenter
import Testing

@Suite struct GameCenterServiceSheetStateTests {
    @Test func nativeHandoffWaitsUntilTheSignInSheetFinishesDismissing() throws {
        var state = GameCenterServiceSheetState()
        state.update(.init(revision: 1, destination: .signIn))
        let id = try #require(state.cycle?.id)
        state.appeared(cycleID: id)
        state.update(nil)
        #expect(state.cycle?.isPresented == false)
        #expect(state.requestDismissal(cycleID: id) == nil)
        state.dismissed(cycleID: id)
        #expect(state.cycle == nil)
    }

    @Test func staleDismissalCannotCancelAReplacementSheet() throws {
        var state = GameCenterServiceSheetState()
        state.update(.init(revision: 1, destination: .setup))
        let oldID = try #require(state.cycle?.id)
        state.appeared(cycleID: oldID)
        state.update(.init(revision: 2, destination: .challenges))
        #expect(state.cycle?.request.revision == 1)
        #expect(state.requestDismissal(cycleID: oldID) == nil)
        state.dismissed(cycleID: oldID)
        let newID = try #require(state.cycle?.id)
        #expect(newID != oldID)
        #expect(state.cycle?.request.revision == 2)
        state.appeared(cycleID: newID)
        #expect(state.requestDismissal(cycleID: oldID) == nil)
        state.dismissed(cycleID: oldID)
        #expect(state.cycle?.id == newID)
        #expect(state.requestDismissal(cycleID: newID) == 2)
    }

    @Test func onlyTheLatestRequestOpensAfterDismissal() throws {
        var state = GameCenterServiceSheetState()
        state.update(.init(revision: 1, destination: .setup))
        let id = try #require(state.cycle?.id)
        state.appeared(cycleID: id)
        state.update(.init(revision: 2, destination: .challenges))
        state.update(.init(revision: 3, destination: .activities))
        state.dismissed(cycleID: id)
        #expect(state.cycle?.request.revision == 3)
        #expect(state.cycle?.request.destination == .activities)
    }

    @Test func userDismissalDoesNotReopenTheSameRequest() throws {
        var state = GameCenterServiceSheetState()
        state.update(.init(revision: 1, destination: .setup))
        let id = try #require(state.cycle?.id)
        state.appeared(cycleID: id)
        #expect(state.requestDismissal(cycleID: id) == 1)
        state.dismissed(cycleID: id)
        #expect(state.cycle == nil)
    }

    @Test func aSheetThatNeverAppearedCannotBlockTheNativeDashboard() throws {
        var state = GameCenterServiceSheetState()
        state.update(.init(revision: 1, destination: .signIn))
        let id = try #require(state.cycle?.id)
        state.update(nil)
        #expect(state.cycle == nil)
        state.appeared(cycleID: id)
        state.dismissed(cycleID: id)
        #expect(state.cycle == nil)
    }

    @Test func replacementBeforeAppearanceRetiresTheOldLifecycle() throws {
        var state = GameCenterServiceSheetState()
        state.update(.init(revision: 1, destination: .setup))
        let id = try #require(state.cycle?.id)
        state.update(.init(revision: 2, destination: .challenges))
        state.appeared(cycleID: id)
        state.dismissed(cycleID: id)
        #expect(state.cycle?.request.revision == 2)
        #expect(state.cycle?.isPresented == true)
    }
}
