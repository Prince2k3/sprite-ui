import ECSCore
import Foundation
@_spi(Backend) import SpriteBackend

/// Pure selection over regions already filtered by the controller's group and viewport policy.
@MainActor
internal enum FocusNavigation {
    /// Orders valid frames by explicit order, reading position, and stable identity.
    static func ordered(_ regions: [InputFocusRegion]) -> [InputFocusRegion] {
        regions.filter { isValid($0.frame) }.sorted { lhs, rhs in
            let leftOrder = lhs.entity.components[InputTargetComponent.self]?.focusOrder ?? 0
            let rightOrder = rhs.entity.components[InputTargetComponent.self]?.focusOrder ?? 0
            if leftOrder != rightOrder { return leftOrder < rightOrder }
            if lhs.frame.minY != rhs.frame.minY { return lhs.frame.minY < rhs.frame.minY }
            if lhs.frame.minX != rhs.frame.minX { return lhs.frame.minX < rhs.frame.minX }
            if lhs.entity.id != rhs.entity.id { return lhs.entity.id < rhs.entity.id }
            return lhs.viewportID < rhs.viewportID
        }
    }

    static func destination(from current: EntityFocusSession.Key?, direction: EntityFocusDirection,
                            regions: [InputFocusRegion], wraps: Bool) -> EntityFocusSession.Key? {
        let regions = ordered(regions)
        guard !regions.isEmpty else { return nil }
        guard let current, let index = regions.firstIndex(where: { key($0) == current }) else {
            let initial = regions.first { $0.entity.components[InputTargetComponent.self]?.isDefaultFocus == true }
                ?? (direction == .previous ? regions[regions.count - 1] : regions[0])
            return key(initial)
        }

        switch direction {
        case .next:
            if index + 1 < regions.count { return key(regions[index + 1]) }
            return wraps ? key(regions[0]) : nil
        case .previous:
            if index > 0 { return key(regions[index - 1]) }
            return wraps ? key(regions[regions.count - 1]) : nil
        case .up, .down, .left, .right:
            break
        }

        let source = regions[index].frame
        let horizontal = direction == .left || direction == .right
        let sign: CGFloat = direction == .up || direction == .left ? -1 : 1
        let origin = horizontal ? source.midX : source.midY
        let perpendicularOrigin = horizontal ? source.midY : source.midX
        let candidates = regions.filter { key($0) != current }

        func overlaps(_ frame: CGRect) -> Bool {
            if horizontal { return frame.minY < source.maxY && frame.maxY > source.minY }
            return frame.minX < source.maxX && frame.maxX > source.minX
        }
        func forward(_ frame: CGRect) -> CGFloat {
            ((horizontal ? frame.midX : frame.midY) - origin) * sign
        }
        func score(_ frame: CGRect) -> CGFloat {
            let perpendicular = abs((horizontal ? frame.midY : frame.midX) - perpendicularOrigin)
            // Distance weighted by angular deviation: distance * (1 + 2 * sin(angle)).
            return hypot(forward(frame), perpendicular) + 2 * perpendicular
        }

        // `min` retains the first equal candidate, preserving the deterministic order above.
        let ahead = candidates.filter { forward($0.frame) > 0 }
        if let best = ahead.min(by: { lhs, rhs in
            let leftOverlap = overlaps(lhs.frame), rightOverlap = overlaps(rhs.frame)
            if leftOverlap != rightOverlap { return leftOverlap }
            return score(lhs.frame) < score(rhs.frame)
        }) { return key(best) }

        guard wraps else { return nil }
        // Stay in an overlapping row/column and restart at its opposite frame edge.
        let lane = candidates.filter { overlaps($0.frame) }
        let opposite = lane.min { lhs, rhs in
            func edge(_ frame: CGRect) -> CGFloat {
                if horizontal { return sign > 0 ? frame.minX : -frame.maxX }
                return sign > 0 ? frame.minY : -frame.maxY
            }
            let leftEdge = edge(lhs.frame), rightEdge = edge(rhs.frame)
            if leftEdge != rightEdge { return leftEdge < rightEdge }
            return score(lhs.frame) < score(rhs.frame)
        }
        return opposite.map { key($0) }
    }

    private static func key(_ region: InputFocusRegion) -> EntityFocusSession.Key {
        .init(entityID: region.entity.id, viewportID: region.viewportID)
    }

    private static func isValid(_ frame: CGRect) -> Bool {
        !frame.isNull && !frame.isInfinite && frame.size.width > 0 && frame.size.height > 0
            && [frame.origin.x, frame.origin.y, frame.size.width, frame.size.height,
                frame.minX, frame.minY, frame.maxX, frame.maxY, frame.midX, frame.midY].allSatisfy(\.isFinite)
    }
}
