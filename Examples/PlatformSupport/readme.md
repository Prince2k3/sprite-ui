---
title: Apple Platform Smoke App
tags: [spriteui, platforms, verification]
created: 2026-11-28
updated: 2026-11-28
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

The cyan square should move left and right. The Frames counter should keep
increasing. Press Pause: the square and counter should stop. Resume should
continue without a large jump. Reset should return the square to the center
and restart the counter. Background the app, return, and repeat the check.

All platforms use the same component, system, and `GameView` source. On watchOS,
SwiftUI's native SpriteView supplies the frame loop. Buttons provide controls
without assuming touch gestures or an attached gamepad.

This app does not test native Apple services, Metal viewports, captures, Core
Image effects, or controller hardware. Those require separate supported-platform
checks; the platform guide lists their availability.
