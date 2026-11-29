/// Lets an entity, and everything under it, receive targeted gestures such as
/// `SpatialTapGesture().targetedToAnyEntity()`.
///
/// Like RealityKit, the component applies to the whole subtree: put it on a parent and
/// its children become targets too. A descendant with its own component overrides it,
/// so `InputTargetComponent(isEnabled: false)` opts a child out.
/// Add ``AccessibilityComponent`` separately to describe the entity for assistive
/// technologies. Accessibility labels and actions do not require a pointer target.
///
/// The backend uses explicit collision shapes, then physics shapes. Sprite bounds
/// remain a compatibility fallback for hierarchies without a collider.
///
/// Add ``ManipulationComponent`` to opt a pickable entity into GameView's automatic
/// dragging, rotation, and scaling. Pickability alone never changes its transform.
///
/// This component controls entity-targeted gestures, independently of game actions
/// resolved by ``InputController``. It is not required for keyboard, controller,
/// or virtual action bindings. Disabling a target does not disable a player's
/// movement or firing actions; use action contexts or the controller's enablement
/// for that policy. A host's focus or inspection cancellation clears both paths.
///
/// Attach an entity focus controller to GameView for keyboard, controller,
/// and programmatic navigation. Lower `focusOrder` values are visited first;
/// `isDefaultFocus` marks a preferred initial target.
///
/// On tvOS, an enabled target also participates in native remote focus. Its
/// eligible descendants form one focus item; a descendant with its own component
/// forms a separate item. Set `isFocusEnabled` to false to retain pointer targeting
/// without creating a remote focus item. Observe `InputEvents` for focus and activation.
public struct InputTargetComponent: Component, Equatable, Sendable, Codable {
    public var isEnabled: Bool
    /// Whether native focus navigation may select this target. Defaults to true.
    public var isFocusEnabled: Bool
    /// The target's navigation order, before geometry and identity break ties.
    public var focusOrder: Int
    /// Whether initial navigation should prefer this target within its focus group.
    public var isDefaultFocus: Bool

    public init(isEnabled: Bool = true, isFocusEnabled: Bool = true,
                focusOrder: Int = 0, isDefaultFocus: Bool = false) {
        self.isEnabled = isEnabled
        self.isFocusEnabled = isFocusEnabled
        self.focusOrder = focusOrder
        self.isDefaultFocus = isDefaultFocus
    }

    private enum CodingKeys: String, CodingKey { case isEnabled, isFocusEnabled, focusOrder, isDefaultFocus }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try values.decode(Bool.self, forKey: .isEnabled)
        isFocusEnabled = try values.decodeIfPresent(Bool.self, forKey: .isFocusEnabled) ?? true
        focusOrder = try values.decodeIfPresent(Int.self, forKey: .focusOrder) ?? 0
        isDefaultFocus = try values.decodeIfPresent(Bool.self, forKey: .isDefaultFocus) ?? false
    }
}

/// A sequential or spatial direction for entity focus navigation.
public enum EntityFocusDirection: String, Codable, Sendable, CaseIterable {
    /// The next target in navigation order.
    case next
    /// The previous target in navigation order.
    case previous
    /// A target above the current target.
    case up
    /// A target below the current target.
    case down
    /// A target to the left of the current target.
    case left
    /// A target to the right of the current target.
    case right
}

/// Entity input delivered by a platform's native focus and activation adapter.
public enum InputEvents {
    /// A semantic request to cancel or dismiss the current focus context.
    /// Handling this event is independent of pointer targeting.
    public struct CancelRequested: Event {
        /// The focused entity, when one is available.
        public let entity: Entity?
        /// The focus group's boundary entity, when one is available.
        public let group: Entity?
        /// The viewport receiving the request, when one is available.
        public let viewportID: String?

        /// Creates a cancellation request with optional focus context.
        public init(entity: Entity? = nil, group: Entity? = nil, viewportID: String? = nil) {
            self.entity = entity
            self.group = group
            self.viewportID = viewportID
        }
    }

    /// Published from the target when it gains or loses entity navigation focus.
    public struct FocusChanged: Event {
        public let entity: Entity
        public let isFocused: Bool
        public let viewportID: String?
        public init(entity: Entity, isFocused: Bool, viewportID: String? = nil) {
            self.entity = entity; self.isFocused = isFocused; self.viewportID = viewportID
        }
    }

    /// Published once when Select is released on the still-focused target, or when
    /// an accessible button receives its default assistive activation.
    /// Cancellation or a changed/disabled target never activates the replacement.
    public struct Activated: Event {
        public let entity: Entity
        public let viewportID: String?
        public init(entity: Entity, viewportID: String? = nil) {
            self.entity = entity; self.viewportID = viewportID
        }
    }
}

extension Entity {
    /// Whether targeted gestures can hit this entity: the nearest
    /// ``InputTargetComponent`` on it or an ancestor is enabled.
    public var isInputTarget: Bool {
        guard isEnabledInHierarchy else { return false }
        var current: Entity? = self
        while let entity = current {
            if let target = entity.components[InputTargetComponent.self] {
                return target.isEnabled
            }
            current = entity.parent
        }
        return false
    }
}
