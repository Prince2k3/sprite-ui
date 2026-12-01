---
title: Collection Keyboard Testing
tags: [spriteui, testing, duo]
created: 2026-11-30
updated: 2026-11-30
status: active
type: permanent
---

# Collection keyboard testing

The [[../Examples/EntityCollections/App/CollectionInventory.swift]] sample has
native touch, keyboard, and Remote checks. Its keyboard checks exercise
[[../Sources/GameUI/EntityFocusModifier.swift]] through real input events.

## Run on a Duo simulator

Create and boot a disposable Duo simulator with Xcode 27, then run:

```sh
python3 Tools/test-collection-keyboard.py --device SIMULATOR_UUID \
  --derived-data .build/collection-keyboard \
  --result-bundle .build/collection-keyboard.xcresult
```

Use a new result-bundle path for each run. The supplied simulator must already
be booted. Add `--only-testing EntityCollectionsPhoneTests/EntityCollectionsUITests/TEST_NAME`
for one case. The script does not erase or delete the supplied device.

On the tested Duo runtime, XCTest's `typeKey` returned without delivering a
UIKit key event. `typeText` also reported no keyboard-focused accessibility
element while SwiftUI reported focus and the hosting view was first responder.
Independent native HID events reached the same unmodified app and correctly
navigated and activated collection items.

The runner therefore sends keyboard down/up events through Xcode 27's simulator
HID service. This is test tooling on the Mac, with no library dependency or app
runtime hook. It uses simulator-only interop; an incompatible Xcode or missing
HID service fails the run explicitly. The Phone and TV CI jobs retain their
existing XCTest input routes.

## What the bridge verifies

XCTest writes a named key request to a private temporary directory. A host helper
sends that key to the explicitly selected simulator and acknowledges delivery.
The runner still checks the actual UI's focus, selected item, selection count,
scroll anchor, and bounded pool. It never calls an engine navigation or
activation method. Failed delivery is a test failure, with no retry through an
app API and no skipped assertions.

Only the UI-test runner receives the bridge directory in its copied `.xctestrun`
configuration. The game app receives neither the path nor a test command. The
original `.xctestrun` is preserved; the temporary configuration and directory are
removed after execution. Supported keys are limited to those used by the suite.

Run the tooling's configuration and failure-path checks with:

```sh
python3 -m unittest discover -s Tools/tests -p test_collection_keyboard.py
```
