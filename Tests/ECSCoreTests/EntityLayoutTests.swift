import ECSCore
import Foundation
import Testing

@Suite struct EntityLayoutTests {
    @Test func defaultsProduceATopFirstColumnOfItemCenters() {
        let layout = EntityLayoutComponent()
        #expect(layout.arrangement == .column)
        #expect(layout.itemSize == [80, 44])
        #expect(layout.spacing == [8, 8])
        #expect(layout.padding == 0)
        #expect(layout.alignment == .leading)
        #expect(layout.anchorPoint == [0.5, 0.5])
        #expect(layout.isEnabled)
        let sizes = Array(repeating: layout.itemSize, count: 2)
        #expect(layout.contentSize(for: sizes) == [80, 96])
        #expect(layout.placements(for: sizes) == [[0, 26], [0, -26]])
    }

    @Test func rowUsesHorizontalGapsAndVerticalCrossAxisAlignment() {
        let sizes: [SIMD2<Float>] = [[20, 10], [10, 30], [30, 20]]
        let cases: [(EntityLayoutComponent.Alignment, [SIMD2<Float>])] = [
            (.leading, [[-24, 10], [-5, 0], [19, 5]]),
            (.center, [[-24, 0], [-5, 0], [19, 0]]),
            (.trailing, [[-24, -10], [-5, 0], [19, -5]]),
        ]
        for (alignment, expected) in cases {
            let layout = EntityLayoutComponent(arrangement: .row, spacing: [4, 6],
                                               padding: 2, alignment: alignment)
            #expect(layout.contentSize(for: sizes) == [72, 34])
            #expect(layout.placements(for: sizes) == expected)
        }
    }

    @Test func columnUsesVerticalGapsAndHorizontalCrossAxisAlignment() {
        let sizes: [SIMD2<Float>] = [[20, 10], [10, 30], [30, 20]]
        let cases: [(EntityLayoutComponent.Alignment, [SIMD2<Float>])] = [
            (.leading, [[-5, 31], [-10, 5], [0, -26]]),
            (.center, [[0, 31], [0, 5], [0, -26]]),
            (.trailing, [[5, 31], [10, 5], [0, -26]]),
        ]
        for (alignment, expected) in cases {
            let layout = EntityLayoutComponent(spacing: [4, 6], padding: 2, alignment: alignment)
            #expect(layout.contentSize(for: sizes) == [34, 76])
            #expect(layout.placements(for: sizes) == expected)
        }
    }

    @Test func gridFitsTracksToLargestItemsAndKeepsPartialRowsTopFirst() {
        let sizes: [SIMD2<Float>] = [[20, 10], [10, 30], [30, 20], [40, 8], [8, 12]]
        let cases: [(EntityLayoutComponent.Alignment, [SIMD2<Float>])] = [
            (.leading, [[-27, 32], [2, 22], [-22, -9], [17, -3], [-33, -31]]),
            (.center, [[-22, 32], [17, 22], [-22, -9], [17, -3], [-22, -31]]),
            (.trailing, [[-17, 32], [32, 22], [-22, -9], [17, -3], [-11, -31]]),
        ]
        for (alignment, expected) in cases {
            let layout = EntityLayoutComponent(arrangement: .grid(columns: 2), spacing: [4, 6],
                                               padding: 2, alignment: alignment)
            #expect(layout.contentSize(for: sizes) == [78, 78])
            #expect(layout.placements(for: sizes) == expected)
        }
    }

    @Test func gridDoesNotAllocateUnusedColumnsEvenForMaximalColumnCount() {
        let layout = EntityLayoutComponent(arrangement: .grid(columns: .max), spacing: [4, 6])
        let sizes: [SIMD2<Float>] = [[10, 20], [30, 10]]
        #expect(layout.contentSize(for: sizes) == [44, 20])
        #expect(layout.placements(for: sizes) == [[-17, 0], [7, 5]])
        let singleColumn = EntityLayoutComponent(arrangement: .grid(columns: 1))
        #expect(singleColumn.placements(for: sizes) == EntityLayoutComponent().placements(for: sizes))
    }

    @Test func paddingAddsBothInsetsAndAnchorUsesPaddedBounds() {
        let cases: [(SIMD2<Float>, SIMD2<Float>)] = [
            ([0, 0], [8, 13]), ([0.5, 0.5], [0, 0]),
            ([1, 1], [-8, -13]), ([0, 1], [8, -13]),
        ]
        for (anchor, expected) in cases {
            let layout = EntityLayoutComponent(padding: 3, anchorPoint: anchor)
            #expect(layout.contentSize(for: [[10, 20]]) == [16, 26])
            #expect(layout.placements(for: [[10, 20]]) == [expected])
        }
    }

    @Test func rendererCanResolveExplicitSizesAndExcludeItemsWithoutMeasuringVisuals() {
        let layout = EntityLayoutComponent(arrangement: .row, itemSize: [10, 20], spacing: [2, 9])
        let items = [EntityLayoutItemComponent(), EntityLayoutItemComponent(size: [30, 10]),
                     EntityLayoutItemComponent(size: [500, 500], isExcluded: true)]
        #expect(items[0].size == nil)
        #expect(!items[0].isExcluded)
        let sizes = items.filter { !$0.isExcluded }.map { $0.size ?? layout.itemSize }
        #expect(layout.contentSize(for: sizes) == [42, 20])
        #expect(layout.placements(for: sizes) == [[-16, 0], [6, 5]])
        var copy = items[1]
        copy.size = [1, 1]
        #expect(items[1].size == [30, 10])
    }

    @Test func emptyDisabledAndZeroSizedLayoutsHaveDefinedResults() {
        let padded = EntityLayoutComponent(padding: 10)
        #expect(padded.placements(for: []).isEmpty)
        #expect(padded.contentSize(for: []) == .zero)
        let disabled = EntityLayoutComponent(isEnabled: false)
        #expect(disabled.placements(for: [[10, 20]]).isEmpty)
        #expect(disabled.contentSize(for: [[10, 20]]) == .zero)
        let zero = EntityLayoutComponent(itemSize: .zero, spacing: .zero)
        #expect(zero.placements(for: [.zero, .zero]) == [.zero, .zero])
        #expect(zero.contentSize(for: [.zero, .zero]) == .zero)
    }

    @Test func invalidConfigurationRejectsTheWholeLayout() {
        let invalid = [
            EntityLayoutComponent(arrangement: .grid(columns: 0)),
            EntityLayoutComponent(arrangement: .grid(columns: -1)),
            EntityLayoutComponent(arrangement: .grid(columns: .min)),
            EntityLayoutComponent(itemSize: [-1, 2]),
            EntityLayoutComponent(itemSize: [1, .nan]),
            EntityLayoutComponent(spacing: [-1, 0]),
            EntityLayoutComponent(spacing: [0, -1]),
            EntityLayoutComponent(spacing: [.infinity, 0]),
            EntityLayoutComponent(spacing: [0, .nan]),
            EntityLayoutComponent(padding: -1),
            EntityLayoutComponent(padding: .infinity),
            EntityLayoutComponent(padding: .nan),
            EntityLayoutComponent(anchorPoint: [-0.1, 0]),
            EntityLayoutComponent(anchorPoint: [0, 1.1]),
            EntityLayoutComponent(anchorPoint: [.nan, 0]),
        ]
        for layout in invalid {
            #expect(layout.placements(for: [[10, 20], [20, 10]]).isEmpty)
            #expect(layout.contentSize(for: [[10, 20], [20, 10]]) == .zero)
        }
    }

    @Test(arguments: [Float(-1), .nan, .infinity, -.infinity])
    func oneInvalidItemRejectsAllPlacements(value: Float) {
        let invalidSizes: [SIMD2<Float>] = [[value, 10], [10, value]]
        for size in invalidSizes {
            let sizes: [SIMD2<Float>] = [[10, 10], size, [20, 20]]
            let layout = EntityLayoutComponent()
            #expect(layout.placements(for: sizes).isEmpty)
            #expect(layout.contentSize(for: sizes) == .zero)
        }
    }

    @Test func finiteInputOverflowFailsClosedButLargestSingleItemRemainsFinite() {
        let huge = Float.greatestFiniteMagnitude
        let sizes: [SIMD2<Float>] = [[huge, huge], [huge, huge]]
        let arrangements: [EntityLayoutComponent.Arrangement] = [.row, .column, .grid(columns: 2)]
        for arrangement in arrangements {
            let layout = EntityLayoutComponent(arrangement: arrangement)
            #expect(layout.placements(for: sizes).isEmpty)
            #expect(layout.contentSize(for: sizes) == .zero)
        }
        let padded = EntityLayoutComponent(padding: huge)
        #expect(padded.placements(for: [[1, 1]]).isEmpty)
        #expect(padded.contentSize(for: [[1, 1]]) == .zero)
        let valid = EntityLayoutComponent(anchorPoint: .zero)
        #expect(valid.contentSize(for: [sizes[0]]) == sizes[0])
        #expect(valid.placements(for: [sizes[0]]) == [[huge / 2, huge / 2]])
    }

    @Test func layoutAndItemMetadataRoundTripEveryArrangementAndAlignment() throws {
        let defaults = EntityLayoutComponent()
        #expect(try JSONDecoder().decode(EntityLayoutComponent.self,
            from: JSONEncoder().encode(defaults)) == defaults)
        let arrangements: [EntityLayoutComponent.Arrangement] = [.row, .column, .grid(columns: 3)]
        let alignments: [EntityLayoutComponent.Alignment] = [.leading, .center, .trailing]
        for arrangement in arrangements {
            for alignment in alignments {
                let layout = EntityLayoutComponent(arrangement: arrangement, itemSize: [12, 18],
                    spacing: [2, 4], padding: 6, alignment: alignment, anchorPoint: [0, 1], isEnabled: false)
                let decoded = try JSONDecoder().decode(EntityLayoutComponent.self,
                    from: JSONEncoder().encode(layout))
                #expect(decoded == layout)
                #expect(Set([layout, decoded]).count == 1)
            }
        }
        for item in [EntityLayoutItemComponent(), EntityLayoutItemComponent(size: [30, 12], isExcluded: true)] {
            let decoded = try JSONDecoder().decode(EntityLayoutItemComponent.self,
                from: JSONEncoder().encode(item))
            #expect(decoded == item)
            #expect(Set([item, decoded]).count == 1)
        }
    }
}

@Suite struct ScrollContainerTests {
    @Test func defaultsInferContentAndOnlyAllowVerticalScrolling() {
        let scroll = ScrollContainerComponent(size: [100, 60])
        #expect(scroll.contentSize == nil)
        #expect(scroll.axes == .vertical)
        #expect(scroll.offset == .zero)
        #expect(scroll.isEnabled)
        #expect(scroll.scrollsToFocusedEntity)
        #expect(ScrollAxes.both == [.horizontal, .vertical])
    }

    @Test func offsetsClampToOverflowWithoutMutatingConfiguration() {
        var scroll = ScrollContainerComponent(size: [100, 60], contentSize: [300, 200],
                                               axes: .both, offset: [250, 90])
        #expect(scroll.clampedOffset(contentSize: [300, 200]) == [200, 90])
        #expect(scroll.offset == [250, 90])
        // The helper uses the caller's resolved bounds, not the optional stored bounds.
        #expect(scroll.clampedOffset(contentSize: [80, 40]) == .zero)
        scroll.offset = [-10, 999]
        #expect(scroll.clampedOffset(contentSize: [300, 200]) == [0, 140])
        scroll.offset = [200, 140]
        #expect(scroll.clampedOffset(contentSize: [300, 200]) == [200, 140])
    }

    @Test func axisMasksAndDisabledScrollingGateEffectiveOffset() {
        let cases: [(ScrollAxes, SIMD2<Float>)] = [
            ([], .zero), (.horizontal, [20, 0]), (.vertical, [0, 30]),
            (.both, [20, 30]), (ScrollAxes(rawValue: 1 << 7), .zero),
            (ScrollAxes(rawValue: .max), [20, 30]),
        ]
        for (axes, expected) in cases {
            var scroll = ScrollContainerComponent(size: [10, 10], axes: axes, offset: [20, 30])
            #expect(scroll.clampedOffset(contentSize: [100, 100]) == expected)
            scroll.isEnabled = false
            #expect(scroll.clampedOffset(contentSize: [100, 100]) == .zero)
        }
    }

    @Test(arguments: [Float(-1), .nan, .infinity, -.infinity])
    func invalidDimensionsSanitizeIndependently(value: Float) {
        let invalidWidth = ScrollContainerComponent(size: [value, 10], axes: .both, offset: [50, 50])
        #expect(invalidWidth.clampedOffset(contentSize: [30, 100]) == [30, 50])
        let invalidHeight = ScrollContainerComponent(size: [10, value], axes: .both, offset: [50, 50])
        #expect(invalidHeight.clampedOffset(contentSize: [100, 30]) == [50, 30])
        let valid = ScrollContainerComponent(size: [10, 10], axes: .both, offset: [50, 50])
        #expect(valid.clampedOffset(contentSize: [value, 100]) == [0, 50])
        #expect(valid.clampedOffset(contentSize: [100, value]) == [50, 0])
    }

    @Test(arguments: [Float.nan, .infinity, -.infinity])
    func nonfiniteOffsetsBecomeZeroWithoutPoisoningTheOtherAxis(value: Float) {
        let invalidX = ScrollContainerComponent(size: [10, 10], axes: .both, offset: [value, 30])
        let invalidY = ScrollContainerComponent(size: [10, 10], axes: .both, offset: [20, value])
        #expect(invalidX.clampedOffset(contentSize: [100, 100]) == [0, 30])
        #expect(invalidY.clampedOffset(contentSize: [100, 100]) == [20, 0])
    }

    @Test func zeroViewportAndLargestFiniteBoundsStayWithinFiniteOverflow() {
        let huge = Float.greatestFiniteMagnitude
        let scroll = ScrollContainerComponent(size: .zero, axes: .both, offset: [huge, huge])
        #expect(scroll.clampedOffset(contentSize: [huge, huge]) == [huge, huge])
        #expect(scroll.clampedOffset(contentSize: .zero) == .zero)
    }

    @Test func inferredLayoutSizeCanBePassedDirectlyToScrollClamping() {
        let layout = EntityLayoutComponent(spacing: [0, 10], padding: 5)
        let scroll = ScrollContainerComponent(size: [30, 30], offset: [100, 100])
        let bounds = layout.contentSize(for: [[20, 20], [20, 20]])
        #expect(bounds == [30, 60])
        #expect(scroll.clampedOffset(contentSize: bounds) == [0, 30])
    }

    @Test func scrollMetadataAndAxisBitsRoundTripWithValueSemantics() throws {
        let configurations = [
            ScrollContainerComponent(size: [100, 60]),
            ScrollContainerComponent(size: [40, 30], contentSize: [200, 150], axes: .both,
                offset: [12, 34], isEnabled: false, scrollsToFocusedEntity: false),
        ]
        for scroll in configurations {
            let decoded = try JSONDecoder().decode(ScrollContainerComponent.self,
                from: JSONEncoder().encode(scroll))
            #expect(decoded == scroll)
            #expect(Set([scroll, decoded]).count == 1)
            var copy = decoded
            copy.offset = [99, 99]
            #expect(scroll.offset != copy.offset)
        }
        let masks: [ScrollAxes] = [[], .horizontal, .vertical, .both, .init(rawValue: .max)]
        for axes in masks {
            let decoded = try JSONDecoder().decode(ScrollAxes.self, from: JSONEncoder().encode(axes))
            #expect(decoded == axes)
        }
    }
}
