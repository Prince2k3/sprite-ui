/// A subtree boundary for focus navigation and semantic modal presentation.
///
/// Place this component on a parent to configure its navigation context. Nested
/// groups define their own boundaries. This metadata does not enable, disable,
/// or block pointer targeting; use ``InputTargetComponent`` for pointer policy.
public struct FocusGroupComponent: Component, Hashable, Codable, Sendable {
    /// The application's semantic identifier for this group.
    public var id: String
    /// Whether this group participates in focus navigation.
    public var isEnabled: Bool
    /// Whether this group requests an exclusive semantic focus context.
    public var isModal: Bool
    /// Whether navigation may continue from one edge to the opposite edge.
    public var wrapsNavigation: Bool
    /// The group's precedence when the controller chooses a focus context.
    public var priority: Int

    /// Creates a subtree focus boundary with optional modal and wrapping behavior.
    public init(id: String, isEnabled: Bool = true, isModal: Bool = false,
                wrapsNavigation: Bool = false, priority: Int = 0) {
        self.id = id
        self.isEnabled = isEnabled
        self.isModal = isModal
        self.wrapsNavigation = wrapsNavigation
        self.priority = priority
    }
}
