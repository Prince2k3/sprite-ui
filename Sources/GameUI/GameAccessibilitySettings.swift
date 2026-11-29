import ECSCore
import SwiftUI

private struct GameAccessibilitySettingsKey: EnvironmentKey {
    static let defaultValue: GameAccessibilitySettings? = nil
}

extension EnvironmentValues {
    var gameAccessibilityOverrides: GameAccessibilitySettings? {
        get { self[GameAccessibilitySettingsKey.self] }
        set { self[GameAccessibilitySettingsKey.self] = newValue }
    }
}

extension View {
    /// Adds game-specific accessibility preferences to a GameView's host settings.
    /// Enabling Reduce Motion here also works for previews and in-game preferences;
    /// disabling it never overrides an enabled system Reduce Motion preference.
    public func gameAccessibilitySettings(_ settings: GameAccessibilitySettings) -> some View {
        environment(\.gameAccessibilityOverrides, settings)
    }
}
