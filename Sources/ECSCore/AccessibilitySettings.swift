/// Accessibility preferences supplied by the host to a game renderer.
/// These affect presentation without changing gameplay or simulation timing.
public struct GameAccessibilitySettings: Codable, Hashable, Sendable {
    /// Suppresses camera shake and decorative particle effects.
    public var reduceMotion: Bool

    public init(reduceMotion: Bool = false) {
        self.reduceMotion = reduceMotion
    }
}
