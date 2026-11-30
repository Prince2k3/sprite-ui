# Build for Apple platforms

Start with the same entities, components, and systems on each platform. Put a
`GameView` in a SwiftUI window, then choose controls that fit the device.

## Choose your app target

SpriteUI 0.5.5 supports these deployment targets:

| Platform | Minimum version | Presentation |
| --- | --- | --- |
| iOS | 18 | SwiftUI with SpriteKit |
| iPadOS | 18 | The iOS package platform, with an iPad app target |
| Mac Catalyst | 18 | Your UIKit-based app on Mac |
| macOS | 15 | A native AppKit-based Mac app |
| tvOS | 18 | SwiftUI with SpriteKit |
| visionOS | 2 | A 2D game in a SwiftUI window |
| watchOS | 11 | SwiftUI's native `SpriteView` host |

Choose version 0.5.1 or later for these platforms. The 0.5.0 release supports
iOS and macOS; its published tag is unchanged.

Select **SpriteUI** for the complete library or **SpriteUICore** for the engine
without Apple service integrations. See <doc:package-products-and-dependencies>.
On visionOS, SpriteUI renders a 2D scene; it does not turn entities into immersive
3D content.

## Try a small game first

The repository's `Examples/PlatformSupport` app uses one source file for all
seven targets. On tvOS, a two-row, three-column grid demonstrates Siri Remote
focus, Select activation counts, and SwiftUI pause, reset, and disable controls.
The other targets move a cyan square and show simulation updates with a frame
counter. Pause, Resume, and Reset exercise the scene lifecycle. Open its
Xcode project and choose the scheme for your destination. The iPhone scheme also
supports the Mac Catalyst destination; the iPad scheme targets iPad alone.

The basic `GameView` setup from <doc:getting-started> works across these targets.
On watchOS, SpriteKit drives the scene through `SpriteView`; do not add a timer
that calls `World.update` alongside it.

## Match the controls to the device

Use input actions to share game rules. Connect touch, keyboard, or gamepad
bindings where the device supports them. On Apple TV, use remote entity focus,
controller actions, or focusable SwiftUI buttons. On Apple Watch, use SwiftUI
buttons and SpriteUI's virtual action input; GameController devices and
controller feedback are not available there.

On tvOS, direct touch gesture adapters are unavailable. `GameView` instead gives enabled
`InputTargetComponent` entities native directional focus and Select activation.
Subscribe to `InputEvents.FocusChanged` to highlight the target and
`InputEvents.Activated` to act on Select release; retain both event subscriptions.
No modifier or `.gameInput` is needed for remote focus. Give entities readable
names for their accessibility labels.

These remote focus APIs were introduced in 0.5.2. A parent's component
groups its eligible descendants into one focus item; a descendant's explicit
component overrides that policy. `isFocusEnabled: false` opts out of native focus
while preserving pointer targeting on platforms that support it. Pause, removal,
and backgrounding cancel a held Select. While an entity owns focus, native
GameController action routing is suppressed so Select cannot also fire a game
action. See <doc:input-actions-and-controllers> for events and focus geometry limits.

On Apple Watch, use `TapGesture` or `DragGesture` with SpriteUI's
`targetedToEntity` adapters. `ManipulationComponent` automatically translates a
token under a one-finger drag. WatchOS does not provide `SpatialTapGesture` or
multi-touch pinch and rotation gestures; use manipulation sessions from buttons
or other controls for rotation and scale. The native SpriteView still owns the
frame loop. See <doc:manipulating-entities>.

Hinge input requires a device with supported physical hinge hardware. Adding
another platform target does not add a hinge to that device. See
<doc:hinge-input-and-effects> for native availability and virtual controls.

## Keep platform-specific features optional

Most scene composition, sprites, cameras, physics, gameplay algorithms,
snapshots, particles, and audio use the same engine API. Some presentation and
service features depend on frameworks that Apple does not ship everywhere.

| Feature | Platform limit |
| --- | --- |
| Metal rendering options, multiple viewports, and presentation mirrors | Unavailable on watchOS; use the basic `GameView` initializer |
| Core Image post-processing | Unavailable on watchOS; unfiltered render groups still work |
| Captured level cross-fades | Unavailable on watchOS; use a fade or an immediate transition |
| Native controller input and feedback | Unavailable on watchOS |
| Profile-file export UI | Unavailable on tvOS and watchOS; local profile APIs remain available |
| Native Game Center real-time matches and activities | Unavailable on watchOS |
| Game Center activity and challenge creation dashboards | Unavailable on tvOS, visionOS, and watchOS |
| Apple's GameSave adapter | Requires a supported OS 26+ deployment on iOS, iPadOS, Mac Catalyst, macOS, or visionOS; unavailable on tvOS and watchOS |

TV and Watch apps can use Game Center authentication, achievements, leaderboards,
and turn-based data where Apple's OS and account requirements are met.
Watch supports achievement and leaderboard data APIs, but live dashboard
presentation is unavailable because watchOS has no native Game Center UI.
TV and supported Simulator platforms use GameKit's native dashboard.
`GameCenterCapabilities.current`
reports native API availability independently of account and app configuration. Challenge
metadata also depends on the newer GameKit APIs. Supported data access does not
imply that a platform offers the corresponding dashboard UI.

Use availability checks for newer APIs. Unsupported native operations report a
typed unavailable error, and unavailable presentation APIs are marked at compile
time. A watchOS snapshot containing a Core Image effect is rejected when decoded
rather than silently dropping the effect.

## Check your own app

From the repository root, run `python3 Tools/check-platform-support.py` to build
all seven consumer destinations. It needs Xcode with their SDKs and XcodeGen.
The report records compilation and built app metadata; it does not claim runtime
or Apple-account testing.

Run the sample on each device family you ship. Check movement, background and
foreground transitions, input, pause/resume, and layout at the smallest supported
size. Test account-backed Game Center and cloud-save behavior separately on
signed apps. A successful simulator build cannot verify those services.
