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
/// On tvOS, an enabled target also participates in native remote focus. Its
/// eligible descendants form one focus item; a descendant with its own component
/// forms a separate item. Set `isFocusEnabled` to false to retain pointer targeting
/// without creating a remote focus item. Observe `InputEvents` for focus and activation.
public struct InputTargetComponent: Component, Equatable, Sendable, Codable {
    public var isEnabled: Bool
    /// Whether native focus navigation may select this target. Defaults to true.
    public var isFocusEnabled: Bool

    public init(isEnabled: Bool = true, isFocusEnabled: Bool = true) {
        self.isEnabled = isEnabled
        self.isFocusEnabled = isFocusEnabled
    }

    private enum CodingKeys: String, CodingKey { case isEnabled, isFocusEnabled }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        isEnabled = try values.decode(Bool.self, forKey: .isEnabled)
        isFocusEnabled = try values.decodeIfPresent(Bool.self, forKey: .isFocusEnabled) ?? true
    }
}

/// Entity input delivered by a platform's native focus and activation adapter.
public enum InputEvents {
    /// Published from the target when it gains or loses remote focus.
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
