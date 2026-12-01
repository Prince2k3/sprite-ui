import ECSCore
import Foundation
import Testing

@Suite struct AdaptiveCollectionLayoutTests {
    private func near(_ value: SIMD2<Float>?, _ expected: SIMD2<Float>) -> Bool {
        guard let value else { return false }
        return abs(value.x - expected.x) < 0.001 && abs(value.y - expected.y) < 0.001
    }

    @Test func adaptiveColumnsFitTheAvailableWidthAndRespectTheLimit() throws {
        let layout = EntityCollectionLayout.adaptiveGrid(minimumItemWidth: 80, itemHeight: 44,
            maximumColumns: 6, spacing: [8, 8], padding: 8)
        for (width, columns) in [(Float(280), 3), (192, 2), (79, 1), (900, 6)] {
            let geometry = try #require(layout.resolved(itemCount: 100, viewportSize: [width, 200]))
            #expect(geometry.columnCount == columns)
            #expect(near(geometry.size(at: 0), [(width - 16 - Float(columns - 1) * 8) / Float(columns), 44]))
            #expect(abs(geometry.contentSize.x - width) < 0.001)
            #expect(geometry.neighbor(of: 0, direction: .down) == columns)
        }
        let empty = try #require(layout.resolved(itemCount: 0, viewportSize: .zero))
        #expect(empty.contentSize == .zero && empty.columnCount == 0)
        let collapsed = try #require(layout.resolved(itemCount: 10, viewportSize: .zero))
        #expect(collapsed.visibleIndices(viewportSize: .zero, offset: .zero, maximumCount: 0) == [])
    }

    @Test func uniformResolvedGeometryPreservesTheFixedFastPath() throws {
        for arrangement: EntityLayoutComponent.Arrangement in [.row, .column, .grid(columns: 3)] {
            let layout = EntityCollectionLayout(arrangement: arrangement, itemSize: [20, 10], spacing: [4, 6], padding: 2)
            let geometry = try #require(layout.resolved(itemCount: 13, viewportSize: [80, 40]))
            #expect(geometry.contentSize == layout.contentSize(itemCount: 13))
            for index in 0..<13 {
                #expect(geometry.position(at: index) == layout.position(at: index, itemCount: 13))
                #expect(geometry.itemOrigin(at: index) == layout.itemOrigin(at: index, itemCount: 13))
                for direction: EntityFocusDirection in [.next, .previous, .left, .right, .up, .down] {
                    #expect(geometry.neighbor(of: index, direction: direction, wraps: true)
                        == layout.neighbor(of: index, direction: direction, itemCount: 13, wraps: true))
                }
            }
            #expect(geometry.visibleIndices(viewportSize: [80, 40], offset: .zero, overscan: 1, maximumCount: 50)
                == layout.visibleIndices(itemCount: 13, viewportSize: [80, 40], offset: .zero, overscan: 1, maximumCount: 50))
        }
        let huge = try #require(EntityCollectionLayout(itemSize: [1, 1], spacing: .zero)
            .resolved(itemCount: .max, viewportSize: [1, 1]))
        #expect(huge.visibleIndices(viewportSize: [1, 1], offset: [0, Float(Int64(1) << 62)], maximumCount: 1)
            == [Int64(1) << 62].map(Int.init))
    }

    @Test func variableGeometryMatchesExistingLeadingAlignedEntityLayouts() throws {
        let sizes: [SIMD2<Float>] = [[20, 10], [30, 25], [10, 5], [16, 18], [40, 8]]
        for arrangement: EntityLayoutComponent.Arrangement in [.row, .column, .grid(columns: 2)] {
            let layout = EntityCollectionLayout(arrangement: arrangement, itemSize: [20, 10], spacing: [4, 6], padding: 2)
            let geometry = try #require(layout.resolved(itemCount: sizes.count, viewportSize: [60, 40], itemSizes: sizes.map(Optional.some)))
            let reference = EntityLayoutComponent(arrangement: arrangement, itemSize: layout.itemSize,
                spacing: layout.spacing, padding: layout.padding)
            #expect(geometry.contentSize == reference.contentSize(for: sizes))
            for index in sizes.indices {
                #expect(geometry.size(at: index) == sizes[index])
                #expect(near(geometry.position(at: index), reference.placements(for: sizes)[index]))
            }
        }
    }

    @Test func adaptiveWidthsFillColumnsWhileExplicitHeightsSizeEachRow() throws {
        let layout = EntityCollectionLayout.adaptiveGrid(minimumItemWidth: 80, itemHeight: 44,
            spacing: [8, 8], padding: 8)
        let geometry = try #require(layout.resolved(itemCount: 4, viewportSize: [192, 200],
            itemSizes: [nil, [20, 100], [40, 30], nil]))
        #expect(geometry.columnCount == 2)
        #expect(geometry.contentSize == [192, 168])
        #expect(geometry.size(at: 1) == [84, 100])
        #expect(geometry.size(at: 2) == [84, 30])
        #expect(geometry.itemOrigin(at: 2) == [8, 116])
        #expect(geometry.neighbor(of: 1, direction: .down) == 3)
    }

    @Test func variableVisibilityHasStrictBoundariesAndBudgetedOverscan() throws {
        let geometry = try #require(EntityCollectionLayout(itemSize: [40, 20], spacing: [0, 4], padding: 2)
            .resolved(itemCount: 3, viewportSize: [44, 10], itemSizes: [[40, 10], [40, 30], [40, 20]]))
        #expect(geometry.visibleIndices(viewportSize: [44, 10], offset: [0, 12], maximumCount: 1) == [1])
        #expect(geometry.visibleIndices(viewportSize: [44, 4], offset: [0, 12], overscan: 1, maximumCount: 3) == [])
        #expect(geometry.visibleIndices(viewportSize: [44, 4], offset: [0, 46], maximumCount: 3) == [])
        #expect(geometry.visibleIndices(viewportSize: [2, 20], offset: .zero, maximumCount: 3) == [])
        #expect(geometry.visibleIndices(viewportSize: [44, 10], offset: [0, 16], overscan: 1, maximumCount: 3) == [0, 1, 2])
        #expect(geometry.visibleIndices(viewportSize: [44, 10], offset: [0, 16], overscan: 1, maximumCount: 2) == nil)
        #expect(geometry.visibleIndices(viewportSize: [44, 10], offset: [0, 16], overscan: .max, maximumCount: 3) == [0, 1, 2])
    }

    @Test func variableVisibilityMatchesBruteForceItemRectangles() throws {
        let sizes = (0..<37).map { index -> SIMD2<Float> in
            let width = 12 + (index * 7) % 31
            let height = 9 + (index * 11) % 43
            return SIMD2(Float(width), Float(height))
        }
        for arrangement: EntityLayoutComponent.Arrangement in [.row, .column, .grid(columns: 5)] {
            let geometry = try #require(EntityCollectionLayout(arrangement: arrangement, spacing: [3, 5], padding: 7)
                .resolved(itemCount: sizes.count, viewportSize: [55, 42], itemSizes: sizes.map(Optional.some)))
            for x in stride(from: Float(0), through: geometry.contentSize.x + 20, by: 17) {
                for y in stride(from: Float(0), through: geometry.contentSize.y + 20, by: 19) {
                    let expected = sizes.indices.filter { index in
                        guard let origin = geometry.itemOrigin(at: index) else { return false }
                        let size = sizes[index]
                        return origin.x < x + 55 && origin.x + size.x > x
                            && origin.y < y + 42 && origin.y + size.y > y
                    }
                    #expect(geometry.visibleIndices(viewportSize: [55, 42], offset: [x, y], maximumCount: 100) == expected)
                }
            }
        }
    }

    @Test func invalidSizesAndGeometryFailWithoutPartialResults() {
        let layout = EntityCollectionLayout()
        for bad: SIMD2<Float> in [[0, 10], [10, -1], [.nan, 10], [10, .infinity]] {
            #expect(layout.resolved(itemCount: 2, viewportSize: [100, 100], itemSizes: [nil, bad]) == nil)
        }
        #expect(layout.resolved(itemCount: 2, viewportSize: [100, 100], itemSizes: [nil]) == nil)
        #expect(layout.resolved(itemCount: -1, viewportSize: [100, 100]) == nil)
        #expect(layout.resolved(itemCount: 1, viewportSize: [.nan, 100]) == nil)
        #expect(EntityCollectionLayout.adaptiveGrid(minimumItemWidth: 0).resolved(itemCount: 2, viewportSize: [100, 100]) == nil)
        #expect(EntityCollectionLayout.adaptiveGrid(minimumItemWidth: 80, maximumColumns: 0)
            .resolved(itemCount: 2, viewportSize: [100, 100]) == nil)
        #expect(EntityCollectionLayout().resolved(itemCount: 2, viewportSize: [100, 100],
            itemSizes: [[1, Float.greatestFiniteMagnitude], [1, Float.greatestFiniteMagnitude]]) == nil)
    }

    @Test func oldConfigurationJSONAndNewAdaptiveConfigurationRoundTrip() throws {
        let data = Data(#"{"arrangement":{"grid":{"columns":3}},"itemSize":[80,44],"spacing":[8,8],"padding":0}"#.utf8)
        let legacy = try JSONDecoder().decode(EntityCollectionLayout.self, from: data)
        #expect(legacy.adaptiveColumns == nil)
        #expect(legacy.contentSize(itemCount: 6) == [256, 96])
        let adaptive = EntityCollectionLayout.adaptiveGrid(minimumItemWidth: 80, maximumColumns: 6)
        #expect(try JSONDecoder().decode(EntityCollectionLayout.self, from: JSONEncoder().encode(adaptive)) == adaptive)
    }

    @Test func unusedTrailingGapsCannotEraseExplicitItemBounds() throws {
        let layout = EntityCollectionLayout(itemSize: [40, 20],
            spacing: SIMD2(repeating: Float.greatestFiniteMagnitude))
        let geometry = try #require(layout.resolved(itemCount: 1, viewportSize: [40, 20], itemSizes: [[40, 20]]))
        #expect(geometry.contentSize == [40, 20])
        #expect(geometry.position(at: 0) == .zero)
        #expect(geometry.visibleIndices(viewportSize: [40, 20], offset: .zero, maximumCount: 1) == [0])
        #expect(layout.resolved(itemCount: 2, viewportSize: [40, 20], itemSizes: [[40, 20], [40, 20]]) == nil)
    }
}
