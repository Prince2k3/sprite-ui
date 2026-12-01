/// Collection layout configuration, with a fast path for uniformly sized cells.
///
/// Cells follow top-first, row-major reading order. Positions use centered,
/// y-up content coordinates; origins and viewport offsets use top-left, y-down
/// coordinates. Fixed-cell helpers require no storage proportional to the dataset.
/// Use ``resolved(itemCount:viewportSize:itemSizes:)`` for adaptive columns or
/// explicit sizes. Invalid configuration is preserved and rejected by queries.
public struct EntityCollectionLayout: Hashable, Codable, Sendable {
    /// Viewport-dependent grid columns that divide the usable width equally.
    public struct AdaptiveColumns: Hashable, Codable, Sendable {
        /// Preferred minimum width. A single column may shrink in a narrow viewport.
        public var minimumWidth: Float
        /// An optional upper bound on the number of columns.
        public var maximumCount: Int?

        /// Creates adaptive column sizing; resolution rejects invalid values.
        public init(minimumWidth: Float, maximumCount: Int? = nil) {
            self.minimumWidth = minimumWidth; self.maximumCount = maximumCount
        }
    }
    /// The spatial arrangement, with grid columns clamped to the item count.
    public var arrangement: EntityLayoutComponent.Arrangement
    /// Fixed cell dimensions. Both components must be finite and strictly positive.
    public var itemSize: SIMD2<Float>
    /// Finite, nonnegative horizontal and vertical gaps between cells.
    public var spacing: SIMD2<Float>
    /// Equal finite, nonnegative inset on every side of nonempty content.
    public var padding: Float
    /// Optional adaptive sizing for a grid. Rows and columns retain their fixed behavior.
    /// Resolve adaptive layouts with ``resolved(itemCount:viewportSize:itemSizes:)``.
    public var adaptiveColumns: AdaptiveColumns?

    /// Creates fixed-cell geometry. Queries validate configuration before use.
    public init(arrangement: EntityLayoutComponent.Arrangement = .column,
                itemSize: SIMD2<Float> = [80, 44], spacing: SIMD2<Float> = [8, 8],
                padding: Float = 0, adaptiveColumns: AdaptiveColumns? = nil) {
        self.arrangement = arrangement
        self.itemSize = itemSize
        self.spacing = spacing
        self.padding = padding
        self.adaptiveColumns = adaptiveColumns
    }

    /// Creates a grid whose columns fill the usable viewport width.
    /// Explicit item sizes supply heights; this grid owns each item's width.
    public static func adaptiveGrid(minimumItemWidth: Float, itemHeight: Float = 44,
                                    maximumColumns: Int? = nil, spacing: SIMD2<Float> = [8, 8],
                                    padding: Float = 0) -> Self {
        Self(arrangement: .grid(columns: 1), itemSize: [minimumItemWidth, itemHeight],
             spacing: spacing, padding: padding,
             adaptiveColumns: .init(minimumWidth: minimumItemWidth, maximumCount: maximumColumns))
    }

    /// Resolves viewport-dependent columns and optional per-item size overrides.
    /// Nil entries use ``itemSize``. Non-nil arrays must match the item count.
    /// Invalid, overflowing, or unrepresentable geometry returns nil.
    /// - Complexity: O(1) for uniform cells; O(item count) for explicit sizes.
    public func resolved(itemCount: Int, viewportSize: SIMD2<Float>,
                         itemSizes: [SIMD2<Float>?]? = nil) -> EntityCollectionGeometry? {
        EntityCollectionGeometry(layout: self, itemCount: itemCount, viewportSize: viewportSize, itemSizes: itemSizes)
    }

    /// Returns padded bounds, or nil for invalid configuration, negative counts,
    /// or bounds exceeding finite `Float` range. Valid empty content is zero.
    public func contentSize(itemCount: Int) -> SIMD2<Float>? {
        guard let geometry = geometry(itemCount: itemCount) else { return nil }
        return SIMD2<Float>(geometry.size)
    }

    /// Returns the cell center in y-up coordinates with content anchor `[0.5, 0.5]`.
    /// Invalid geometry or an index outside `0..<itemCount` returns nil.
    public func position(at index: Int, itemCount: Int) -> SIMD2<Float>? {
        guard let geometry = geometry(itemCount: itemCount),
              index >= 0, index < itemCount else { return nil }
        let origin = origin(at: index, geometry: geometry)
        let center = origin + SIMD2<Double>(itemSize) / 2
        return [Float(center.x - geometry.size.x / 2),
                Float(geometry.size.y / 2 - center.y)]
    }

    /// Returns the cell's top-left corner in x-right, y-down content coordinates,
    /// including padding. Invalid geometry or an out-of-range index returns nil.
    public func itemOrigin(at index: Int, itemCount: Int) -> SIMD2<Float>? {
        guard let geometry = geometry(itemCount: itemCount),
              index >= 0, index < itemCount else { return nil }
        return SIMD2<Float>(origin(at: index, geometry: geometry))
    }

    /// Returns sorted row-major indices intersecting the viewport, expanded by
    /// `overscan` tracks on each side and clipped to occupied cells.
    ///
    /// Intersection requires positive area: touching edges, spacing gaps, padding,
    /// and an unoccupied final-row cell do not seed overscan. Offsets are absolute
    /// content coordinates and are not clamped to the scrollable range.
    ///
    /// Viewport dimensions and offsets must be finite and nonnegative. Overscan
    /// and the result budget must be nonnegative. Invalid geometry, invalid
    /// arguments, or a result exceeding `maximumCount` or representable array
    /// storage returns nil; results are never truncated. Empty content, a zero
    /// viewport dimension, or no cell intersection returns an empty array.
    ///
    /// Time and storage are proportional to the returned cells, including
    /// overscan. The complete result count is checked before allocation or walking.
    public func visibleIndices(itemCount: Int, viewportSize: SIMD2<Float>,
                               offset: SIMD2<Float>, overscan: Int = 1,
                               maximumCount: Int) -> [Int]? {
        guard let geometry = geometry(itemCount: itemCount),
              validNonnegative(viewportSize), validNonnegative(offset),
              overscan >= 0, maximumCount >= 0 else { return nil }
        guard itemCount > 0, viewportSize.x > 0, viewportSize.y > 0 else { return [] }

        guard let columns = intersectingTracks(count: geometry.columns,
                  start: Double(offset.x), length: Double(viewportSize.x),
                  cell: Double(itemSize.x), gap: Double(spacing.x)),
              let rows = intersectingTracks(count: geometry.rows,
                  start: Double(offset.y), length: Double(viewportSize.y),
                  cell: Double(itemSize.y), gap: Double(spacing.y)),
              occupiedCount(columns: columns, rows: rows, geometry: geometry,
                  itemCount: itemCount) > 0 else { return [] }

        let expandedColumns = expanded(columns, by: overscan, limit: geometry.columns)
        let expandedRows = expanded(rows, by: overscan, limit: geometry.rows)
        let count = occupiedCount(columns: expandedColumns, rows: expandedRows,
                                  geometry: geometry, itemCount: itemCount)
        guard count <= maximumCount,
              count <= (Int.max - MemoryLayout<Int>.stride) / MemoryLayout<Int>.stride else { return nil }

        var result: [Int] = []
        result.reserveCapacity(count)
        for row in expandedRows {
            // Valid row starts cannot exceed the last occupied index.
            let start = row * geometry.columns
            let endColumn = min(expandedColumns.upperBound, itemCount - start)
            guard expandedColumns.lowerBound < endColumn else { continue }
            for column in expandedColumns.lowerBound..<endColumn {
                result.append(start + column)
            }
        }
        return result
    }

    /// Returns a sequential or spatial neighbor without materializing the dataset.
    ///
    /// Next/previous traverse reading order and optionally wrap across the full
    /// collection. Arrows stay within their row or column and optionally wrap to
    /// the opposite end of that lane. Vertical grid movement selects the nearest
    /// occupied column in a partial final row, including when wrapping.
    /// A missing neighbor, a move back to the same cell, invalid geometry, or an
    /// invalid source index returns nil. Rows have no vertical neighbors and
    /// columns have no horizontal neighbors.
    public func neighbor(of index: Int, direction: EntityFocusDirection, itemCount: Int,
                         wraps: Bool = false) -> Int? {
        guard let geometry = geometry(itemCount: itemCount),
              index >= 0, index < itemCount, itemCount > 1 else { return nil }
        switch direction {
        case .next:
            return index < itemCount - 1 ? index + 1 : (wraps ? 0 : nil)
        case .previous:
            return index > 0 ? index - 1 : (wraps ? itemCount - 1 : nil)
        case .left, .right:
            let column = index % geometry.columns
            let start = index - column
            let length = min(geometry.columns, itemCount - start)
            guard length > 1 else { return nil }
            if direction == .left {
                return column > 0 ? index - 1 : (wraps ? start + length - 1 : nil)
            }
            return column < length - 1 ? index + 1 : (wraps ? start : nil)
        case .up, .down:
            guard geometry.rows > 1 else { return nil }
            let row = index / geometry.columns
            let targetRow: Int
            if direction == .up {
                guard row > 0 || wraps else { return nil }
                targetRow = row > 0 ? row - 1 : geometry.rows - 1
            } else {
                guard row < geometry.rows - 1 || wraps else { return nil }
                targetRow = row < geometry.rows - 1 ? row + 1 : 0
            }
            let start = targetRow * geometry.columns
            let length = min(geometry.columns, itemCount - start)
            return start + min(index % geometry.columns, length - 1)
        }
    }

    private struct Geometry {
        let columns: Int
        let rows: Int
        let size: SIMD2<Double>
    }

    private func validNonnegative(_ value: SIMD2<Float>) -> Bool {
        value.x.isFinite && value.y.isFinite && value.x >= 0 && value.y >= 0
    }

    private func geometry(itemCount: Int) -> Geometry? {
        if case .grid = arrangement, adaptiveColumns != nil { return nil }
        guard itemCount >= 0, validNonnegative(itemSize), itemSize.x > 0, itemSize.y > 0,
              validNonnegative(spacing), padding.isFinite, padding >= 0 else { return nil }
        let columns: Int
        let rows: Int
        switch arrangement {
        case .row:
            columns = itemCount
            rows = itemCount == 0 ? 0 : 1
        case .column:
            columns = itemCount == 0 ? 0 : 1
            rows = itemCount
        case .grid(let requestedColumns):
            guard requestedColumns > 0 else { return nil }
            columns = min(requestedColumns, itemCount)
            rows = itemCount == 0 ? 0 : (itemCount - 1) / columns + 1
        }
        guard itemCount > 0 else { return Geometry(columns: columns, rows: rows, size: .zero) }
        // Double intermediates accommodate every Int/Float product without
        // overflow. Do not convert counts through Float, or add Int track counts.
        let width = Double(columns) * Double(itemSize.x)
            + Double(columns - 1) * Double(spacing.x) + 2 * Double(padding)
        let height = Double(rows) * Double(itemSize.y)
            + Double(rows - 1) * Double(spacing.y) + 2 * Double(padding)
        let limit = Double(Float.greatestFiniteMagnitude)
        guard width <= limit, height <= limit else { return nil }
        return Geometry(columns: columns, rows: rows, size: [width, height])
    }

    private func origin(at index: Int, geometry: Geometry) -> SIMD2<Double> {
        let step = SIMD2<Double>(itemSize) + SIMD2<Double>(spacing)
        return [Double(padding) + Double(index % geometry.columns) * step.x,
                Double(padding) + Double(index / geometry.columns) * step.y]
    }

    private func intersectingTracks(count: Int, start: Double, length: Double,
                                    cell: Double, gap: Double) -> Range<Int>? {
        let step = cell + gap
        let inset = Double(padding)
        if start < inset {
            // Subtract the inset before adding start so a small positive
            // intersection survives when length and padding are both huge.
            let end = clampedTrack(((length - inset + start) / step).rounded(.up), count: count)
            return end > 0 ? 0..<end : nil
        }

        // Work relative to the starting track rather than adding length to a
        // potentially huge offset. A one-unit viewport at 2^62 must not vanish.
        let distance = start - inset
        let quotient = (distance / step).rounded(.down)
        guard quotient <= Double(Int.max) else { return nil }
        // Use an exactly representable starting integer even if division rounded
        // upward to 2^63. The fused remainder corrects division's rounding error.
        let estimate = quotient < Double(Int.max) ? Int(quotient) : Int.max - 2047
        let recovered = distance - start
        let distanceError = (start - (distance - recovered)) - (inset + recovered)
        let residual = distance.addingProduct(-Double(estimate), step) + distanceError
        let adjustment = (residual / step).rounded(.down)
        guard let correction = Int(exactly: adjustment) else { return nil }
        let (base, overflow) = estimate.addingReportingOverflow(correction)
        guard !overflow, base >= 0, base < count else { return nil }
        let remainder = residual.addingProduct(-adjustment, step)

        // Strict inequalities exclude touching edges and spacing gaps. Add
        // integer track deltas only after computing the local viewport extent.
        let first = remainder < cell ? base : base + 1
        let span = ((remainder + length) / step).rounded(.up)
        let end = base + clampedTrack(span, count: count - base)
        return first < end ? first..<end : nil
    }

    private func clampedTrack(_ value: Double, count: Int) -> Int {
        // Double(Int.max) rounds upward; compare before converting to Int.
        // Clamp in integer space because Double(count) can also round downward.
        if value <= 0 { return 0 }
        if value >= Double(Int.max) { return count }
        return min(Int(value), count)
    }

    private func expanded(_ range: Range<Int>, by overscan: Int, limit: Int) -> Range<Int> {
        let first = range.lowerBound - min(range.lowerBound, overscan)
        let end = range.upperBound + min(limit - range.upperBound, overscan)
        return first..<end
    }

    private func occupiedCount(columns: Range<Int>, rows: Range<Int>, geometry: Geometry,
                               itemCount: Int) -> Int {
        // Only the final selected row can be partial. Every other product is
        // bounded by itemCount, even when the enclosing track rectangle is not.
        let fullRows = rows.count - 1
        let lastStart = (rows.upperBound - 1) * geometry.columns
        let lastLength = max(0, min(columns.upperBound, itemCount - lastStart) - columns.lowerBound)
        return fullRows * columns.count + lastLength
    }
}
