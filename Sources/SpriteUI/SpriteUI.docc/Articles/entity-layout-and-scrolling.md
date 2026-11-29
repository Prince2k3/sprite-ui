# Lay out and scroll entity inventories

Use `EntityLayoutComponent` to arrange direct children in a row, column, or grid.
Add `ScrollContainerComponent` to that **same parent** to clip and scroll those
children. The parent keeps its own artwork fixed; its child content moves within
the viewport. Import **SpriteUICore** for the engine alone or **SpriteUI** for the
full library.

## Give every layout an explicit cell size

`EntityLayoutComponent` takes an `arrangement`, an explicit `itemSize`, two-axis
`spacing`, scalar `padding`, `alignment`, `anchorPoint`, and `isEnabled`.
Choose `.row`, `.column`, or `.grid(columns: 3)` for the arrangement. For example,
`itemSize: [80, 44]` allocates an 80 by 44 cell. Layout positions children; it does
not resize their sprite artwork. Set the sprite size separately.

The following complete view creates 24 cells and puts layout, scrolling, and
the focus group on one parent. `contentSize: nil` lets scrolling infer its content
extent automatically from the layout. No intermediate content entity is needed.
The background is a sibling outside the container, so it stays fixed and never
becomes a layout item.

```swift
import SpriteUICore
import SwiftUI

@MainActor
struct ScrollingInventory: View {
    @State private var focus = EntityFocusController()
    @State private var inventory = Entity(name: "Inventory", components:
        EntityLayoutComponent(arrangement: .grid(columns: 3), itemSize: [80, 44],
            spacing: [8, 8], padding: 8, alignment: .leading,
            anchorPoint: [0.5, 0.5], isEnabled: true),
        ScrollContainerComponent(size: [280, 200], contentSize: nil,
            axes: .vertical, offset: .zero, isEnabled: true,
            scrollsToFocusedEntity: true),
        FocusGroupComponent(id: "inventory"))
    @State private var background = Entity(name: "Viewport background", components:
        SpriteComponent(color: .indigo, size: [280, 200]))

    var body: some View {
        VStack {
            GameView { content in
                for index in 0..<24 {
                    let item = Entity(name: "Item \(index + 1)", components:
                        SpriteComponent(color: .cyan, size: [80, 44]),
                        TextComponent("Item \(index + 1)", color: .black),
                        InputTargetComponent(focusOrder: index,
                            isDefaultFocus: index == 0),
                        AccessibilityComponent(label: "Inventory item \(index + 1)",
                            role: .button))
                    inventory.addChild(item)
                }
                content.add(background)
                content.add(inventory)
            }
            .entityFocus(focus)
            .frame(height: 220)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size in
                let viewport: SIMD2<Float> = [min(280, Float(size.width)), 200]
                inventory.components[ScrollContainerComponent.self]?.size = viewport
                inventory.position = [0, Float(size.height) / 2 - 100]
                background.position = inventory.position
                background.components[SpriteComponent.self]?.size = viewport
            }
            HStack {
                Button("Previous") { focus.move(.previous) }
                Button("Next") { focus.move(.next) }
                Button("Select") { focus.activateFocusedEntity() }
            }
            HStack {
                Button("Scroll up") { _ = inventory.scroll(by: [0, -80]) }
                Button("Scroll down") { _ = inventory.scroll(by: [0, 80]) }
            }
        }
    }
}
```

The `.onGeometryChange` handler updates the viewport size and the parent's
position when the game surface changes size. The background follows that viewport
geometry, while cell artwork stays 80 by 44. For narrow surfaces such as Watch,
the standalone sample additionally scales the scene to keep three columns visible.

Layout owns the children's positions; move the parent to move the group. Child
rotation, scale, and draw order are preserved. Scrolling moves their displayed
positions while their saved local transforms remain the layout positions.

## Override a child's layout participation

An optional `EntityLayoutItemComponent(size:isExcluded:)` overrides the allocation
for a particular direct child. Its size is a layout allocation, independent of
sprite or text measurement. `isExcluded: true` leaves the child's position under
application control rather than placing it in a cell.

This standalone function adds one explicitly sized item and one manually placed
decoration to a supplied layout parent:

```swift
import SpriteUICore

@MainActor
func addInventoryExtras(to parent: Entity) {
    let item = Entity(name: "Large item", components:
        EntityLayoutItemComponent(size: [80, 60], isExcluded: false),
        SpriteComponent(color: .orange, size: [80, 60]),
        InputTargetComponent(),
        AccessibilityComponent(label: "Large inventory item", role: .button))
    let badge = Entity(name: "Decoration", components:
        EntityLayoutItemComponent(size: [20, 20], isExcluded: true),
        SpriteComponent(color: .yellow, size: [20, 20]))
    badge.position = [100, 80]
    parent.addChild(item)
    parent.addChild(badge)
}
```

Exclusion concerns layout placement. The decoration is still a child of the
scroll container and scrolls with its content. Keep fixed viewport artwork on
the parent itself or on a sibling outside the container, as in the first example.

## Scroll in local viewport units

`ScrollContainerComponent` configures the viewport `size`, optional `contentSize`,
`axes`, `offset`, `isEnabled`, and `scrollsToFocusedEntity`. Use `.vertical` for a
column or tall grid and `.horizontal` for a row. Keep `contentSize: nil` when the
layout should supply the content extent, including after an arrangement change.

`Entity.scroll(by:)` returns a `Bool` indicating whether the offset changed.
The delta is in the container's local units: positive x moves the viewport right
through the content, and positive y moves it down. For example,
`inventory.scroll(by: [0, 80])` requests an 80-unit downward offset change.
Scrolling clamps at the content edges, so a request at an edge can return `false`.
Read the component's `offset` to display the resulting position. Disabling the
component removes scrolling and clipping. Set `axes: []` to retain the clip while
disabling movement.

`GameView` routes supported touch and mouse scrolling automatically. Keep the
layout and scroll components on the same parent and attach your focus controller
with `.entityFocus(focus)`. With `scrollsToFocusedEntity: true`, moving focus to an
offscreen item reveals it automatically; application code does not need to
calculate an offset for each navigation step.

On iOS, iPadOS, Mac Catalyst, macOS, and visionOS, keyboard and gamepad focus
navigation can reveal items. tvOS uses native Remote focus and Select. On Watch,
use native SwiftUI buttons for Previous, Next, Up, Down, and Select, plus dragging
for scrolling; no GameController adapter is required or available there.
Handle selections through `InputEvents.Activated`, including assistive activation.
Entity navigation focus and assistive focus remain separate; give each item an
`InputTargetComponent` and a meaningful `AccessibilityComponent`.

See <doc:entity-focus-and-navigation> for controller navigation and activation,
and <doc:entity-accessibility> for semantic labels and assistive input.

## Run the standalone sample

Open `Examples/EntityLayout/EntityLayout.xcodeproj`, or regenerate it by running
`xcodegen generate` in `Examples/EntityLayout`. The five shared app schemes are
`EntityLayoutPhone`, `EntityLayoutMac`, `EntityLayoutTV`, `EntityLayoutVision`, and
`EntityLayoutWatch`. Phone includes iPad and Mac Catalyst. All targets use Swift 6
and the engine-only SpriteUICore package product.

The sample shows 24 fixed cells with per-item selection counts, a fixed viewport
background, Grid / Row / Column choices, and native focus and scrolling controls.
The segmented arrangement picker becomes three compact buttons on Watch.
Previous / Next follow item order; Up / Down use spatial navigation. Scroll
buttons change the active axis by 80 local units, so Row shows Scroll left / right.

Phone and TV schemes include native UI tests. Phone checks tap activation, touch
scrolling without selection, and keyboard navigation across clipped rows. TV
checks Remote navigation and Select, including a compact viewport that fully
clips the previous row.
VoiceOver and physical controller behavior still need their own device checks.
