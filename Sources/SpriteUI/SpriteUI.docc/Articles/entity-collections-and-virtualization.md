# Show large entity collections

Use `EntityCollection` for an inventory, catalog, or scoreboard with many items.
Keep the item data in your app. The collection creates cells for the visible
window and a small buffer, then reuses those cells as the viewport moves.
Ten thousand items can share a few dozen entities.

Import **SpriteUICore** for the engine alone, or **SpriteUI** for the full library.
For a small group whose children already exist, see <doc:entity-layout-and-scrolling>.

## Create cells from a prefab

Give each item a stable, unique ID. An ID represents your data, not the entity
currently displaying it. This example keeps a collection controller alive in a
scene model:

```swift
import SpriteUICore

@MainActor
final class Catalog {
    private(set) var collection: EntityCollection<Int>?

    func install(in content: GameViewContent) throws {
        let cell = Entity(name: "Cell", components:
            SpriteComponent(color: .cyan, size: [80, 44]),
            InputTargetComponent())
        let collection = try EntityCollection<Int>(
            prefab: PrefabResource(root: cell), scene: content.world,
            viewportSize: [280, 200],
            configuration: EntityCollectionComponent(
                layout: EntityCollectionLayout(arrangement: .grid(columns: 3),
                    itemSize: [80, 44], spacing: [8, 8], padding: 8),
                overscan: 1),
            capacity: 48
        ) { entity, itemID in
            entity.name = "Item \(itemID)"
            entity.components.set(TextComponent("\(itemID)",
                font: .system(size: 14), color: .black))
            entity.components.set(AccessibilityComponent(
                label: "Catalog item \(itemID)", role: .button))
        }
        self.collection = collection
        try collection.apply(Array(1...10_000))
    }
}
```

The initializer attaches `container` to the supplied world automatically. Retain
both the controller and the world. Move or scale the container to place the
catalog in your scene; keep leased cells as its direct children.

The configuration closure runs with the cell disabled. Set every value that
varies by item, including text, appearance, semantic labels, and input settings.
A reused entity may still contain the previous item's custom components.
The pool stops engine playback and clears runtime effects on release. Use
`onRelease` to cancel application-owned work or subscriptions.

## Choose geometry and a memory budget

`EntityCollectionLayout` supports `.row`, `.column`, and `.grid(columns:)`.
All cells have the same explicit `itemSize`; the layout does not measure text
or sprite artwork. Set artwork sizes separately. `spacing` and `padding` are
nonnegative local scene units. The first item is at the top left of the content.

`overscan` adds neighboring rows and columns around cells that intersect the
viewport. `capacity` bounds all allocated cell roots, including idle cells.
Choose a budget large enough for the largest viewport and buffer you support.
If the required window exceeds the budget, the operation throws
`EntityCollectionError.insufficientCapacity` and parks the cells disabled.
It never presents an incomplete interactive window.

Read `itemCount`, `realizedCount`, and `pooledCount` to compare logical data,
active cells, and allocated cells. Each frame checks the bounded realized window;
it does not walk every item. Applying a new dataset builds its ID and navigation
indexes once. Cell contents can have children, so choose a modest prefab too.

Do not add `EntityLayoutComponent` to a collection container: the collection
owns cell placement. Its `EntityCollectionComponent` is serializable layout
configuration, not a substitute for retaining the runtime controller.

## Scroll and update the dataset

The container has a `ScrollContainerComponent` with an explicit content extent
computed from the full dataset. The extent remains correct even when most cells
do not exist. Scroll with `collection.container.scroll(by: [0, 80])`, or let
`GameView` route native dragging and scrolling. Change the scroll component's
`size` when your game surface changes size. Use horizontal axes for a row.

The renderer updates the collection during its next flush. Call `update()` when
you need a synchronous result after changing viewport or collection settings.
Setting `EntityCollectionComponent.isEnabled` to false releases active cells;
setting the container's `isEnabled` to false suspends its subtree.

Use `apply(newIDs)` to insert, remove, or reorder items. Surviving visible IDs
keep their cell instances. The collection preserves the first visible item and
its pixel offset; if that item was removed, it uses the next surviving neighbor.
A surviving focused item takes priority when it needs to stay visible.
Pass `preservingScrollPosition: false` to opt out of anchor preservation.
Duplicate IDs reject the operation before changing the dataset.

When an item's data changes without changing its ID, call `reload([itemID])`.
This reruns configuration and assigns a new binding generation. Configuration
errors leave the logical dataset installed but disable its cells. Check
`lastError` for an automatic update failure. Correct the cause and call `update()`
to retry. Do not call collection mutation methods recursively from configuration
or release callbacks.

## Select data rather than a reused entity

For an activation event, resolve the item at the time the event arrives:

```swift
import SpriteUICore

@MainActor
func observeSelections(in content: GameViewContent, collection: EntityCollection<Int>) -> EventSubscription {
    content.subscribe(to: InputEvents.Activated.self) { event in
        guard let binding = collection.binding(for: event.entity),
              collection.isCurrent(binding) else { return }
        print("Selected item", binding.itemID)
    }
}
```

Retain the returned subscription in your scene model. Store selection counts,
prices, and other durable state by item ID outside the cells.

For delayed work, capture a binding before starting it. After the work finishes,
check `isCurrent(binding)` and retrieve `entity(for: binding.itemID)` again.
A cell reused for another item has a different generation, even if its entity ID
is unchanged. An old entity reference alone cannot identify the item anymore.

## Reveal items before focusing them

`try collection.reveal(itemID)` scrolls minimally and realizes the target window.
`entity(for:)` only returns an existing cell and never scrolls or allocates.

Attach an `EntityFocusController` to the `GameView` with `.entityFocus(focus)`.
Then request an item by its data ID:

```swift
import SpriteUICore

@MainActor
func focusFarItem(_ focus: EntityFocusController, in collection: EntityCollection<Int>) throws {
    try focus.requestFocus(in: collection, on: 9_001)
}
```

Next / Previous follow the dataset order. Arrow navigation follows rows and
columns, including cells that have not been created. The engine realizes the
logical destination before asking the native focus system to select it. On tvOS,
a request can be pending until UIKit confirms it. Modal groups and disabled
input scopes are checked before realization. Set `isFocusable` at initialization
to describe disabled items before their cells exist; also configure cell input
eligibility consistently. Reload an ID when that eligibility changes.

`scrollsToFocusedEntity: false` prevents automatic focus reveal, while already
visible cells remain focusable. Explicit `collection.reveal` remains available.
Entity navigation focus and VoiceOver focus are separate. Only visible semantic
cells are exposed to assistive input; provide native paging or jump controls so
users can reach more items without requiring a pointer gesture. See
<doc:entity-accessibility> and <doc:entity-focus-and-navigation>.

## Run the sample

Open `Examples/EntityCollections/EntityCollections.xcodeproj`. Its Phone, Mac, TV,
Vision, and Watch schemes cover all Apple platforms; Phone also supports iPad and
Mac Catalyst. The sample displays 10,000 items with a bounded pool, selection
counts stored by ID, layout choices, scrolling, far-item focus, and dataset edits.
Native Phone and TV UI tests exercise touch and Remote navigation across reused
cells. Hardware controllers and VoiceOver require separate device checks.

Save the application's dataset and item state rather than the pooled cells.
Collection configuration can be encoded, but runtime callbacks, controllers,
and lease ownership are intentionally not cloned or saved. A hierarchy snapshot
can still contain the cell entities that happened to exist at capture time; it
is not a saved collection. Exclude the collection subtree, rebuild its controller,
and apply the saved IDs when restoring your scene.
