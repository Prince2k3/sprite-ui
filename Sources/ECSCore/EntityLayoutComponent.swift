/// Arranges participating children using explicit sizes in their parent's local coordinates.
///
/// The renderer resolves each child's ``EntityLayoutItemComponent/size`` or falls
/// back to ``itemSize`` and omits excluded children before calling the helpers.
/// Explicit sizes bypass external dynamic measurement. Layout changes positions
/// only; the renderer preserves each child's scale, rotation, and draw order.
public struct EntityLayoutComponent: Component, Hashable, Codable, Sendable {
    /// Reading order for children, starting at the top left.
    public enum Arrangement: Hashable, Codable, Sendable {
        case row
        case column
        /// Each column and row fits its largest participating item.
        case grid(columns: Int)
    }

    /// Cross-axis alignment: top to bottom for rows, left to right otherwise.
    public enum Alignment: String, Hashable, Codable, Sendable {
        case leading, center, trailing
    }

    public var arrangement: Arrangement
    /// Fallback child size, independent of visual or dynamically measured bounds.
    public var itemSize: SIMD2<Float>
    /// Horizontal and vertical gaps between adjacent tracks.
    public var spacing: SIMD2<Float>
    /// Equal inset on all four sides of the content bounds.
    public var padding: Float
    public var alignment: Alignment
    /// Normalized point in the padded bounds placed at the parent origin.
    /// `[0, 0]` is bottom left; `[1, 1]` is top right.
    public var anchorPoint: SIMD2<Float>
    public var isEnabled: Bool

    public init(arrangement: Arrangement = .column, itemSize: SIMD2<Float> = [80, 44],
                spacing: SIMD2<Float> = [8, 8], padding: Float = 0,
                alignment: Alignment = .leading, anchorPoint: SIMD2<Float> = [0.5, 0.5],
                isEnabled: Bool = true) {
        self.arrangement = arrangement
        self.itemSize = itemSize
        self.spacing = spacing
        self.padding = padding
        self.alignment = alignment
        self.anchorPoint = anchorPoint
        self.isEnabled = isEnabled
    }

    /// Returns item centers in local y-up coordinates, in input reading order.
    ///
    /// Sizes must already be resolved and excluded children removed. Grid items
    /// align horizontally within each column and to the top of each row.
    /// Empty or disabled layouts return no placements. Nonfinite or negative
    /// sizes, spacing, or padding, anchors outside `0...1`, nonpositive grid
    /// column counts, and bounds exceeding finite `Float` range reject the whole layout.
    public func placements(for sizes: [SIMD2<Float>]) -> [SIMD2<Float>] {
        resolvedLayout(for: sizes)?.placements ?? []
    }

    /// Returns padded content bounds, or zero for empty, disabled, or invalid layouts.
    public func contentSize(for sizes: [SIMD2<Float>]) -> SIMD2<Float> {
        resolvedLayout(for: sizes)?.size ?? .zero
    }

    private func resolvedLayout(for sizes: [SIMD2<Float>])
        -> (placements: [SIMD2<Float>], size: SIMD2<Float>)? {
        func validSize(_ size: SIMD2<Float>) -> Bool {
            size.x.isFinite && size.y.isFinite && size.x >= 0 && size.y >= 0
        }
        guard isEnabled, !sizes.isEmpty, validSize(itemSize), validSize(spacing),
              padding.isFinite, padding >= 0, validSize(anchorPoint),
              anchorPoint.x <= 1, anchorPoint.y <= 1,
              sizes.allSatisfy(validSize) else { return nil }

        let columns: Int
        let rows: Int
        switch arrangement {
        case .row:
            columns = sizes.count
            rows = 1
        case .column:
            columns = 1
            rows = sizes.count
        case .grid(let requestedColumns):
            guard requestedColumns > 0 else { return nil }
            // Never allocate empty tracks or add to a potentially maximal Int.
            columns = min(requestedColumns, sizes.count)
            rows = (sizes.count - 1) / columns + 1
        }

        var widths = Array(repeating: Double.zero, count: columns)
        var heights = Array(repeating: Double.zero, count: rows)
        for (index, size) in sizes.enumerated() {
            widths[index % columns] = max(widths[index % columns], Double(size.x))
            heights[index / columns] = max(heights[index / columns], Double(size.y))
        }
        let gap = SIMD2<Double>(Double(spacing.x), Double(spacing.y))
        let inset = Double(padding)
        let width = widths.reduce(0, +) + Double(columns - 1) * gap.x + 2 * inset
        let height = heights.reduce(0, +) + Double(rows - 1) * gap.y + 2 * inset
        let limit = Double(Float.greatestFiniteMagnitude)
        guard width.isFinite, height.isFinite, width <= limit, height <= limit else { return nil }

        var lefts = widths
        var tops = heights
        var cursor = inset
        for column in widths.indices {
            lefts[column] = cursor
            cursor += widths[column] + gap.x
        }
        cursor = inset
        for row in heights.indices {
            tops[row] = cursor
            cursor += heights[row] + gap.y
        }
        let fraction: Double = switch alignment {
        case .leading: 0
        case .center: 0.5
        case .trailing: 1
        }
        let isRow = arrangement == .row
        let originX = width * Double(anchorPoint.x)
        let originY = height * (1 - Double(anchorPoint.y))
        let placements = sizes.enumerated().map { index, size in
            let column = index % columns
            let row = index / columns
            let itemWidth = Double(size.x)
            let itemHeight = Double(size.y)
            let x = lefts[column] + itemWidth / 2
                + (isRow ? 0 : (widths[column] - itemWidth) * fraction)
            let down = tops[row] + itemHeight / 2
                + (isRow ? (heights[row] - itemHeight) * fraction : 0)
            return SIMD2<Float>(Float(x - originX), Float(originY - down))
        }
        return (placements, [Float(width), Float(height)])
    }
}

/// Overrides a child's explicit layout size or omits it from its parent's layout.
///
/// A nil size uses ``EntityLayoutComponent/itemSize``. Explicit sizes bypass
/// external dynamic measurement; they do not resize the child's rendered content.
public struct EntityLayoutItemComponent: Component, Hashable, Codable, Sendable {
    public var size: SIMD2<Float>?
    public var isExcluded: Bool

    public init(size: SIMD2<Float>? = nil, isExcluded: Bool = false) {
        self.size = size
        self.isExcluded = isExcluded
    }
}
