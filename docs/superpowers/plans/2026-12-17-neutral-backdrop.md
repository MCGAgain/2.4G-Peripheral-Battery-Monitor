# Neutral Backdrop Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Separate glass color from live, feathered background blur and prevent a frosted-only exit.

**Architecture:** Keep the glass controls and animate a single isolated native blur output using the existing visibility clock. Do not use a full-window tinted material as a blur control.

**Tech Stack:** Swift, AppKit, QuartzCore, XCTest.

**Spec:** `docs/superpowers/specs/2026-12-17-neutral-backdrop-design.md`

## Global Constraints

macOS 13 minimum; native glass on 26+; no private selectors, screen capture, extra polling or idle animation. 50 MB target. Preserve existing local changes.

## Review Focus

- Dark and light appearances must not restore a solid wash.
- Blur zero must remove background sampling entirely.
- Narrow panels and Retina edges must taper within the existing bounds.
- Interrupted close must not restore a stale underlay.
- Reduced transparency and unsupported systems must retain classic fallback.

### Task 1: Isolate background sampling and exit timing

**Files:** `Sources/BatteryUI/LiquidGlassSurfaceView.swift`, `Tests/BatteryCoreTests/PopoverAndIntegrationsTests.swift`.

**Interfaces:** `PanelSurfaceHost.setBackdropBlur(_ amount: Double)`, `ControlCenterBackdrop.setVisibility(_ fraction: CGFloat)`.

- [ ] Add `testNeutralBackdropStopsBeforeGlassExit`: mount a real panel, check `XCTAssertLessThanOrEqual(ControlCenterBackdrop.gutter, 26)`, check no visible fill on top of the filtered branch and no sampling when window alpha falls below 0.5. Repeat with an interrupted close. Exercise live appearance switches and reduced transparency fallback.
- [ ] Run `swift test --filter PopoverAndIntegrationsTests` and verify the old HUD and exit behavior fail the new expectations.
- [ ] Isolate only the filtered output, drop unrelated tint layers on this decoration only, and suppress the decoration if separation is unavailable. Feather within the specified bounds, with six fully clear points, checking four sides at 1× and 2×. Use the existing visibility progress for both directions. No second timer.
- [ ] Repeat the filtered tests and check the mounted output during close, not only the standalone mask.

### Task 2: Two independent controls and release verification

**Files:** `Sources/BatteryCore/BatteryStore.swift`, `Sources/BatteryUI/PopoverContentViewController.swift`, `Sources/BatteryUI/FloatingPanelController.swift`, `Sources/BatteryUI/DropPanelController.swift`, `Sources/BatteryMonitor/AppDelegate.swift`, `Tests/BatteryCoreTests/PopoverAndIntegrationsTests.swift`.

**Interfaces:** `BatteryStore.backdropBlur: Double`, `onBackdropBlurChange: ((Double) -> Void)?`; forward to both hosts via `setBackdropBlur(_:)`.

- [ ] Exercise both sliders in the appearance page; verify `XCTAssertEqual(store.liquidGlassTransparency, 0.5)`, `XCTAssertEqual(reloaded.backdropBlur, 0.7)` at defaults, independent persistence after changes and no `onChange` notification. Verify zero disables the blur only.
- [ ] Run `swift test --filter PopoverAndIntegrationsTests` and verify the missing independent control fails.
- [ ] Keep the old color value, label it accurately and add the separate blur slider. Clamp to 0…1, and apply only to existing surfaces; seed new panels with the saved strength. No new HID or widget work.
- [ ] Run `swift test`, `git diff --check`, release stress test and verify the signed app and mounted DMG match. Verify a text background, colored wallpaper, edge falloff and the second half of close separately from source-mask checks.
