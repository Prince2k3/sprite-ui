/// The meaning of an entity for assistive technologies. This component is
/// independent of pointer targeting and does not move or activate an entity.
/// An explicit component groups its visual subtree, stopping at nested components.
/// Strings are application-localized text; action IDs are stable, nonlocalized keys.
public struct AccessibilityComponent: Component, Hashable, Codable, Sendable {
    public enum Role: String, Codable, Sendable { case text, image, button, adjustable }
    public struct Action: Hashable, Codable, Sendable {
        public var id: String
        public var label: String
        public init(id: String, label: String) { self.id = id; self.label = label }
    }
    public var label: String
    public var value: String?
    public var hint: String?
    public var role: Role
    /// Removes this entire accessibility subtree, including explicit descendants.
    public var isHidden: Bool
    /// Disabled items remain readable, but cannot perform accessibility actions.
    public var isEnabled: Bool
    public var isSelected: Bool
    /// Higher priorities are read first, then top-to-bottom, left-to-right.
    public var sortPriority: Double
    public var actions: [Action]

    public init(label: String, value: String? = nil, hint: String? = nil,
                role: Role = .text, isHidden: Bool = false, isEnabled: Bool = true,
                isSelected: Bool = false, sortPriority: Double = 0, actions: [Action] = []) {
        self.label = label; self.value = value; self.hint = hint; self.role = role
        self.isHidden = isHidden; self.isEnabled = isEnabled; self.isSelected = isSelected
        self.sortPriority = sortPriority; self.actions = actions
    }
}

/// Assistive focus is distinct from a controller's or remote's input focus.
public enum AccessibilityEvents {
    public struct FocusChanged: Event {
        public let entity: Entity
        public let isFocused: Bool
        public let viewportID: String
        public init(entity: Entity, isFocused: Bool, viewportID: String) {
            self.entity = entity; self.isFocused = isFocused; self.viewportID = viewportID
        }
    }
    public struct ActionRequested: Event {
        public enum Action: Hashable, Codable, Sendable {
            case increment, decrement, custom(String)
        }
        public let entity: Entity
        public let action: Action
        public let viewportID: String
        public init(entity: Entity, action: Action, viewportID: String) {
            self.entity = entity; self.action = action; self.viewportID = viewportID
        }
    }
}
