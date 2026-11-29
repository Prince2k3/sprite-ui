import ECSCore
import Foundation
@testable import GameUI
@_spi(Backend) import SpriteBackend
import Testing

@MainActor @Suite struct FocusNavigationAlgorithmTests {
    private func region(_ x: CGFloat, _ y: CGFloat, width: CGFloat = 10, height: CGFloat = 10,
                        order: Int = 0, isDefault: Bool = false,
                        viewport: String = "main", entity: Entity? = nil) -> InputFocusRegion {
        let entity = entity ?? Entity(components: InputTargetComponent(focusOrder: order, isDefaultFocus: isDefault))
        let frame = CGRect(x: x, y: y, width: width, height: height)
        return InputFocusRegion(entity: entity, viewportID: viewport, frame: frame,
                                activationPoint: CGPoint(x: frame.midX, y: frame.midY))
    }

    private func key(_ region: InputFocusRegion) -> EntityFocusSession.Key {
        .init(entityID: region.entity.id, viewportID: region.viewportID)
    }

    @Test func orderingUsesMetadataThenReadingPositionThenIdentityAndViewport() {
        let earlierID = region(20, 20)
        let laterID = region(20, 20)
        let firstOrder = region(200, 200, order: -1)
        let lastOrder = region(-100, -100, order: 1)
        let top = region(100, 0)
        let left = region(0, 20)
        let paneA = region(20, 20, viewport: "a", entity: earlierID.entity)
        let shuffled = [lastOrder, laterID, earlierID, left, paneA, top, firstOrder]
        let expected = [firstOrder, top, left, paneA, earlierID, laterID].map(key) + [key(lastOrder)]
        #expect(FocusNavigation.ordered(shuffled).map(key) == expected)
        #expect(FocusNavigation.ordered(Array(shuffled.reversed())).map(key) == expected)
    }

    @Test(arguments: EntityFocusDirection.allCases)
    func initialFocusPrefersTheFirstOrderedDefault(_ direction: EntityFocusDirection) {
        let first = region(0, 0, order: -10)
        let preferred = region(100, 100, order: 2, isDefault: true)
        let laterDefault = region(0, 0, order: 3, isDefault: true)
        let regions = [laterDefault, preferred, first]
        #expect(FocusNavigation.destination(from: nil, direction: direction, regions: regions, wraps: false) == key(preferred))
    }

    @Test(arguments: EntityFocusDirection.allCases)
    func initialFocusWithoutDefaultAndStaleKeysUseOrderedEndpoints(_ direction: EntityFocusDirection) {
        let first = region(100, 100, order: -1)
        let last = region(0, 0, order: 1)
        let expected = key(direction == .previous ? last : first)
        let stale = key(region(20, 20))
        #expect(FocusNavigation.destination(from: nil, direction: direction, regions: [last, first], wraps: false) == expected)
        #expect(FocusNavigation.destination(from: stale, direction: direction, regions: [last, first], wraps: true) == expected)
    }

    @Test func sequentialNavigationHonorsOrderingAndWrapping() {
        let first = region(100, 100, order: -1)
        let middle = region(0, 0)
        let last = region(-100, -100, order: 1)
        let regions = [middle, last, first]
        #expect(FocusNavigation.destination(from: key(first), direction: .next, regions: regions, wraps: false) == key(middle))
        #expect(FocusNavigation.destination(from: key(last), direction: .previous, regions: regions, wraps: false) == key(middle))
        #expect(FocusNavigation.destination(from: key(first), direction: .previous, regions: regions, wraps: false) == nil)
        #expect(FocusNavigation.destination(from: key(last), direction: .next, regions: regions, wraps: false) == nil)
        #expect(FocusNavigation.destination(from: key(first), direction: .previous, regions: regions, wraps: true) == key(last))
        #expect(FocusNavigation.destination(from: key(last), direction: .next, regions: regions, wraps: true) == key(first))
    }

    @Test(arguments: [EntityFocusDirection.up, .down, .left, .right])
    func spatialNavigationUsesTopLeftCoordinatesAndForwardCenters(_ direction: EntityFocusDirection) {
        let source = region(100, 100)
        let up = region(100, 50), down = region(100, 150)
        let left = region(50, 100), right = region(150, 100)
        let expected: InputFocusRegion
        switch direction {
        case .up: expected = up
        case .down: expected = down
        case .left: expected = left
        default: expected = right
        }
        #expect(FocusNavigation.destination(from: key(source), direction: direction,
            regions: [source, right, left, down, up], wraps: false) == key(expected))
    }

    @Test func rectangleOverlapOutranksNearerDiagonalCenters() {
        let source = region(0, 0, width: 100, height: 100)
        let aligned = region(300, 90, width: 20, height: 20)
        let diagonal = region(105, 101)
        #expect(FocusNavigation.destination(from: key(source), direction: .right,
            regions: [diagonal, source, aligned], wraps: false) == key(aligned))
    }

    @Test func overlappingRectanglesCanNavigateWhenTheirCentersAreForward() {
        let source = region(0, 0, width: 100, height: 100)
        let overlapping = region(20, 0, width: 100, height: 100)
        let farther = region(200, 0)
        #expect(FocusNavigation.destination(from: key(source), direction: .right,
            regions: [farther, source, overlapping], wraps: false) == key(overlapping))
    }

    @Test func scoringBalancesDistanceAndAngleWithinTheSameOverlapClass() {
        let source = region(0, 0)
        let nearerDiagonal = region(20, 30)
        let straighter = region(60, 12)
        #expect(FocusNavigation.destination(from: key(source), direction: .right,
            regions: [nearerDiagonal, source, straighter], wraps: false) == key(straighter))
        let nearby = region(20, 12)
        #expect(FocusNavigation.destination(from: key(source), direction: .right,
            regions: [straighter, source, nearby], wraps: false) == key(nearby))
    }

    @Test func equalSpatialScoresUseDeterministicOrdering() {
        let source = region(0, 0)
        let earlierID = region(50, 0)
        let laterID = region(50, 0)
        let regions = [laterID, source, earlierID]
        #expect(FocusNavigation.destination(from: key(source), direction: .right, regions: regions, wraps: false) == key(earlierID))
        #expect(FocusNavigation.destination(from: key(source), direction: .right, regions: Array(regions.reversed()), wraps: false) == key(earlierID))
        laterID.entity.components[InputTargetComponent.self]?.focusOrder = -1
        #expect(FocusNavigation.destination(from: key(source), direction: .right, regions: regions, wraps: false) == key(laterID))
    }

    @Test func symmetricSpatialTiesUseReadingPositionThenViewportIdentity() {
        let source = region(0, 50)
        let above = region(50, 30)
        let below = region(50, 70)
        let otherPane = region(50, 30, viewport: "a", entity: above.entity)
        #expect(FocusNavigation.destination(from: key(source), direction: .right,
            regions: [below, source, above], wraps: false) == key(above))
        #expect(FocusNavigation.destination(from: key(source), direction: .right,
            regions: [above, source, otherPane], wraps: false) == key(otherPane))
    }

    @Test func coincidentCentersAreOutsideTheForwardHemisphere() {
        let source = region(0, 0, width: 100, height: 100)
        let sameCenter = region(-50, -50, width: 200, height: 200)
        #expect(FocusNavigation.destination(from: key(source), direction: .right,
            regions: [source, sameCenter], wraps: false) == nil)
    }

    @Test(arguments: [EntityFocusDirection.up, .down, .left, .right])
    func directionalWrappingChoosesTheOppositeEdgeInTheAlignmentLane(_ direction: EntityFocusDirection) {
        let horizontal = direction == .left || direction == .right
        let positive = direction == .right || direction == .down
        let source = region(horizontal && positive ? 100 : 0, !horizontal && positive ? 100 : 0)
        let opposite = region(horizontal && !positive ? 100 : 0, !horizontal && !positive ? 100 : 0)
        let middle = region(horizontal ? 50 : 0, horizontal ? 0 : 50)
        let offLane = region(horizontal ? (positive ? -100 : 200) : 50,
                             horizontal ? 50 : (positive ? -100 : 200))
        let regions = [middle, offLane, source, opposite]
        #expect(FocusNavigation.destination(from: key(source), direction: direction, regions: regions, wraps: false) == nil)
        #expect(FocusNavigation.destination(from: key(source), direction: direction, regions: regions, wraps: true) == key(opposite))
    }

    @Test func wrappingRequiresAnOverlappingLaneAndDoesNotOverrideForwardMoves() {
        let source = region(100, 0)
        let offLane = region(0, 50)
        #expect(FocusNavigation.destination(from: key(source), direction: .right,
            regions: [source, offLane], wraps: true) == nil)
        let aheadDiagonal = region(150, 50)
        let opposite = region(0, 0)
        #expect(FocusNavigation.destination(from: key(source), direction: .right,
            regions: [opposite, source, aheadDiagonal], wraps: true) == key(aheadDiagonal))
    }

    @Test func wrappingUsesRectangleEdgesRatherThanCenters() {
        let source = region(300, 0)
        let widest = region(0, 0, width: 200)
        let nearerCenterToEdge = region(20, 0)
        let touchingLane = region(-100, 10)
        #expect(FocusNavigation.destination(from: key(source), direction: .right,
            regions: [source, nearerCenterToEdge, widest, touchingLane], wraps: true) == key(widest))
        #expect(FocusNavigation.destination(from: key(source), direction: .right,
            regions: [source, touchingLane], wraps: true) == nil)
    }

    @Test func viewportIdentityIsPreservedAndControllerFilteringPreventsPaneHops() {
        let source = region(0, 0, viewport: "one")
        let mirror = region(20, 0, viewport: "two", entity: source.entity)
        let destination = region(100, 0, viewport: "one")
        let regions = [mirror, destination, source]
        #expect(FocusNavigation.ordered(regions).map(key).contains(key(mirror)))
        let filtered = regions.filter { $0.viewportID == source.viewportID }
        #expect(FocusNavigation.destination(from: key(source), direction: .right, regions: filtered, wraps: false) == key(destination))
        #expect(FocusNavigation.destination(from: key(source), direction: .next, regions: filtered, wraps: false) == key(destination))
    }

    @Test func invalidFramesAreExcludedFromOrderingDefaultsAndDestinations() {
        let entity = Entity(components: InputTargetComponent(focusOrder: -100, isDefaultFocus: true))
        let invalidFrames: [CGRect] = [
            .null, .infinite, .zero,
            CGRect(x: 0, y: 0, width: 0, height: 10),
            CGRect(x: 0, y: 0, width: -10, height: 10),
            CGRect(x: 0, y: 0, width: 10, height: -10),
            CGRect(x: CGFloat.nan, y: 0, width: 10, height: 10),
            CGRect(x: 0, y: CGFloat.infinity, width: 10, height: 10),
            CGRect(x: 0, y: 0, width: CGFloat.nan, height: 10),
        ]
        let invalid = invalidFrames.enumerated().map { index, frame in
            InputFocusRegion(entity: entity, viewportID: "invalid-\(index)", frame: frame, activationPoint: .zero)
        }
        let source = region(0, 0), next = region(20, 0)
        let regions = invalid + [next, source]
        #expect(FocusNavigation.ordered(regions).map(key) == [key(source), key(next)])
        #expect(FocusNavigation.destination(from: nil, direction: .next, regions: regions, wraps: false) == key(source))
        #expect(FocusNavigation.destination(from: key(source), direction: .right, regions: regions, wraps: false) == key(next))
        #expect(FocusNavigation.destination(from: key(invalid[0]), direction: .previous, regions: regions, wraps: false) == key(next))
        #expect(FocusNavigation.destination(from: nil, direction: .next, regions: invalid, wraps: true) == nil)
    }

    @Test(arguments: EntityFocusDirection.allCases)
    func emptyAndSingleRegionNavigation(_ direction: EntityFocusDirection) {
        #expect(FocusNavigation.destination(from: nil, direction: direction, regions: [], wraps: true) == nil)
        let single = region(0, 0)
        #expect(FocusNavigation.destination(from: nil, direction: direction, regions: [single], wraps: false) == key(single))
        #expect(FocusNavigation.destination(from: key(single), direction: direction, regions: [single], wraps: false) == nil)
        let expected = direction == .next || direction == .previous ? key(single) : nil
        #expect(FocusNavigation.destination(from: key(single), direction: direction, regions: [single], wraps: true) == expected)
    }
}
