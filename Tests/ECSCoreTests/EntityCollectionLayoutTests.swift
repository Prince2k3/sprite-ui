import ECSCore
import Foundation
import Testing

@Suite struct EntityCollectionLayoutTests {
    @Test func defaultsAndConfigurationHaveValueSemantics() throws {
        let layout = EntityCollectionLayout()
        #expect(layout.arrangement == .column)
        #expect(layout.itemSize == [80, 44])
        #expect(layout.spacing == [8, 8])
        #expect(layout.padding == 0)
        let component = EntityCollectionComponent()
        #expect(component.layout == layout)
        #expect(component.overscan == 1)
        #expect(component.isEnabled)
        var copy = component
        copy.layout.arrangement = .grid(columns: 3)
        copy.layout.itemSize = [12, 18]
        copy.layout.spacing = [2, 4]
        copy.layout.padding = 6
        copy.overscan = 3
        copy.isEnabled = false
        #expect(component.layout == layout)
        for value in [component, copy] {
            let decoded = try JSONDecoder().decode(EntityCollectionComponent.self,
                from: JSONEncoder().encode(value))
            #expect(decoded == value)
            #expect(Set([value, decoded]).count == 1)
        }
        #expect(EntityCollectionComponent(layout: copy.layout, overscan: 3, isEnabled: false) == copy)
        for arrangement: EntityLayoutComponent.Arrangement in [.row, .column, .grid(columns: 4)] {
            let value = EntityCollectionLayout(arrangement: arrangement, itemSize: [11, 7],
                spacing: [2, 3], padding: 5)
            let decoded = try JSONDecoder().decode(EntityCollectionLayout.self,
                from: JSONEncoder().encode(value))
            #expect(decoded == value)
            #expect(Set([value, decoded]).count == 1)
        }
    }

    @Test func uniformGeometryMatchesExistingCenteredLayout() throws {
        let arrangements: [EntityLayoutComponent.Arrangement] = [
            .row, .column, .grid(columns: 1), .grid(columns: 3), .grid(columns: .max),
        ]
        for arrangement in arrangements {
            for count in [1, 2, 7, 15] {
                let layout = EntityCollectionLayout(arrangement: arrangement, itemSize: [20, 10],
                    spacing: [4, 6], padding: 2)
                let existing = EntityLayoutComponent(arrangement: arrangement, itemSize: layout.itemSize,
                    spacing: layout.spacing, padding: layout.padding)
                let sizes = Array(repeating: layout.itemSize, count: count)
                #expect(layout.contentSize(itemCount: count) == existing.contentSize(for: sizes))
                let placements = existing.placements(for: sizes)
                let bounds = try #require(layout.contentSize(itemCount: count))
                for index in 0..<count {
                    #expect(layout.position(at: index, itemCount: count) == placements[index])
                    let origin = try #require(layout.itemOrigin(at: index, itemCount: count))
                    #expect(origin.x + 10 - bounds.x / 2 == placements[index].x)
                    #expect(bounds.y / 2 - origin.y - 5 == placements[index].y)
                }
            }
        }
    }

    @Test func emptyAndInvalidIndicesAreDefined() {
        let layout = EntityCollectionLayout(padding: 10)
        #expect(layout.contentSize(itemCount: 0) == .zero)
        #expect(layout.position(at: 0, itemCount: 0) == nil)
        #expect(layout.itemOrigin(at: 0, itemCount: 0) == nil)
        #expect(layout.visibleIndices(itemCount: 0, viewportSize: [100, 100], offset: .zero,
            maximumCount: 0) == [])
        for index in [Int.min, -1, 2, Int.max] {
            #expect(layout.position(at: index, itemCount: 2) == nil)
            #expect(layout.itemOrigin(at: index, itemCount: 2) == nil)
            #expect(layout.neighbor(of: index, direction: .next, itemCount: 2, wraps: true) == nil)
        }
    }

    @Test func invalidConfigurationRejectsEveryQueryEvenWhenEmpty() {
        let invalid = [
            EntityCollectionLayout(arrangement: .grid(columns: 0)),
            EntityCollectionLayout(arrangement: .grid(columns: .min)),
            EntityCollectionLayout(itemSize: [0, 1]),
            EntityCollectionLayout(itemSize: [1, 0]),
            EntityCollectionLayout(itemSize: [-1, 1]),
            EntityCollectionLayout(itemSize: [.nan, 1]),
            EntityCollectionLayout(itemSize: [1, .infinity]),
            EntityCollectionLayout(spacing: [-1, 0]),
            EntityCollectionLayout(spacing: [0, -.infinity]),
            EntityCollectionLayout(spacing: [.nan, 0]),
            EntityCollectionLayout(padding: -1),
            EntityCollectionLayout(padding: .nan),
            EntityCollectionLayout(padding: .infinity),
        ]
        for layout in invalid {
            for count in [0, 2] {
                #expect(layout.contentSize(itemCount: count) == nil)
                #expect(layout.position(at: 0, itemCount: count) == nil)
                #expect(layout.itemOrigin(at: 0, itemCount: count) == nil)
                #expect(layout.visibleIndices(itemCount: count, viewportSize: [10, 10], offset: .zero,
                    maximumCount: 10) == nil)
                #expect(layout.neighbor(of: 0, direction: .next, itemCount: count) == nil)
            }
        }
        let layout = EntityCollectionLayout()
        for count in [-1, Int.min] {
            #expect(layout.contentSize(itemCount: count) == nil)
            #expect(layout.position(at: 0, itemCount: count) == nil)
            #expect(layout.itemOrigin(at: 0, itemCount: count) == nil)
            #expect(layout.visibleIndices(itemCount: count, viewportSize: [10, 10], offset: .zero,
                maximumCount: 10) == nil)
            #expect(layout.neighbor(of: 0, direction: .next, itemCount: count) == nil)
        }
    }

    @Test func extremesStayFiniteAndRejectOverflowBeforeAllocation() {
        let huge = Float.greatestFiniteMagnitude
        for arrangement: EntityLayoutComponent.Arrangement in [.row, .column, .grid(columns: 2)] {
            let layout = EntityCollectionLayout(arrangement: arrangement, itemSize: [huge, huge])
            #expect(layout.contentSize(itemCount: 1) == [huge, huge])
            #expect(layout.position(at: 0, itemCount: 1) == .zero)
            #expect(layout.itemOrigin(at: 0, itemCount: 1) == .zero)
            #expect(layout.contentSize(itemCount: 2) == nil)
            #expect(layout.visibleIndices(itemCount: 2, viewportSize: [1, 1], offset: .zero,
                maximumCount: 1) == nil)
            #expect(layout.neighbor(of: 0, direction: .next, itemCount: 2) == nil)
        }
        #expect(EntityCollectionLayout(padding: huge).contentSize(itemCount: 1) == nil)
        let layout = EntityCollectionLayout(itemSize: [1, 1], spacing: .zero)
        #expect(layout.contentSize(itemCount: .max) == [1, Float(Int.max)])
        #expect(layout.itemOrigin(at: Int.max - 1, itemCount: .max) == [0, Float(Int.max - 1)])
        #expect(layout.visibleIndices(itemCount: .max, viewportSize: [1, huge], offset: .zero,
            overscan: .max, maximumCount: 10) == nil)
        #expect(layout.visibleIndices(itemCount: .max, viewportSize: [1, huge], offset: .zero,
            overscan: .max, maximumCount: .max) == nil)
        #expect(layout.visibleIndices(itemCount: .max, viewportSize: [1, 1], offset: [huge, huge],
            maximumCount: 10) == [])
        #expect(layout.visibleIndices(itemCount: .max, viewportSize: [1, 1], offset: .zero,
            overscan: 0, maximumCount: 1) == [0])
        let tiny = Float.leastNonzeroMagnitude
        let smallest = EntityCollectionLayout(itemSize: [tiny, tiny], spacing: .zero)
        #expect(smallest.contentSize(itemCount: 1) == [tiny, tiny])
        #expect(smallest.visibleIndices(itemCount: .max, viewportSize: [tiny, tiny], offset: .zero,
            overscan: 0, maximumCount: 1) == [0])
    }

    @Test func visibilityRequiresPositiveAreaAndRespectsPaddingAndGaps() {
        let layout = EntityCollectionLayout(arrangement: .grid(columns: 3), itemSize: [10, 10],
            spacing: [5, 5], padding: 2)
        func visible(_ size: SIMD2<Float>, _ offset: SIMD2<Float>, _ overscan: Int = 0) -> [Int]? {
            layout.visibleIndices(itemCount: 8, viewportSize: size, offset: offset,
                overscan: overscan, maximumCount: 8)
        }
        #expect(visible([2, 2], .zero, 1) == [])
        #expect(visible([10, 10], [2, 2]) == [0])
        #expect(visible([5, 10], [12, 2], 1) == [])
        #expect(visible([10, 5], [2, 12], 1) == [])
        #expect(visible([10, 10], [17, 17]) == [4])
        #expect(visible([10, 10], [32, 32], 1) == []) // Unoccupied final cell.
        #expect(visible([1, 1], [41, 11]) == [2])
        #expect(visible([1, 1], [42, 11], 1) == [])
        #expect(visible([0, 100], .zero) == [])
        #expect(visible([100, 0], .zero) == [])
        #expect(visible([100, 100], [100, 100], 1) == [])
        #expect(visible([10, 10], [17, 17], 1) == Array(0..<8))
        #expect(visible([10, 10], [2, 2], 1) == [0, 1, 3, 4])
        #expect(visible([10, 10], [2, 2], .max) == Array(0..<8))
    }

    @Test func largeCoordinatesDoNotEraseSmallViewports() {
        let inset: Float = 0x1p70
        let padded = EntityCollectionLayout(itemSize: [2, 2], spacing: .zero, padding: inset)
        #expect(padded.visibleIndices(itemCount: 2, viewportSize: [1, 1], offset: [inset, inset],
            overscan: 0, maximumCount: 1) == [0])
        let deep = 1 << 62
        let unit = EntityCollectionLayout(itemSize: [1, 1], spacing: .zero)
        for count in [deep + 1, Int.max] {
            #expect(unit.visibleIndices(itemCount: count, viewportSize: [1, 1], offset: [0, Float(deep)],
                overscan: 0, maximumCount: 1) == [deep])
        }
        let spaced = EntityCollectionLayout(itemSize: [1, 1], spacing: [0, 2])
        #expect(spaced.visibleIndices(itemCount: .max, viewportSize: [1, 3], offset: [0, Float(deep)],
            overscan: 0, maximumCount: 1) == [deep / 3 + 1])
    }

    @Test func deepVisibilityMatchesExactIntegerGeometry() {
        for exponent in [40, 53, 60, 62] {
            for offset in [Float(1 << exponent), Float(1 << exponent).nextUp] {
                for height in [1, 2, 8] {
                    for gap in [0, 2, 5] {
                        let step = height + gap
                        let start = Int(offset)
                        let length = step + 2
                        let base = start / step
                        // Only a few adjacent cells can intersect this viewport.
                        let expected = (base..<(base + 4)).filter {
                            $0 * step + height > start && $0 * step < start + length
                        }
                        let layout = EntityCollectionLayout(itemSize: [1, Float(height)],
                            spacing: [0, Float(gap)])
                        #expect(layout.visibleIndices(itemCount: .max,
                            viewportSize: [1, Float(length)], offset: [0, offset],
                            overscan: 0, maximumCount: 4) == expected)
                    }
                }
            }
        }
    }

    @Test func visibilityRejectsInvalidArgumentsAndCapacityWithoutTruncation() {
        let layout = EntityCollectionLayout(itemSize: [10, 10], spacing: .zero)
        for value: Float in [-1, .nan, .infinity, -.infinity] {
            for vector: SIMD2<Float> in [[value, 10], [10, value]] {
                #expect(layout.visibleIndices(itemCount: 0, viewportSize: vector, offset: .zero,
                    maximumCount: 0) == nil)
                #expect(layout.visibleIndices(itemCount: 2, viewportSize: [10, 10], offset: vector,
                    maximumCount: 2) == nil)
            }
        }
        #expect(layout.visibleIndices(itemCount: 0, viewportSize: .zero, offset: .zero,
            overscan: -1, maximumCount: 0) == nil)
        #expect(layout.visibleIndices(itemCount: 0, viewportSize: .zero, offset: .zero,
            maximumCount: -1) == nil)
        #expect(layout.visibleIndices(itemCount: 2, viewportSize: [10, 10], offset: .zero,
            overscan: 0, maximumCount: 0) == nil)
        #expect(layout.visibleIndices(itemCount: 2, viewportSize: [10, 10], offset: .zero,
            overscan: 0, maximumCount: 1) == [0])
        #expect(layout.visibleIndices(itemCount: 2, viewportSize: [10, 10], offset: .zero,
            maximumCount: 1) == nil)
        #expect(layout.visibleIndices(itemCount: 2, viewportSize: .zero, offset: .zero,
            maximumCount: 0) == [])
    }

    @Test func visibilityMatchesBruteForceIntersectionForSmallCatalogs() {
        for arrangement: EntityLayoutComponent.Arrangement in [.row, .column, .grid(columns: 4)] {
            let layout = EntityCollectionLayout(arrangement: arrangement, itemSize: [7, 9],
                spacing: [3, 5], padding: 2)
            for x in stride(from: Float(0), through: 50, by: 2.5) {
                for y in stride(from: Float(0), through: 70, by: 3.5) {
                    let offset = SIMD2<Float>(x, y)
                    let viewport: SIMD2<Float> = [13, 17]
                    let expected = (0..<11).filter { index in
                        guard let origin = layout.itemOrigin(at: index, itemCount: 11) else { return false }
                        return origin.x < x + viewport.x && origin.x + 7 > x
                            && origin.y < y + viewport.y && origin.y + 9 > y
                    }
                    #expect(layout.visibleIndices(itemCount: 11, viewportSize: viewport, offset: offset,
                        overscan: 0, maximumCount: 11) == expected)
                }
            }
        }
    }

    @Test func largeCatalogsOnlyReturnViewportTracks() {
        let layout = EntityCollectionLayout(arrangement: .grid(columns: 100), itemSize: [10, 10],
            spacing: [2, 2])
        let expected = [4949, 4950, 4951, 5049, 5050, 5051, 5149, 5150, 5151]
        for count in [10_001, 1_000_000, Int.max] {
            #expect(layout.visibleIndices(itemCount: count, viewportSize: [10, 10], offset: [600, 600],
                maximumCount: 9) == expected)
            #expect(layout.visibleIndices(itemCount: count, viewportSize: [10, 10], offset: [600, 600],
                maximumCount: 8) == nil)
        }
    }

    @Test func sequentialNavigationUsesFullCatalogWrap() {
        for arrangement: EntityLayoutComponent.Arrangement in [.row, .column, .grid(columns: 3)] {
            let layout = EntityCollectionLayout(arrangement: arrangement)
            #expect(layout.neighbor(of: 2, direction: .next, itemCount: 7) == 3)
            #expect(layout.neighbor(of: 2, direction: .previous, itemCount: 7) == 1)
            #expect(layout.neighbor(of: 6, direction: .next, itemCount: 7) == nil)
            #expect(layout.neighbor(of: 0, direction: .previous, itemCount: 7) == nil)
            #expect(layout.neighbor(of: 6, direction: .next, itemCount: 7, wraps: true) == 0)
            #expect(layout.neighbor(of: 0, direction: .previous, itemCount: 7, wraps: true) == 6)
        }
    }

    @Test func rowAndColumnArrowsStayOnTheirSpatialAxis() {
        let row = EntityCollectionLayout(arrangement: .row)
        let column = EntityCollectionLayout()
        #expect(row.neighbor(of: 1, direction: .left, itemCount: 3) == 0)
        #expect(row.neighbor(of: 1, direction: .right, itemCount: 3) == 2)
        #expect(row.neighbor(of: 0, direction: .left, itemCount: 3, wraps: true) == 2)
        #expect(row.neighbor(of: 2, direction: .right, itemCount: 3, wraps: true) == 0)
        #expect(column.neighbor(of: 1, direction: .up, itemCount: 3) == 0)
        #expect(column.neighbor(of: 1, direction: .down, itemCount: 3) == 2)
        #expect(column.neighbor(of: 0, direction: .up, itemCount: 3, wraps: true) == 2)
        #expect(column.neighbor(of: 2, direction: .down, itemCount: 3, wraps: true) == 0)
        for direction: EntityFocusDirection in [.up, .down] {
            #expect(row.neighbor(of: 1, direction: direction, itemCount: 3, wraps: true) == nil)
        }
        for direction: EntityFocusDirection in [.left, .right] {
            #expect(column.neighbor(of: 1, direction: direction, itemCount: 3, wraps: true) == nil)
        }
    }

    @Test func gridArrowsWrapWithinLanesAndClampPartialRows() {
        let layout = EntityCollectionLayout(arrangement: .grid(columns: 3))
        #expect(layout.neighbor(of: 2, direction: .right, itemCount: 8) == nil)
        #expect(layout.neighbor(of: 3, direction: .left, itemCount: 8) == nil)
        #expect(layout.neighbor(of: 7, direction: .right, itemCount: 8, wraps: true) == 6)
        #expect(layout.neighbor(of: 6, direction: .left, itemCount: 8, wraps: true) == 7)
        #expect(layout.neighbor(of: 2, direction: .down, itemCount: 8) == 5)
        #expect(layout.neighbor(of: 5, direction: .down, itemCount: 8) == 7)
        #expect(layout.neighbor(of: 7, direction: .up, itemCount: 8) == 4)
        #expect(layout.neighbor(of: 2, direction: .up, itemCount: 8, wraps: true) == 7)
        #expect(layout.neighbor(of: 7, direction: .down, itemCount: 8, wraps: true) == 1)
        #expect(layout.neighbor(of: 7, direction: .down, itemCount: 8) == nil)
    }

    @Test func navigationHandlesSingleItemsAndMaximalCountsWithoutOverflow() {
        let layout = EntityCollectionLayout(arrangement: .grid(columns: 3))
        for direction in EntityFocusDirection.allCases {
            #expect(layout.neighbor(of: 0, direction: direction, itemCount: 0, wraps: true) == nil)
            #expect(layout.neighbor(of: 0, direction: direction, itemCount: 1) == nil)
            #expect(layout.neighbor(of: 0, direction: direction, itemCount: 1, wraps: true) == nil)
        }
        #expect(layout.neighbor(of: Int.max - 1, direction: .next, itemCount: .max, wraps: true) == 0)
        #expect(layout.neighbor(of: 0, direction: .previous, itemCount: .max, wraps: true) == Int.max - 1)
        #expect(layout.neighbor(of: Int.max - 1, direction: .up, itemCount: .max) == Int.max - 4)
        #expect(layout.neighbor(of: Int.max - 2, direction: .down, itemCount: .max) == Int.max - 1)
        let wide = EntityCollectionLayout(arrangement: .grid(columns: .max))
        #expect(wide.neighbor(of: Int.max - 1, direction: .right, itemCount: .max, wraps: true) == 0)
        #expect(wide.neighbor(of: 0, direction: .up, itemCount: .max, wraps: true) == nil)
    }
}
