/// Axes along which a scroll container can move its content.
public struct ScrollAxes: OptionSet, Hashable, Codable, Sendable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let horizontal = Self(rawValue: 1 << 0)
    public static let vertical = Self(rawValue: 1 << 1)
    public static let both: Self = [.horizontal, .vertical]
}

/// Configures a centered viewport and positive right/down content offsets.
///
/// The renderer clips content to ``size`` and applies scrolling to child
/// positions. A nil ``contentSize`` asks the renderer to infer content bounds
/// from the entity layout. Explicit layout item sizes bypass external dynamic
/// measurement. Disabling scrolling produces a zero effective offset.
public struct ScrollContainerComponent: Component, Hashable, Codable, Sendable {
    public var size: SIMD2<Float>
    public var contentSize: SIMD2<Float>?
    public var axes: ScrollAxes
    /// Positive values advance the viewport right and down through content.
    public var offset: SIMD2<Float>
    public var isEnabled: Bool
    public var scrollsToFocusedEntity: Bool

    public init(size: SIMD2<Float>, contentSize: SIMD2<Float>? = nil,
                axes: ScrollAxes = .vertical, offset: SIMD2<Float> = .zero,
                isEnabled: Bool = true, scrollsToFocusedEntity: Bool = true) {
        self.size = size
        self.contentSize = contentSize
        self.axes = axes
        self.offset = offset
        self.isEnabled = isEnabled
        self.scrollsToFocusedEntity = scrollsToFocusedEntity
    }

    /// Clamps an offset to resolved content overflow on each enabled axis.
    ///
    /// The caller passes explicit or inferred content bounds as `resolved`.
    /// Negative or nonfinite dimensions and nonfinite offsets become zero
    /// independently per axis. Unknown axis bits do not enable scrolling.
    /// This helper does not mutate the stored offset or content size.
    public func clampedOffset(contentSize resolved: SIMD2<Float>) -> SIMD2<Float> {
        guard isEnabled else { return .zero }
        func dimension(_ value: Float) -> Float {
            value.isFinite && value >= 0 ? value : 0
        }
        var result = SIMD2<Float>.zero
        for axis in 0..<2 where axes.contains(axis == 0 ? .horizontal : .vertical) {
            let overflow = max(0, dimension(resolved[axis]) - dimension(size[axis]))
            let proposed = offset[axis].isFinite ? offset[axis] : 0
            result[axis] = min(max(0, proposed), overflow)
        }
        return result
    }
}
