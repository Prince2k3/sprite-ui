/// A sheet's lifecycle stays owned by its original request while dismissal is
/// in flight. Replacements wait; stale callbacks cannot consume the next cycle.
struct GameCenterServiceSheetState {
    struct Request: Equatable {
        let revision: UInt64
        let destination: GameCenterDestination
    }
    struct Cycle {
        let id: UInt64
        let request: Request
        var hasAppeared = false
        var isPresented = true
    }
    private(set) var cycle: Cycle?
    private var pending: Request?
    private var nextID: UInt64 = 0

    mutating func update(_ request: Request?) {
        pending = request
        guard var current = cycle else { openPending(); return }
        guard current.request != request else { return }
        if current.hasAppeared {
            current.isPresented = false
            cycle = current
        } else {
            cycle = nil
            openPending()
        }
    }

    mutating func appeared(cycleID: UInt64) {
        guard cycle?.id == cycleID else { return }
        cycle?.hasAppeared = true
    }

    mutating func requestDismissal(cycleID: UInt64) -> UInt64? {
        guard var current = cycle, current.id == cycleID, current.isPresented else { return nil }
        current.isPresented = false
        cycle = current
        if pending == current.request { pending = nil }
        return current.request.revision
    }

    mutating func dismissed(cycleID: UInt64) {
        guard let current = cycle, current.id == cycleID else { return }
        if pending == current.request { pending = nil }
        cycle = nil
        openPending()
    }

    private mutating func openPending() {
        guard let pending else { return }
        nextID &+= 1
        cycle = Cycle(id: nextID, request: pending)
    }
}
