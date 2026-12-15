# Cross-Device Quick Drop Implementation Plan

> **For agentic workers:** Implement task-by-task with strict TDD (Red → Green → Refactor) and verify with fresh `swift test`, DMG build, and `leaks` runtime inspection before completion.

**Goal:** Integrate AirDrop, 小米互联服务, and 鸿蒙星河互联 drag-and-drop & Dashboard file-picker Quick Drop into `BatteryMonitor` with Apple-native menu bar paperplane morphing, zero file copying, and zero memory leaks.

**Architecture:** Pure Swift + AppKit + QuartzCore across `BatteryCore` (models, validator, persisted preferences), `BatteryUI` (`FileShareDispatcher`, `StatusItemMorphView`, `DropPanelController`, `PopoverContentViewController` updates), and `BatteryMonitor` (`AppDelegate` wiring + `NSOpenPanel` picker).

**Tech Stack:** Swift 5.9+, AppKit, QuartzCore, XCTest, `scripts/build-dmg.sh`.

**Spec:** `docs/superpowers/specs/2026-12-15-cross-device-quick-drop-design.md`

## Global Constraints
- macOS 13.0+ deployment target, zero third-party dependencies.
- Pure native AppKit (`NSVisualEffectView(.popover)` + 9-slice rounded mask + `SubtleCardView`), monochrome `isTemplate = true` menu bar rendering with zero background fill.
- Strict zero-copy file handling: read only `file://` URLs; never read bytes or create temporary files.
- Zero memory leaks & 0% idle CPU/GPU: tear down all animations, timers, monitors, and URL references immediately when inactive.

## Review Focus
1. **Menu bar width stability & clarity:** Status item width must lock during morph and restore cleanly to `.variableLength` after exit animation, using `isTemplate = true` images only.
2. **Stale animation / rapid re-entry race:** Re-entering drag while exit animation is running must invalidate prior completion handlers via generation tokens so the morph never vanishes mid-drag.
3. **Drag-away outside app bounds:** If the user drags over the status item then moves away and releases on the desktop, the grace timer + drag watchdog must dismiss the panel and morph back to battery with 0 lingering timers.
4. **Disabled or missing ShareExtension:** If an extension is turned off in macOS Settings, dropping/clicking must gracefully open Sharing settings instead of crashing or silently failing.
5. **Retain cycles & leaked URLs:** Multiple open/drag/drop/cancel/close cycles must deallocate `DropPanelController`, `StatusItemMorphView`, and `SystemFileShareDispatcher` cleanly with zero retained `pendingFileURLs`.

---

### Task 1: QuickDrop Core Models, Zero-Copy Validator & Store Preferences (`BatteryCore`)
- **Files:** Create `Sources/BatteryCore/QuickDropModel.swift`, modify `Sources/BatteryCore/BatteryStore.swift`, create `Tests/BatteryCoreTests/QuickDropTests.swift`.
- **TDD:** Write failing tests for target identifiers, zero-copy URL sanitization (non-file filtering, dedup, missing path filtering, folder acceptance, summary formatting), and `BatteryStore` persistence (`quickDropEnabled`, per-target toggles). Implement and verify green.

### Task 2: Zero-Leak `FileShareDispatcher` (`BatteryUI`)
- **Files:** Create `Sources/BatteryUI/FileShareDispatcher.swift`, extend `Tests/BatteryCoreTests/QuickDropTests.swift`.
- **TDD:** Write failing tests for availability detection (`.ready` / `.extensionDisabled` / `.notInstalled`), zero-copy URL dispatch forwarding, icon caching bounded at `32×32pt`, and `weak` deallocation with zero retained services/URLs. Implement and verify green.

### Task 3: Menu Bar Morph Animation View (`StatusItemMorphView`) (`BatteryUI`)
- **Files:** Create `Sources/BatteryUI/StatusItemMorphView.swift`, extend `Tests/BatteryCoreTests/QuickDropTests.swift`.
- **TDD:** Write failing tests for morph state transitions (`idle → quickDrop → idle` via cancel & takeoff), width lock/unlock callbacks, generation-guarded rapid re-entry, Retina template images, waiting animation active only while active and `0` layer animations after exit, and `weak` deallocation. Implement and verify green.

### Task 4: Frosted-Glass Drop Panel & Unified Session Coordinator (`DropPanelController`) (`BatteryUI`)
- **Files:** Extract reusable `BorderedVibrancyView` in `Sources/BatteryUI/FloatingPanelController.swift`, create `Sources/BatteryUI/DropPanelController.swift`, extend `Tests/BatteryCoreTests/QuickDropTests.swift`.
- **TDD:** Write failing tests for `beginHoverDrag`, `presentWaitingSession`, target filtering, keyboard `1`/`2`/`3`/`Esc` handling, `pendingFileURLs` cleared synchronously on dispatch/cancel/close, disabled extension fallback action, grace-period cancellation on panel re-entry, rounded vibrancy mask, and multi-cycle `weak` deallocation leak regression tests. Implement and verify green.

### Task 5: Dashboard Bottom Quick Drop Entry, Settings Section & `AppDelegate` Integration
- **Files:** Modify `Sources/BatteryUI/PopoverContentViewController.swift`, modify `Sources/BatteryMonitor/AppDelegate.swift`, extend `Tests/BatteryCoreTests/PopoverAndIntegrationsTests.swift` and `Tests/BatteryCoreTests/QuickDropTests.swift`.
- **TDD:** Write failing tests verifying Dashboard displays `隔空快传` at the bottom (and hides when disabled), clicking invokes the file-picker callback, Settings shows the `隔空快传` master + 3 target toggles and availability labels, and existing Dashboard copy invariants still pass. Implement UI & `AppDelegate` wiring (with `NSOpenPanel` feeding `DropPanelController.presentWaitingSession`), and verify green.

### Task 6: Full Suite Verification, Release `.app`/`.dmg` Build, and Runtime `leaks` Audit
- Run full `swift test`, verify 0 warnings & 0 failures.
- Bump version in `scripts/build-dmg.sh` to `1.1.0` (or keep clean semantic version) and run `scripts/build-dmg.sh`.
- Launch built `BatteryMonitor.app` briefly, run `leaks` and `footprint`/`ps` to confirm 0 memory leaks and low memory/CPU footprint, then report exact verified results.
