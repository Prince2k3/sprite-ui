---
title: SpriteUI Changelog
tags: [spriteui, releases]
created: 2026-11-25
updated: 2026-12-06
status: active
type: permanent
---

# Changelog

## 0.6.2 — 2026-12-06

- Render SF Symbols through `SpriteComponent(systemName:)`, `TextureResource`,
  and cached `ResourceLibrary.texture(systemName:)` requests. Configure weight,
  foreground colors, and monochrome, hierarchical, palette, or multicolor modes.
- Keep texture resolution separate from scene size, with backward-compatible
  snapshots for existing textures. Add a cross-platform symbol gallery and
  Simulator rendering regressions.

## 0.6.1 — 2026-12-05

- Separate native turn-based selections from ordinary updates and match endings.
  Background saves no longer choose another game or dismiss the match browser.
- Handle GameKit's native in-turn quit requests, preserving saved data, passing
  to eligible participants in circular slot order, and finishing when no player
  can continue. Ignore duplicate requests and report failures through alerts.
- Preserve cached matches and their listener when a caller cancels an operation;
  account changes and explicit shutdown still retire the previous player's state.
- Replace live sign-in sheets with a silent account check and an alert directing
  unsigned-in players to Game Center in Settings. Bound stalled checks, retire
  old callbacks on retry, and show built-in menu operation errors as alerts.
- Wait for UIKit presentation transitions to finish before opening the native
  turn-based matchmaker, and allow asynchronous controller attachment instead
  of incorrectly reporting the service as unavailable.
- Show Game Center presentation failures as alerts, without a replacement error
  sheet. Acknowledging an error preserves the selected match and session.
- Present live turn-based matchmaking through Apple's native match browser from
  the app's existing window, without an intermediate SpriteUI sheet. Preserve
  the local match list only for explicit preview services.
- Add `presentTurnBasedMatchmaking(_:)` for player counts and matchmaking groups,
  preserving the request through sign-in and validating turn-based player limits.
- Load native match selections with account and presentation checks, handle
  selections while the app is already active, and prevent queued inbox refreshes
  from racing the selected game. Retire stale, duplicate, and cancelled callbacks.
- Expose `supportsNativeTurnBasedMatchmaker`. watchOS keeps turn-based data APIs
  while reporting unsupported native matchmaking presentation as unavailable.

- Add adaptive collection grids that fit columns to the viewport, plus explicit
  per-item sizes for rows, columns, and grids without offscreen measurement.
- Preserve scroll anchors, focused items, and retained cell bindings during
  reflow. Resize artwork through `onResize` without reconfiguring item data.
- Extend the collection sample and DocC guide with adaptive width, variable-height
  cards, and native touch and Remote navigation checks.
- Run Duo collection keyboard checks through a host-only native HID driver when
  XCTest's synthetic keys do not reach the app. Preserve the same focus,
  activation, and pooling assertions, and include Duo in native collection CI.

## 0.6.0 — 2026-11-30

- Add uniform-cell entity collections with stable item IDs, bounded pooled
  realization, scroll-anchor preservation, and revision-checked binding tokens.
- Navigate and focus unrealized collection items through logical IDs, including
  deferred native tvOS focus, without creating offscreen proxy entities.
- Keep native tvOS focus updates inside the game surface while it owns focus,
  retaining clipped sources only during a validated, non-interactive handoff.
- Host native tvOS focus beside the renderer, preserving entity semantics and
  legacy focus proxies while hiding SpriteKit implementation nodes. Avoid
  redundant native-property updates during presentation synchronization.
- Defer routine native TV focus synchronization out of synchronous rendering and
  use direct-child lookups for live mask and input geometry, avoiding repeated
  SpriteKit name-path parsing without caching mutable geometry.
- Track camera membership at component-mutation time so input projection avoids
  scanning unrelated entities, while keeping camera values and activation live.
- Accept dataset updates while a focused collection is disabled without
  realizing cells or throwing; restore the latest data when it is re-enabled.
- Add the all-platform EntityCollections sample and a DocC guide covering data
  ownership, reuse, focus, and capacity budgets.
- Add native Phone and Apple TV collection checks to CI, preserving strict focus,
  selection, accessibility, and pool bounds, including settled and held input.

## 0.5.5 — 2026-11-29

- Present native Game Center dashboards directly from the app's existing window,
  without an intermediate SwiftUI sheet. Keep sign-in handoff and stale-callback
  protection, and cancel queued presentation when its window anchor is removed.
- Avoid a forced Objective-C date bridge when GameKit omits a leaderboard entry's
  date or an achievement's last-reported date. Preserve the missing value as nil.
- Restore native Game Center dashboard routing on Simulators. Report a trigger
  that never presents as unavailable, and wait for actual dismissal when it does
  present. Live watchOS dashboard requests report unavailable instead of showing
  a custom replacement; explicit preview mode retains its local data screens.
- Boot test Simulators before launching native CI tests, disable parallel runner
  cloning, and stream platform test logs into the job output.
- Stabilize entity layout UI tests by polling fresh accessibility snapshots and
  validating observed focus and scroll state. Capture expected/observed values,
  screenshots, and hierarchy diagnostics for failures on busy CI simulators.

## 0.5.4 — 2026-11-29

- Route Game Center achievement and leaderboard screens through live SwiftUI data
  views in simulators. Keep account/data capabilities available while rejecting
  native-only activity/challenge dashboards with an explicit unavailable error,
  avoiding a blank sheet that silently closes. Physical-device routing is unchanged.
- Add an account-free iOS Simulator Game Center regression scheme to platform CI,
  alongside coverage of runtime capabilities and authentication retry callbacks.

## 0.5.3 — 2026-11-29

- Fix entity-targeted gestures retaining an empty host binding after the GameView
  preference arrives. Keep host discovery and coordinate origins live across view
  updates, and end pointer capture on disappearance without dropping the weak
  host binding needed when returning to the same view.
- Add native iOS regression tests for targeted taps and drags, including nested
  layouts, overlays, smaller outer frames, gesture priority, and host recreation.
- Add row, column, and grid entity layout with explicit cell sizes and per-child
  overrides. Add scroll containers with clipping, clamped offsets, touch/Watch
  dragging, Mac wheel input, and focus reveal across nested containers.
- Keep scroll offsets in presentation so child transforms, physics bodies, and
  animation identities remain stable. Exclude clipped content from activation
  and accessibility geometry until it is revealed.
- Add `Examples/EntityLayout`, an engine-only Swift 6 inventory sample with five
  shared app schemes covering iOS, iPadOS, Mac Catalyst, macOS, tvOS, visionOS, and
  watchOS. Its 24 fixed cells combine entity layout and scrolling on one parent,
  inferred content size, focus reveal, native controls, and selection counts.
- Document entity layout and scrolling in a DocC guide covering explicit cell
  sizes, child overrides, local scroll offsets, adaptive viewport geometry, and
  platform input, with links from the catalog and API reference.
- Add view-scoped `EntityFocusController` navigation with explicit target order,
  default focus, spatial movement, optional indicators, and programmatic controls.
  Attach it with `.entityFocus(_:)` for native keyboard and gamepad input on
  supported platforms, UIKit focus on tvOS, and programmatic navigation on Watch.
- Add `FocusGroupComponent` navigation boundaries and modal focus restoration,
  `InputTargetComponent.focusOrder` / `isDefaultFocus`, and
  `InputEvents.CancelRequested` for application-owned dismissal rules.
- Add the engine-only `Examples/EntityNavigation` XcodeGen app for all Apple
  platforms, with a six-tile inventory, entity confirmation modal, semantic
  labels, native controls, and keyboard / Remote UI test targets. Document the
  public API and focus lifecycle in the entity focus and navigation DocC guide.
- Add `AccessibilityComponent` for entity labels, values, hints, roles, selected
  state, named actions, and reading priority. `GameView` exposes projected
  semantics without requiring pointer targeting or collision shapes.
- Route assistive button activation through `InputEvents.Activated`, and provide
  typed accessibility focus and adjustable/custom-action events. Revalidate
  retained actions across visibility changes, pooling, removal, and restore.
- Respect system Reduce Motion and additive `.gameAccessibilitySettings` overrides:
  suppress camera shake and particle effects without changing simulation, and
  consume suppressed bursts so they do not replay when motion resumes.
- Suppress native gameplay bindings while interactive assistive focus owns a
  `GameView`, using existing cancellation and neutral-resume safety; read-only
  text focus does not claim input.
- Document entity accessibility roles, labels, values, custom actions, lifecycle
  behavior, and automatic snapshot registration in the DocC guide.
- Explain automatic Reduce Motion propagation and the read-only
  `GameViewContent.accessibilitySettings`: particle effects and camera shake
  are suppressed without changing the gameplay clock or physics.
- Add an engine-only treasure accessibility sample for iOS, iPadOS, Mac Catalyst,
  macOS, tvOS, visionOS, and watchOS, with native SwiftUI controls and shared
  XcodeGen schemes. Include iOS UI tests for the semantic tree and touch routing;
  true VoiceOver activation and adjustment still require manual checks.

Verification: 1,357 affected Swift tests pass. Native checks cover 12 targeted
gesture cases, Phone tap/drag/keyboard interaction, TV Remote scrolling, and
modal restoration. All seven platform consumers build, and DocC builds with
warnings treated as errors.

## 0.5.2 — 2026-11-28

- Add automatic tvOS directional entity focus and Select activation in `GameView`,
  with `InputEvents.FocusChanged` and `InputEvents.Activated`.
- Group inherited remote-focus targets under their parent; explicit descendant components
  override that policy. Add `isFocusEnabled` to opt out while preserving pointer
  targeting on supported platforms.
- Cancel held Select on pause, removal, and backgrounding; suppress native
  GameController action routing while an entity owns focus to avoid double input.
- Add a Siri Remote grid to the platform sample and document focus geometry limits.
  Direct touch adapters remain unavailable on tvOS; remote events provide entity input.
- Add watchOS targeted TapGesture and DragGesture support, with automatic
  one-finger translation through ManipulationComponent. Native multi-touch
  rotation and scale remain unavailable; controls can use manipulation sessions.

- Make Game Center feature availability explicit on TV and Watch, and provide
  compact Watch achievement/leaderboard screens backed by the existing service
  APIs. TV retains its native dashboard and real-time matchmaking.
- Add account-free TV/Watch service preview apps and recognize their bundle
  platforms in the Game Center setup checker. Live Apple-service verification
  remains separate from preview and SDK checks.

Verification: all seven consumer destinations and the standalone TV/Watch service
apps build. The full Swift suite passes 1,735 tests; 97 tooling tests pass. Two
native tvOS remote UI tests pass. Watch tap/drag and TV/Watch local Game Center
screens were exercised in simulators. All 61 tutorial stages and 104 guide
examples compile, and DocC builds with warnings treated as errors.

## 0.5.1 — 2026-11-28

- Add iPadOS, Mac Catalyst, tvOS, visionOS, and watchOS deployment support alongside
  iOS and macOS, with explicit limits for unavailable native features.
- Present watchOS games through SwiftUI's native SpriteView frame loop.
- Add a shared platform smoke app, seven-destination consumer build checks, and
  a platform guide. These compile checks do not establish live Apple-service coverage.
- Rework the introductory documentation into a five-lesson course, with DemoBots
  presented separately as a sample app.
- Clarify that native hinge input requires supported physical hinge hardware.

Verification: all seven platform consumers build; 1,682 Swift tests and 95 tooling
tests pass. All 61 tutorial stages and 102 guide examples compile, and DocC builds
with warnings treated as errors. Simulator checks cover Watch, iPad, and Vision Pro;
signed native-service testing remains separate.

## 0.5.0 — 2026-11-25

The first tagged release of SpriteUI: a RealityKit-style API for 2D games,
backed by SpriteKit and hosted in SwiftUI.

### Engine

- Entity hierarchies, relative transforms, activation, prefabs, cloning, pooling,
  and managed scene transitions.
- Scheduled systems, typed events, fixed-step simulation, render interpolation,
  input recording and replay, and component snapshots.
- Sprites, text, shapes, materials, resources, animation, cameras, tile maps,
  particles, audio, split-screen viewports, and SwiftUI attachments.
- Collision queries, physics bodies, character controllers, joints, constraints,
  and direct entity manipulation.
- Input actions, rebinding, local-player device ownership, controller feedback,
  adaptive surfaces, and optional Duo hinge input.
- Bounded opt-in profiling, per-system and query timings, replication traffic,
  workload counts, JSON capture export, and Instruments signposts.

### Optional products and examples

- `Gameplay` supplies standalone agents, goals, navigation, spatial indexes,
  random generators, noise, decisions, state machines, strategists, quests, and leagues.
- `SpriteUIGameCenter` provides optional services, matchmaking, activities,
  challenges, and multiplayer session integration.
- `SpriteUISaves` provides typed player profiles, local persistence, wallet
  transactions, and optional cloud-save integration.
- Transport-independent replication includes interest management, bandwidth
  budgets, recovery, kinematic prediction, and validated historical interactions.
- DocC guides and tutorials with a GitHub Pages deployment workflow, a feature
  showcase, and the DemoBots example game.

### Compatibility and limitations

- Package language mode: Swift 6. Verified build toolchain: Xcode 27.2.
  The source uses newer SDK APIs; an older Xcode is not a supported build toolchain.
- Deployment targets: iOS 18 and macOS 15. Newer platform features are availability-gated.
- This is a pre-1.0 release. Public APIs and persisted/network formats may change
  in future minor releases; pin `0.5.0` when reproducible integration is needed.
- Signed two-account Game Center delivery and multi-device cloud-save validation
  remain pending. Native service integrations are experimental; local previews
  do not establish live-service compatibility. Native challenge definitions
  require Apple-side configuration and approval.
- Native SpriteKit physics is not deterministic rollback simulation. Profiling
  uses callback elapsed time, not GPU timing; exact draw-call and live-particle
  counts are unavailable.

For installation and product selection, see [[readme]]. For verification and
tagging, see [[releasing]]. Apple-derived DemoBots material retains its separate
license at `Examples/DemoBots/APPLE-LICENSE.txt`; the library uses MIT.
