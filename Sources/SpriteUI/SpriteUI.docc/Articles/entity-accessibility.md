# Make game entities accessible

Give meaningful game items an `AccessibilityComponent`. `GameView` projects
these semantics into native SwiftUI accessibility elements over the artwork.
Use **SpriteUICore** for the engine alone or **SpriteUI** for the full library;
see <doc:package-products-and-dependencies>.

## Describe meaning separately from input

The default role is `.text`. Use `.image` for meaningful artwork, `.button` for
activation, and `.adjustable` for increment and decrement. Supply localized
labels, values, hints, and action labels. Custom-action IDs are stable,
nonlocalized keys. A blank label falls back to the entity name; items without
either are omitted.

This factory creates a button and an adjustable item with a custom action.
Both have visible text and artwork that supplies their semantic frames.

```swift
import SpriteUICore

@MainActor
func makeAccessibleItems() -> [Entity] {
    let treasure = Entity(name: "Treasure", components:
        SpriteComponent(color: .yellow, size: [160, 44]),
        TextComponent("Collect treasure", color: .black),
        InputTargetComponent(),
        AccessibilityComponent(label: "Collect treasure", value: "0 coins",
                               role: .button))
    let charge = Entity(name: "Charge", components:
        TextComponent("Charge: 1 of 3"),
        AccessibilityComponent(label: "Treasure charge", value: "1 of 3",
            role: .adjustable,
            actions: [.init(id: "fill-charge", label: "Fully charge")]))
    charge.position = [0, -60]
    return [treasure, charge]
}
```

An explicit component groups its visual subtree, stopping at descendants with
their own semantic components. Decorative children need no duplicate semantics.
`TextComponent` alone does not opt into the semantic tree. Update visible text
and accessible values together as game state changes.

`InputTargetComponent` independently enables ordinary pointer targeting and tvOS
remote focus. Accessibility needs neither an input target nor a collider, and
does not synthesize pointer contacts. On supported non-TV platforms, including
Watch, use `TapGesture().targetedToAnyEntity()` for ordinary taps. On tvOS, the
native remote adapter already publishes activation on Select release.

## Handle semantic events

Button activation publishes `InputEvents.Activated`. Adjustments publish
`AccessibilityEvents.ActionRequested` with `.increment` or `.decrement`; named
actions use `.custom(id)`. Retain subscriptions while the scene needs them.
This independently usable helper observes one entity's events:

```swift
import SpriteUICore

@MainActor
public func observeAccessibleItem(
    content: GameViewContent, entity: Entity
) -> [EventSubscription] {
    [
        content.subscribe(to: InputEvents.Activated.self, on: entity) { event in
            print("Activated", event.entity.name, event.viewportID ?? "main")
        },
        content.subscribe(to: AccessibilityEvents.ActionRequested.self, on: entity) { event in
            switch event.action {
            case .increment: print("Increase value")
            case .decrement: print("Decrease value")
            case .custom("fill-charge"): print("Set full charge")
            case .custom: break
            }
        }
    ]
}
```

In game rules, clamp values, recognize custom IDs, and update the components.
Route ordinary taps to the same activation event or game rule. Guard your own
application-published events against pause and disablement too.

`AccessibilityEvents.FocusChanged` reports assistive focus and its `viewportID`;
`InputEvents.FocusChanged` instead describes tvOS remote input focus. When
assistive focus owns an interactive button, adjustable item, or item with custom
actions, `GameView` suppresses native gameplay bindings for that host.
Existing cancellation and neutral-before-resume safety prevent held controls
from immediately triggering gameplay on return. Read-only text focus does not
claim input.

## Respect Reduce Motion

`GameView` automatically reads the system's `accessibilityReduceMotion`.
`content.accessibilitySettings` provides the effective read-only
`GameAccessibilitySettings` in make/update closures. Use the public modifier
for an additive override; it cannot disable the system preference:

```swift
import SpriteUICore
import SwiftUI

@MainActor
struct MotionAwareGame: View {
    @State private var forceReduceMotion = false

    var body: some View {
        VStack {
            GameView { content in
                content.add(Entity(components:
                    TextComponent("Ready"),
                    AccessibilityComponent(label: "Ready")))
            }
            .frame(height: 184)
            .gameAccessibilitySettings(.init(reduceMotion: forceReduceMotion))
            Toggle("Force Reduce Motion", isOn: $forceReduceMotion)
        }
    }
}
```

Reduce Motion suppresses **all `ParticleEmitterComponent` effects and camera
shake**, without changing the gameplay clock, time scale, or physics. Respect
it in your own decorative animations and retain essential feedback such as
readable scores. The system environment value itself is read-only.

## Preserve readable lifecycle state

- `isHidden` removes the whole semantic subtree, including explicit descendants;
  it does not hide artwork or disable ordinary gameplay input.
- `isEnabled: false` keeps semantics readable but blocks assistive actions.
  Synchronize pointer targets and game rules when all input should be disabled.
  `Entity.isEnabled` instead suspends the subtree and removes its visible semantics.
- Pause or zero time scale blocks assistive game actions while preserving readable
  items. Native SwiftUI controls can still resume or reset the game.
- `isSelected` adds the selected trait. Higher `sortPriority` reads first, then
  top-to-bottom, left-to-right geometry; it does not choose remote focus.

Retained actions revalidate entity and viewport state. Removed, replaced,
hidden, inactive, or blocked entries cannot act through stale references.
Inactive presentation, level input blocking, modal attachments, and debug
picking can suspend interaction. Snapshots automatically register
`AccessibilityComponent`; runtime subscriptions still need scene setup.

## Check geometry and the complete sample

Semantic frames use visible sprites, text, shapes, and filled tiles in
interactive viewports. An explicit collider supplies fallback geometry when an
entity has no artwork components of its own. Empty entities without artwork or a
collider provide no frame; read-only panes are excluded. Frames are conservative rectangles.
Masks use a bounded visibility sample grid, so tiny exposed fragments may be
omitted. Opaque artwork alone is not a modal input barrier: use host input
blocking for modal UI. Check frames with Accessibility Inspector per platform.

The complete [treasure sample source](https://github.com/Prince2k3/sprite-ui/blob/main/Examples/Accessibility/App/TreasureDemo.swift)
is in `Examples/Accessibility`. Generate with
`xcodegen generate --spec Examples/Accessibility/project.yml`, then open
`Examples/Accessibility/Accessibility.xcodeproj`. Shared schemes are
**AccessibilityPhone** (iPhone/iPad/Catalyst), **AccessibilityMac**,
**AccessibilityTV**, **AccessibilityVision**, and **AccessibilityWatch**.
Watch uses a scrolling control layout and a finite-height basic `GameView`;
visionOS presents a 2D window. See <doc:apple-platforms>.

With VoiceOver, check labels, values, button/static-text traits, treasure
activation, charge adjustment bounds, the **Fully charge** custom action, and
the full-charge selected trait. Hide/restore, disable/re-enable, pause/resume,
and reset; disabled or paused items stay readable but cannot act. Compare
particles and shake with Reduce Motion while checking identical score changes.
On Watch, scroll to every native control.

The Phone scheme includes `UITests/AccessibilityUITests.swift` for tree,
charge-control, and lifecycle checks. Entity identifiers use
`spriteui-accessibility-<entityID>-<viewportID>`; native controls have stable IDs.
XCUI `tap()` on the semantic button exercises its **ordinary touch route**,
not true VoiceOver activation. Native charge buttons likewise do not test
VoiceOver adjustment gestures or the custom-actions menu; keep those manual
checks alongside automation.
