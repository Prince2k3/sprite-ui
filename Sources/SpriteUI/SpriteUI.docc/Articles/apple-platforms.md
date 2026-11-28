# Build for Apple platforms

Start with the same entities, components, and systems on each platform. Put a
`GameView` in a SwiftUI window, then choose controls that fit the device.

## Choose your app target

SpriteUI supports these deployment targets in the current source checkout:

| Platform | Minimum version | Presentation |
| --- | --- | --- |
| iOS | 18 | SwiftUI with SpriteKit |
| iPadOS | 18 | The iOS package platform, with an iPad app target |
| Mac Catalyst | 18 | Your UIKit-based app on Mac |
| macOS | 15 | A native AppKit-based Mac app |
| tvOS | 18 | SwiftUI with SpriteKit |
| visionOS | 2 | A 2D game in a SwiftUI window |
| watchOS | 11 | SwiftUI's native `SpriteView` host |

This expansion follows the 0.5.0 release. Use a revision containing it until a
new release includes it; the published 0.5.0 tag is unchanged.

Select **SpriteUI** for the complete library or **SpriteUICore** for the engine
without Apple service integrations. See <doc:package-products-and-dependencies>.
On visionOS, SpriteUI renders a 2D scene; it does not turn entities into immersive
3D content.

## Try a small game first

The repository's `Examples/PlatformSupport` app uses one source file for all
seven targets. A system moves a cyan square, a frame counter shows simulation
updates, and Pause, Resume, and Reset exercise the scene lifecycle. Open its
Xcode project and choose the scheme for your destination. The iPhone scheme also
supports the Mac Catalyst destination; the iPad scheme targets iPad alone.

The basic `GameView` setup from <doc:getting-started> works across these targets.
On watchOS, SpriteKit drives the scene through `SpriteView`; do not add a timer
that calls `World.update` alongside it.

## Match the controls to the device

Use input actions to share game rules. Connect touch, keyboard, or gamepad
bindings where the device supports them. On Apple TV, use controller actions or
focusable SwiftUI buttons. On Apple Watch, use SwiftUI buttons and SpriteUI's
virtual action input; GameController devices and controller feedback are not
available there.

Direct entity tap, drag, and manipulation gesture adapters are unavailable on
tvOS and watchOS. An `InputTargetComponent` still describes an entity's input
policy, but it does not create a touch surface on those devices. Give players
another way to select and move entities. The input and movement lessons use
direct gestures in places; substitute action-driven controls for those steps.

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

Watch apps can use Game Center authentication, achievements, leaderboards, and
turn-based data where Apple's OS and account requirements are met. Challenge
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
