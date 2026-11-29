# Navigate between game entities

Use an `EntityFocusController` when an inventory, menu, or dialog needs a current
entity for keyboard or controller activation. It selects visible input targets,
draws optional feedback, and publishes semantic input events for game rules.
Import **SpriteUICore** for the engine alone or **SpriteUI** for the full library.

## Attach one controller to one game surface

Keep the controller in SwiftUI state and attach it directly to one `GameView`
with `.entityFocus(focus)`. Use a separate controller for each game surface.
The modifier connects native focus and input for that surface's lifetime.
This complete view creates two targets with explicit order and a default item:

```swift
import SpriteUICore
import SwiftUI

@MainActor
struct FocusInventory: View {
    @State private var focus = EntityFocusController()
    private let inventory = Entity(name: "Inventory", components:
        FocusGroupComponent(id: "inventory", wrapsNavigation: true))

    var body: some View {
        GameView { content in
            for index in 0..<2 {
                let tile = Entity(name: "Item \(index + 1)", components:
                    SpriteComponent(color: .cyan, size: [100, 60]),
                    TextComponent("Item \(index + 1)", color: .black),
                    InputTargetComponent(focusOrder: index, isDefaultFocus: index == 0),
                    AccessibilityComponent(label: "Inventory item \(index + 1)", role: .button))
                tile.position = [Float(index) * 120 - 60, 0]
                inventory.addChild(tile)
            }
            content.add(inventory)
        }
        .entityFocus(focus)
        .frame(width: 280, height: 180)
    }
}
```

`InputTargetComponent` enables targeting and focus by default. Set
`isFocusEnabled: false` to retain pointer targeting without navigation.
Sequential movement uses `focusOrder`, then displayed geometry and identity to
break ties. Default selection prefers `isDefaultFocus`, otherwise the first
ordered target. Spatial movement follows the displayed surface: up means up on
screen, including when a camera transforms the scene.

## Define navigation boundaries

Put `FocusGroupComponent` on an entity that parents related targets. Its complete
initializer is `init(id:isEnabled:isModal:wrapsNavigation:priority:)`; only `id`
is required. Nested groups establish their own boundaries. Give groups distinct
IDs within a world so a default-focus request identifies exactly one group.

`isEnabled` controls group navigation. `wrapsNavigation` allows movement past an
edge to continue within the group. `priority` chooses between eligible modal
groups; a deeper group wins a priority tie. These properties describe focus
policy; they do not disable pointer targeting or pause simulation.

## Use the public programmatic API

Requests return `false` when detached, blocked, or targeting an ineligible entity.
On tvOS, native requests are asynchronous and can return `false` until UIKit
confirms focus. A request does not guarantee synchronous selection or activation;
observe `focusedEntity` or `InputEvents.FocusChanged` for confirmation. Request
after the surface presents its targets so their geometry is available.

This function customizes the indicator and reports whether focus is confirmed
at return time for a target on an attached controller:

```swift
import SpriteUICore
import SwiftUI

@MainActor
func selectInventoryItem(_ tile: Entity, using focus: EntityFocusController) -> Bool {
    focus.isEnabled = true
    focus.indicator = EntityFocusIndicatorStyle(
        color: .yellow, lineWidth: 3, padding: 4, cornerRadius: 6)
    return focus.requestFocus(on: tile, inViewport: nil)
}
```

Use `requestDefaultFocus(inGroup: "inventory", inViewport: nil)` for a group's
default. Omit the group to select from the current eligible scope. A viewport ID
such as `"main"` selects a particular pane; an explicit unknown ID fails.
`focusedEntity` and `focusedViewportID` expose the confirmed selection.

Call `move(.next)` or `move(.previous)` for ordered traversal. The spatial cases
are `.up`, `.down`, `.left`, and `.right`. `activateFocusedEntity()` performs one
immediate activation. `cancel()` publishes a cancellation request for game rules
to handle. `clearFocus()` leaves no selection until another request or movement.

Set `indicator` to `nil` to draw your own feedback from `InputEvents.FocusChanged`.
Set `isEnabled` to suspend controller navigation and cancel held activation.
Pointer policy remains the responsibility of `InputTargetComponent`.

## Open and close an entity modal

An active group with `isModal: true` confines entity navigation to its subtree.
The controller remembers inventory focus and restores a still-eligible target
when the modal closes. The attached accessibility session also gates background
semantics while the modal is active. Keep the dialog's artwork and controls in
that same entity subtree.

Handle `InputEvents.Activated` with game rules directly, including assistive
activation. An interactive assistive focus owner may reject public focus
requests; an already delivered activation does not need another request.
`InputEvents.CancelRequested` is a request, so your handler must close the modal.

This standalone model supplies its own entities and retains both subscriptions.
Keep it in a view's state, call `install(in:)` in `GameView`, and attach `focus`:

```swift
import SpriteUICore

@MainActor
final class ConfirmationMenu {
    let focus = EntityFocusController()
    let open = Entity(name: "Open confirmation", components:
        SpriteComponent(color: .cyan, size: [160, 44]), InputTargetComponent())
    let modal = Entity(name: "Confirmation", components:
        FocusGroupComponent(id: "confirmation", isModal: true))
    let confirm = Entity(name: "Confirm", components:
        SpriteComponent(color: .green, size: [160, 44]),
        InputTargetComponent(isDefaultFocus: true))
    private var subscriptions: [EventSubscription] = []

    init() {
        open.position = [0, 60]
        modal.addChild(confirm)
        modal.isEnabled = false
    }

    func install(in content: GameViewContent) {
        content.add(open)
        content.add(modal)
        subscriptions = [
            content.subscribe(to: InputEvents.Activated.self) { [weak self] event in
                guard let self else { return }
                if event.entity === open { modal.isEnabled = true }
                else if event.entity === confirm { modal.isEnabled = false }
            },
            content.subscribe(to: InputEvents.CancelRequested.self) { [weak self] event in
                guard let self, event.group === modal else { return }
                modal.isEnabled = false
            }
        ]
    }
}
```

## Choose native input or explicit controls

On iOS, iPadOS, Mac Catalyst, macOS, and visionOS, the focused game surface accepts
arrows, Tab / Shift-Tab, Return / Space, and Escape. Connected game controllers
provide directional navigation, south-button activation, and east-button cancel.
On tvOS, UIKit confirms focus and handles directions / Select; Menu requests cancel.
Held activation is validated on release so a changed target is not activated.
On watchOS, use native SwiftUI buttons calling the programmatic API;
keyboard, Remote, and gamepad hardware adapters are unavailable there.

For optional pointer activation on platforms other than tvOS, add a targeted
`TapGesture`. Call `requestFocus(on:inViewport:)` with the hit entity and viewport,
then call `activateFocusedEntity()` only if the request succeeds. Otherwise a
rejected background tap could activate the existing modal selection.

Entity navigation focus and VoiceOver focus are separate. Give targets meaningful
`AccessibilityComponent` labels and roles; use accessibility focus events for
assistive focus state. See <doc:entity-accessibility> and
<doc:input-actions-and-controllers> for related input paths and Watch controls.

## Run the standalone sample

`Examples/EntityNavigation` contains six inventory tiles, per-item activation
counts, a Confirm / Dismiss entity modal, and native Previous, Next, Activate,
Cancel, Default focus, and Clear focus buttons. Run `xcodegen generate` in that
directory and open `EntityNavigation.xcodeproj`. Its five shared app schemes
cover every Apple platform, including iPadOS and Mac Catalyst through Phone.

Phone and Mac test schemes include native `XCUIElement.typeKey` tests for arrows,
Tab order, activation, and modal restoration, plus native programmatic controls.
The iOS tests use Space for activation and the native Cancel button for cancellation;
the Mac tests use Return and Escape. iOS XCTest drops synthesized Return and Escape
events in this sample, so those keys are verified separately through hardware HID.
Enable Simulator's **Connect Hardware Keyboard** for iOS keyboard checks.
The TV scheme uses `XCUIRemote` directions, Select, and Menu and checks restored
focus through stable status identifiers. These tests exercise native navigation;
VoiceOver focus and assistive gestures need their own accessibility checks.
