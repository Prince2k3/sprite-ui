/// Resolved collection geometry, independent of entities and rendering.
///
/// Uniform layouts use constant storage. Explicit sizes use item and track metadata,
/// with leading/top alignment and rows/columns sized to their largest item. Adaptive
/// grids divide the viewport width equally and use supplied item heights.
public struct EntityCollectionGeometry: Hashable, Sendable {
    /// The number of logical items.
    public let itemCount: Int
    /// The number of occupied columns, or zero for empty content.
    public let columnCount: Int
    /// The number of occupied rows, or zero for empty content.
    public let rowCount: Int
    /// Padded content bounds in local points.
    public let contentSize: SIMD2<Float>
    private let layout: EntityCollectionLayout
    private let sizes: [SIMD2<Float>]?
    private let lefts: [Double]
    private let tops: [Double]
    private let widths: [Double]
    private let heights: [Double]
    private let extent: SIMD2<Double>

    init?(layout source: EntityCollectionLayout, itemCount: Int, viewportSize: SIMD2<Float>,
          itemSizes overrides: [SIMD2<Float>?]?) {
        guard itemCount >= 0, Self.positive(source.itemSize), Self.nonnegative(source.spacing),
              source.padding.isFinite, source.padding >= 0, Self.nonnegative(viewportSize),
              overrides.map({ $0.count == itemCount }) ?? true else { return nil }
        var resolved = source
        resolved.adaptiveColumns = nil
        let columns: Int
        var adaptive = false
        switch source.arrangement {
        case .row: columns = itemCount
        case .column: columns = min(1, itemCount)
        case .grid(let requested):
            guard requested > 0 else { return nil }
            if let policy = source.adaptiveColumns {
                guard policy.minimumWidth.isFinite, policy.minimumWidth > 0,
                      policy.maximumCount.map({ $0 > 0 }) ?? true else { return nil }
                adaptive = true
                let usable = max(0, Double(viewportSize.x) - 2 * Double(source.padding))
                let gap = Double(source.spacing.x)
                let capacity = max(1, min(itemCount, policy.maximumCount ?? Int.max))
                let fit = ((usable + gap) / (Double(policy.minimumWidth) + gap)).rounded(.down)
                let count = fit >= Double(capacity) ? capacity : max(1, Int(fit))
                columns = min(itemCount, count)
                let width = usable > 0 ? (usable - Double(count - 1) * gap) / Double(count) : Double(policy.minimumWidth)
                guard width > 0, width <= Double(Float.greatestFiniteMagnitude) else { return nil }
                resolved.itemSize.x = Float(width)
                resolved.arrangement = .grid(columns: count)
            } else { columns = min(requested, itemCount) }
        }
        let rows = itemCount == 0 ? 0 : (itemCount - 1) / columns + 1
        self.itemCount = itemCount; columnCount = columns; rowCount = rows; layout = resolved
        guard let overrides, overrides.contains(where: { $0 != nil }) else {
            guard let content = resolved.contentSize(itemCount: itemCount) else { return nil }
            sizes = nil; lefts = []; tops = []; widths = []; heights = []
            contentSize = content; extent = SIMD2<Double>(content)
            return
        }
        var actual: [SIMD2<Float>] = []
        actual.reserveCapacity(itemCount)
        var widths = Array(repeating: Double.zero, count: columns)
        var heights = Array(repeating: Double.zero, count: rows)
        for (index, override) in overrides.enumerated() {
            var size = override ?? resolved.itemSize
            guard Self.positive(size) else { return nil }
            if adaptive { size.x = resolved.itemSize.x }
            actual.append(size)
            widths[index % columns] = max(widths[index % columns], Double(size.x))
            heights[index / columns] = max(heights[index / columns], Double(size.y))
        }
        guard let x = Self.tracks(widths, gap: Double(resolved.spacing.x), inset: Double(resolved.padding)),
              let y = Self.tracks(heights, gap: Double(resolved.spacing.y), inset: Double(resolved.padding)) else { return nil }
        sizes = actual; self.widths = widths; self.heights = heights
        lefts = x.starts; tops = y.starts; extent = [x.length, y.length]
        contentSize = SIMD2<Float>(extent)
    }

    /// Returns the actual cell dimensions, or nil for an invalid index.
    public func size(at index: Int) -> SIMD2<Float>? {
        guard index >= 0, index < itemCount else { return nil }
        return sizes?[index] ?? layout.itemSize
    }

    /// Returns the item's top-left corner in x-right, y-down content coordinates.
    public func itemOrigin(at index: Int) -> SIMD2<Float>? {
        guard index >= 0, index < itemCount else { return nil }
        guard sizes != nil else { return layout.itemOrigin(at: index, itemCount: itemCount) }
        return [Float(lefts[index % columnCount]), Float(tops[index / columnCount])]
    }

    /// Returns the item's center in centered, y-up content coordinates.
    public func position(at index: Int) -> SIMD2<Float>? {
        guard let size = size(at: index) else { return nil }
        guard sizes != nil else { return layout.position(at: index, itemCount: itemCount) }
        return [Float(lefts[index % columnCount] + Double(size.x) / 2 - extent.x / 2),
                Float(extent.y / 2 - tops[index / columnCount] - Double(size.y) / 2)]
    }

    /// Returns a sequential or same-track spatial neighbor in reading order.
    public func neighbor(of index: Int, direction: EntityFocusDirection, wraps: Bool = false) -> Int? {
        // Track topology is independent of defaults overridden by explicit sizes.
        let navigation = EntityCollectionLayout(arrangement: layout.arrangement, itemSize: [1, 1], spacing: .zero)
        return navigation.neighbor(of: index, direction: direction, itemCount: itemCount, wraps: wraps)
    }

    /// Returns visible indices and neighboring tracks without exceeding the result budget.
    /// Touching edges and empty gaps do not seed overscan. Invalid arguments or a
    /// result larger than `maximumCount` return nil, never a truncated result.
    /// - Complexity: Uniform queries use O(returned cells) time. Variable queries
    ///   use O(log tracks + intersecting-track cells + buffered cells) time.
    public func visibleIndices(viewportSize: SIMD2<Float>, offset: SIMD2<Float>, overscan: Int = 0,
                               maximumCount: Int) -> [Int]? {
        guard Self.nonnegative(viewportSize), Self.nonnegative(offset), overscan >= 0, maximumCount >= 0 else { return nil }
        guard sizes != nil else {
            return layout.visibleIndices(itemCount: itemCount, viewportSize: viewportSize, offset: offset,
                                         overscan: overscan, maximumCount: maximumCount)
        }
        guard itemCount > 0, viewportSize.x > 0, viewportSize.y > 0 else { return [] }
        guard let columns = Self.intersecting(lefts, lengths: widths, offset: Double(offset.x), length: Double(viewportSize.x)),
              let rows = Self.intersecting(tops, lengths: heights, offset: Double(offset.y), length: Double(viewportSize.y)) else { return [] }
        let x = Double(offset.x), y = Double(offset.y)
        var result: [Int] = []
        result.reserveCapacity(min(maximumCount, 64))
        var firstColumn = columnCount, lastColumn = 0, firstRow = rowCount, lastRow = 0
        for row in rows {
            let base = row * columnCount
            for column in columns where column < itemCount - base {
                let index = base + column
                let size = sizes![index]
                let left = lefts[column], top = tops[row]
                // Relative comparisons retain short viewports at large offsets.
                guard left - x < Double(viewportSize.x), left + Double(size.x) > x,
                      top - y < Double(viewportSize.y), top + Double(size.y) > y else { continue }
                if overscan == 0 {
                    guard result.count < maximumCount else { return nil }
                    result.append(index)
                }
                firstColumn = min(firstColumn, column); lastColumn = max(lastColumn, column + 1)
                firstRow = min(firstRow, row); lastRow = max(lastRow, row + 1)
            }
        }
        guard overscan > 0 else { return result }
        guard firstRow < lastRow, firstColumn < lastColumn else { return [] }
        let expandedColumns = Self.expanded(firstColumn..<lastColumn, by: overscan, limit: columnCount)
        let expandedRows = Self.expanded(firstRow..<lastRow, by: overscan, limit: rowCount)
        let fullRows = expandedRows.count - 1
        let finalBase = (expandedRows.upperBound - 1) * columnCount
        let finalLength = max(0, min(expandedColumns.upperBound, itemCount - finalBase) - expandedColumns.lowerBound)
        // Occupied counts are bounded by itemCount, including a partial final row.
        let count = fullRows * expandedColumns.count + finalLength
        guard count <= maximumCount, count <= (Int.max - MemoryLayout<Int>.stride) / MemoryLayout<Int>.stride else { return nil }
        result.reserveCapacity(count)
        for row in expandedRows {
            let base = row * columnCount
            for column in expandedColumns where column < itemCount - base { result.append(base + column) }
        }
        return result
    }

    private static func positive(_ value: SIMD2<Float>) -> Bool {
        nonnegative(value) && value.x > 0 && value.y > 0
    }
    private static func nonnegative(_ value: SIMD2<Float>) -> Bool {
        value.x.isFinite && value.y.isFinite && value.x >= 0 && value.y >= 0
    }
    private static func tracks(_ lengths: [Double], gap: Double, inset: Double) -> (starts: [Double], length: Double)? {
        var starts: [Double] = []
        starts.reserveCapacity(lengths.count)
        var cursor = inset
        for (index, length) in lengths.enumerated() {
            if index > 0 { cursor += gap }
            starts.append(cursor)
            let end = cursor + length
            guard end > cursor else { return nil }
            cursor = end
        }
        let total = lengths.isEmpty ? 0 : cursor + inset
        guard total.isFinite, total <= Double(Float.greatestFiniteMagnitude) else { return nil }
        return (starts, total)
    }
    private static func intersecting(_ starts: [Double], lengths: [Double], offset: Double, length: Double) -> Range<Int>? {
        var lower = 0, upper = starts.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if starts[middle] + lengths[middle] <= offset { lower = middle + 1 } else { upper = middle }
        }
        let first = lower
        upper = starts.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if starts[middle] - offset < length { lower = middle + 1 } else { upper = middle }
        }
        return first < lower ? first..<lower : nil
    }
    private static func expanded(_ range: Range<Int>, by amount: Int, limit: Int) -> Range<Int> {
        (range.lowerBound - min(range.lowerBound, amount))..<(range.upperBound + min(limit - range.upperBound, amount))
    }
}
