---
title: Apple Platform Smoke App
tags: [spriteui, platforms, verification]
created: 2026-11-28
updated: 2026-12-06
status: active
type: permanent
---

# Apple platform smoke app

This small app checks the shared SpriteUI API with no assets, signing team, or
Game Center account. It follows the public API described in
[[Sources/SpriteUI/SpriteUI.docc/Articles/apple-platforms]] and complements the
release checks in [[releasing]].

## Build

Run `xcodegen generate` in this directory, then open
`PlatformSupport.xcodeproj`. Choose a scheme and a matching simulator or Mac:

| Scheme | Destination |
| --- | --- |
| SpriteUIPhone | iPhone simulator or Mac Catalyst |
| SpriteUIPad | iPad simulator |
| SpriteUIMac | My Mac |
| SpriteUITV | Apple TV simulator |
| SpriteUIVision | Apple Vision Pro simulator |
| SpriteUIWatch | Apple Watch simulator |

The Watch app is watch-only; it does not require an iPhone companion. Device
installation needs your own signing configuration. Simulator and Mac compile
checks disable signing.

From the repository root, `python3 Tools/check-platform-support.py` generates
this project and builds all seven destinations. Use `--platform watchos` (or
another platform name) for a single destination. Reports and build logs go into
`.build/platform-validation/`. This tool checks compilation and built app
metadata; `runtime_tested` deliberately remains false.

## Run

Add `--symbols` to a scheme's launch arguments to open the SF Symbols gallery
on any platform. Four sprite entities show monochrome, hierarchical, palette,
and multicolor rendering. Change the weight to reload their shared textures.
The default smoke scene remains available without that argument. See
[[Sources/SpriteUI/SpriteUI.docc/Articles/rendering-and-resources]] for the API.
The `SpriteUIRenderingSimulatorTests` scheme checks symbol rendering, caching,
natural point sizes, and snapshot compatibility on an iOS simulator.

On tvOS, SpriteUI 0.5.2 shows a two-row, three-column grid.
Use Siri Remote directions to focus a tile: it turns yellow. Select increments
that tile's count on release and updates the status. Each tile has a readable
entity name for its accessibility label. Focus and activation use retained
`InputEvents` subscriptions; `GameView` installs native focus automatically.

Move to the SwiftUI controls to Pause or Resume, Reset all counts and re-enable
tiles, or Disable the last focused tile. The disabled tile stays gray and cannot
receive focus. The button remembers the tile because moving to a SwiftUI button
releases entity focus. Hold Select and background the app, then return: releasing
must not activate a tile. Pause and target removal also cancel held Select.
While an entity owns focus, native GameController action routing is suppressed
so Select cannot trigger a game action alongside activation.

On watchOS, cold-launch the app and tap the cyan token before dragging: Taps
should immediately become 1. Further taps increment it once each. Drag it to move it within its
bounds: Drags should increase and x/y should change. The targeted drag observer
only counts events; the ManipulationComponent performs the movement. Tapping
empty space must not increment Taps. Background during a drag and return: the
old contact must not keep moving the token.

On the remaining platforms, the cyan square should move left and right. The Frames
counter should keep increasing. Press Pause: the square and counter should stop.
Resume should continue without a large jump. Reset should return the square to the center
and restart the counter. Background the app, return, and repeat the check.

All targets share this source file, with tvOS and watchOS interaction branches. On watchOS,
SwiftUI's native SpriteView supplies the frame loop. Watch input uses native SwiftUI tap/drag gestures; rotation and scale can be
driven by manipulation sessions from controls. The TV grid uses native remote
focus events instead of direct touch gestures.

Run the tvOS remote UI tests with `xcodebuild test -project
Examples/PlatformSupport/PlatformSupport.xcodeproj -scheme SpriteUITV
-destination 'platform=tvOS Simulator,name=Apple TV 4K (4th generation)'`
from the repository root. Install a matching tvOS runtime first. These tests send
real XCUIRemote navigation and Select events, including long Select, gameplay
binding suppression, and handoff to SwiftUI Pause/Resume buttons.

This app does not test native Apple services, Metal viewports, captures, Core
Image effects, or controller hardware. Those require separate supported-platform
checks; the platform guide lists their availability.

## Game Center service previews

Open the **SpriteUIWatchGameCenter** or **SpriteUITVGameCenter** scheme to try
the service menus without an Apple account. These targets link only the
SpriteUIGameCenter product, independently of the renderer. They use
`GameCenterServices.preview()` and seed a 50% achievement and a score of 120.
Achievements and Leaderboards should show the local fixture data. Turn-based
screens use the existing local preview service. This tests UI and local service
behavior, not GameKit network delivery, entitlements, or sign-in.

Live tvOS uses GameKit's dashboard and real-time matchmaking. WatchOS uses
compact data screens and native authentication/data APIs; GameKit does not
provide GKMatch real-time sessions or the native dashboard on watchOS. Check
`GameCenterCapabilities.current` before offering platform-specific services.
