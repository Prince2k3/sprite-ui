/// Configures fixed-cell collection layout and virtualization on an entity.
///
/// The runtime controller owns the dataset, count, identifiers, and callbacks.
/// This component contains only serializable configuration with value semantics.
public struct EntityCollectionComponent: Component, Hashable, Codable, Sendable {
    /// Uniform-cell geometry used to place and navigate collection items.
    public var layout: EntityCollectionLayout
    /// Number of neighboring tracks to include beyond intersecting cells.
    /// Negative values are invalid and rejected by layout visibility queries.
    public var overscan: Int
    /// Whether the runtime should apply collection layout and virtualization.
    public var isEnabled: Bool

    /// Creates collection configuration without retaining dataset or runtime state.
    public init(layout: EntityCollectionLayout = .init(), overscan: Int = 1,
                isEnabled: Bool = true) {
        self.layout = layout
        self.overscan = overscan
        self.isEnabled = isEnabled
    }
}
