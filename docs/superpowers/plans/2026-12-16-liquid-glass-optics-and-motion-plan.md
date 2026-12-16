# Liquid Glass Optics, Locked Control Center Motion & Auto-Dismiss Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver Apple Control Center–grade 4-layer Liquid Glass specular optics, 100%-locked open/close/page/Q-弹 animations across Liquid Glass and Classic Frosted modes (Approach A), and bulletproof transparent-gap / resign auto-dismiss with zero leaks or regressions.

**Architecture:** Drop `NSGlassEffectContainerView` so each standalone `NSGlassEffectView` keeps its `CASDFLayer` inside its own `BackingLayer`, mounted under a plain transparent `panel.contentView` + child `animationRootView` with a GPU-locked 4-layer `.continuous` squircle specular stack inside `bodyContainer.layer`. Classic Frosted retains Apple's native `BorderedVibrancyView` (`maskImage` + `panel.hasShadow = true`) with fixed live Light↔Dark observation and atomic window open/close glide+fade, while sharing identical `0.00pt` card geometry, directional page slides, and Q-弹 micro-interactions.

**Tech Stack:** Swift 5.9+ / AppKit / QuartzCore / CoreGraphics / XCTest (deployment target macOS 13.0, CI `macos-15`, local link `sdk 27.3`).

**Spec:** [2026-12-16-liquid-glass-optics-and-motion-design.md](../specs/2026-12-16-liquid-glass-optics-and-motion-design.md)

## Global Constraints
- Minimum macOS 13.0 deployment target; must compile cleanly on `macos-15` Xcode 16 CI (all macOS 26/27 symbols bridged safely at runtime).
- Pure Apple public APIs only; zero third-party deps, zero private CGS/AppKit SPIs.
- Idle budget: `0.0%` CPU, `0%` GPU (zero lingering animations), `< 50 MB` RAM, `0 leaks for 0 total leaked bytes`.
- Never touch or stage untracked directory `GeminiCarbon/`; preserve tags `backup/pre-redesign` and `backup/pre-liquid-glass`.

## Review Focus
1. **Status bar double-toggle on `mouseDown`/`mouseUp`**: Clicking `anchorButton` while panel is open fires resign notification on `mouseDown` before `StatusItemMorphView` triggers `onClicked` on `mouseUp` → resign guard MUST exempt `anchorButton` hit with pressed mouse buttons (tested in Task 3).
2. **`DropPanelController` `.hoveringDrag` & `NSOpenPanel` race**: App is inactive during `.hoveringDrag`, and `NSOpenPanel` emits transient key bounces on return → `DropPanelController` resign observer MUST fire ONLY in `.awaitingSelection` on `didResignActive` (tested in Task 4).
3. **Classic Frosted Light ↔ Dark appearance stuck**: `contentContainer.appearance` is pinned to `.darkAqua`/`.aqua` to block `VibrantDark` cyan switch flash → system appearance changes MUST be observed on `BorderedVibrancyView` / `TransparentSurfaceHostView` (`appearance == nil`) (tested in Task 1).
4. **Mid-collapse reopen interruptibility**: Clicking status bar icon mid-collapse must cancel `orderOut`, bump `animationGeneration`, and bloom smoothly from live `presentation()` without a 1-frame flash or hidden panel (tested in Task 3).
5. **High-contrast / Reduce Transparency & Flipped Coordinates**: `accessibilityDisplayShouldIncreaseContrast` must enforce tint veil floor & crisp border; `GlassSpecularOpticsLayer` must handle `isGeometryFlipped` cleanly and leave 0 retain cycles / 0 animations on close (tested in Task 1 & Task 2).

---

### Task 1: Standalone `PanelSurfaceHost`, 4-Layer `GlassSpecularOpticsLayer`, and Appearance Observer Fix

**Files:**
- Modify: `Sources/BatteryUI/LiquidGlassSurfaceView.swift`
- Modify: `Sources/BatteryUI/CircularGaugeView.swift` (Dark Mode track ring `0.14 → 0.18`)
- Test: `Tests/BatteryCoreTests/PopoverAndIntegrationsTests.swift`

**Interfaces:**
- Produces:
  - `TransparentSurfaceHostView` (internal): plain `NSView` mounted directly as `panel.contentView` in Liquid Glass mode (`appearance == nil`), with `var onAppearanceChanged: (() -> Void)?`, `var onBackdropClick: (() -> Void)?`, `weak var interactiveBoundsView: NSView?`, overriding `viewDidChangeEffectiveAppearance()`, `mouseDown(with:)`, and `rightMouseDown(with:)`.
  - `BorderedVibrancyView`: adds `var onAppearanceChanged: (() -> Void)?` called in `viewDidChangeEffectiveAppearance()` (fixing C6).
  - `GlassOpticsTier` (`enum`: `.card`, `.capsule`, `.pill`) and `GlassSpecularOpticsLayer` (`CALayer` subclass managing Layers 1–4 with `configure(bounds:cornerRadius:tier:transparency:isDark:increaseContrast:hoverBoost:pressBoost:isFlipped:)`).
  - `AdaptiveGlassModuleView`: adds `opticsTier: GlassOpticsTier`, `setInteractiveHighlight(hovered:pressed:)`, `isSpecularOpticsActiveForTesting: Bool`, and `layout()` syncing `GlassSpecularOpticsLayer` frame with `CATransaction.setDisableActions(true)`.
  - `PanelSurfaceHost`: removes `NSGlassEffectContainerView`; adds `let animationRootView: NSView` mounted edge-to-edge inside `transparentHostView` in Liquid Glass mode; adds `var onBackdropClick: (() -> Void)?` and `weak var interactiveBoundsView: NSView?`; exposes `isUsingNativeLiquidGlassForTesting`, `panelContentViewIsSurfaceForTesting`, `usesGlassContainerForTesting` (`false`), and `classicMaskImageForTesting`.

- [ ] **Step 1: Add unit test assertions for standalone glass surface, specular optics layer, and non-linear tint/contrast behavior in `PopoverAndIntegrationsTests.swift`**
- [ ] **Step 2: Run `swift test --filter PopoverAndIntegrationsTests` to verify new assertions fail before implementation**
- [ ] **Step 3: Implement `TransparentSurfaceHostView`, `GlassSpecularOpticsLayer`, updated `AdaptiveGlassModuleView`, updated `PanelSurfaceHost` in `LiquidGlassSurfaceView.swift`, and Dark Mode gauge track ring `0.18` in `CircularGaugeView.swift`**
- [ ] **Step 4: Run `swift test --filter PopoverAndIntegrationsTests` to verify Task 1 tests pass**

---

### Task 2: Refined Apple Control Center Motion Tokens & Dual-Mode Q-弹 / Page / Header Transitions

**Files:**
- Modify: `Sources/BatteryUI/GlassControls.swift`
- Modify: `Sources/BatteryUI/PopoverContentViewController.swift`
- Test: `Tests/BatteryCoreTests/PopoverAndIntegrationsTests.swift`

**Interfaces:**
- Produces in `AppleSpringMotion` (`GlassControls.swift`):
  - `static func animateControlCenterBloom(view: NSView, pivot: CGPoint)` — unified scale `0.915` + `dy +4pt → Identity`, `mass: 0.80, stiffness: 505, damping: 35.4, initialVelocity: 0.0` (reads live `presentation()` if interrupting collapse; NO child stagger, NO layer opacity!).
  - `static func animateControlCenterCollapse(view: NSView, pivot: CGPoint, completion: @escaping () -> Void)` — `livePresentation → scale 0.92, dy +4pt`, `0.15s`, snappy `ease-out` `(0.23, 1.0, 0.32, 1.0)` (NO layer opacity — window drives alpha atomically!).
  - `static func animatePageEntrance(view: NSView, titleView: NSView?, direction: PageTransitionDirection, slideDistance: CGFloat, duration: TimeInterval)` — shared curve `(0.22, 1.0, 0.36, 1.0)`, transform-only on `view` (`opacity == 1.0`), `±10pt` + fade on `titleView`.
  - `static func animateHeaderButtonReveal(button: NSView)` — scale `0.86 → 1.0` + opacity `0 → 1` (`0.16s`, `(0.23, 1.0, 0.32, 1.0)`).
  - Updated `animateRebound` default spring (`mass: 0.72, stiffness: 460, damping: 25.5, initialVelocity: 1.4`) and `GlassActionButton` circle `0.935` (`damping: 23.8`) / capsule `0.960` (`damping: 25.0`) + Classic hover pill.
- Produces in `PopoverContentViewController`:
  - Removes `!isUsingModuleGlassForTesting` guard in `InteractiveQuickDropRowView` & `SettingsNavRowView` (enabling Q-弹 squish/rebound + specular hover/press shimmer in BOTH modes, with `interactiveGlass: false` to prevent double-squish).
  - Enables directional page slide in BOTH Liquid Glass (`dx = ±18pt`) and Classic Frosted (`dx = ±16pt`), plus visibility-change-gated header button pop (`depth 0 ↔ 1` only; `backButton` rock-steady `depth 1 ↔ 2`).
  - Applies Control Center radii (`24pt` device tiles, `22pt` large cards, `19pt`/`22pt` capsule rows, `14pt`/`13pt` pills), `opticsTier` per module, `0.16s` segmented control handoff + subtle slider reveal, and lifted `0.64` secondary label contrast for runtime text.
  - Exposes `contentBoundsViewForBackdrop: NSView` (`rootStack`).

- [ ] **Step 1: Add/update tests in `PopoverAndIntegrationsTests.swift` verifying dual-mode page animation, Control Center radii/tiers, and zero lingering idle animations**
- [ ] **Step 2: Implement refined `AppleSpringMotion` & `GlassActionButton` in `GlassControls.swift` and updated `PopoverContentViewController.swift`**
- [ ] **Step 3: Run `swift test --filter PopoverAndIntegrationsTests` to verify Task 2 passes**

---

### Task 3: FloatingPanelController Locked Open/Close & Bulletproof Auto-Dismiss Guards

**Files:**
- Modify: `Sources/BatteryUI/FloatingPanelController.swift`
- Test: `Tests/BatteryCoreTests/PopoverAndIntegrationsTests.swift`

**Interfaces:**
- Consumes: `PanelSurfaceHost.animationRootView`, `PanelSurfaceHost.onBackdropClick`, `PanelSurfaceHost.interactiveBoundsView`, `AppleSpringMotion.animateControlCenterBloom/Collapse`.
- Produces in `FloatingPanelController`:
  - `open(relativeTo:)`: computes exact local `anchorPivot` from `anchorButton.midX` (clamped `[24, w-24]`, top edge). Liquid Glass runs `animateControlCenterBloom(view: surfaceHost.animationRootView, pivot:)` + atomic `panel.animator().alphaValue` (`0 → 1`, `0.14s`). Classic Frosted runs atomic `panel.animator().setFrame` (`dy +10pt → 0`, `allowsImplicitAnimation = true`, `0.18s`) + `panel.animator().alphaValue`. Re-opening mid-collapse interrupts seamlessly from live presentation transform & alpha.
  - `close(restoreFocus:)`: Liquid Glass runs symmetric `animateControlCenterCollapse` (`0.15s` `ease-out`) + `panel.animator().alphaValue = 0` (`0.13s`), delaying `setPopoverVisible(false)` to completion guarded by `animationGeneration`. Classic Frosted runs symmetric atomic retract (`dy +8pt`, `allowsImplicitAnimation = true`, `0.14s` `ease-out`) + `alphaValue = 0`.
  - Event monitors & resign observers:
    - `globalClickMonitor`: removes `panel.frame.contains(mouseLocation)` (exempts ONLY `anchorButton`), calls `close(restoreFocus: false)`.
    - `surfaceHost.onBackdropClick` (both `mouseDown` + `rightMouseDown` outside `rootStack`): calls `close(restoreFocus: false)`.
    - `resignActiveObserver` (`NSApplication.didResignActiveNotification`) + `resignKeyObserver` (`NSWindow.didResignKeyNotification` on `panel`), installed ONLY when `anchorButton != nil`, torn down in `removeEventMonitors()` and `deinit`, exempting clicks inside `anchorButton` while mouse is pressed (prevents `mouseUp` double-toggle!).
  - Testable hook `internal func handleResignEventForTesting(mouseInAnchor: Bool, mousePressed: Bool)` + `internal func handleGlobalClickForTesting(at screenPoint: NSPoint, anchorFrame: NSRect?) -> Bool`.

- [ ] **Step 1: Add regression tests in `PopoverAndIntegrationsTests.swift` for transparent-gap global click dismissal, resign auto-dismiss, anchor double-toggle exemption, and zero retain cycles**
- [ ] **Step 2: Run failing tests to verify red**
- [ ] **Step 3: Implement updated `FloatingPanelController.swift`**
- [ ] **Step 4: Run `swift test --filter PopoverAndIntegrationsTests` to verify green**

---

### Task 4: DropPanelController Standalone Glass, Locked Bloom/Close & Safe Auto-Dismiss

**Files:**
- Modify: `Sources/BatteryUI/DropPanelController.swift`
- Test: `Tests/BatteryCoreTests/QuickDropTests.swift`

**Interfaces:**
- Consumes: `PanelSurfaceHost.animationRootView`, `PanelSurfaceHost.onBackdropClick`, `PanelSurfaceHost.interactiveBoundsView`, `AdaptiveGlassModuleView(interactiveGlass: false, opticsTier: .card)`.
- Produces in `DropPanelController`:
  - `dropGlassModule` sets `interactiveGlass: false` and `opticsTier: .card` (fixes whole-tray distortion on inner target hover/click).
  - `DropTargetCardView` updates rebound damping to `24.5` (`ζ ≈ 0.68`).
  - `presentPanel` / `closeInternal` mirror `FloatingPanelController`'s Approach A open/close (Liquid Glass anchor bloom/collapse on `surfaceHost.animationRootView` + atomic `panel.animator().alphaValue`; Classic Frosted atomic glide+fade with `allowsImplicitAnimation = true`, `ease-out` close).
  - `globalClickMonitor` removes `panel.frame.contains(mouseLocation)` (exempts ONLY `anchorButton`).
  - `surfaceHost.onBackdropClick` cancels ONLY when `state == .awaitingSelection` (handles shadow-halo `mouseDown` + `rightMouseDown`).
  - `resignActiveObserver` (`NSApplication.didResignActiveNotification`) installed ONLY when `anchorButton != nil && state == .awaitingSelection` (skips `didResignKey` to protect `NSOpenPanel`/Finder handoff; never fires during `.hoveringDrag`), calling `cancelSession(restoreFocus: false)` with `anchorButton` press exemption; removed unconditionally in `removeEventMonitors()` and `deinit`.
  - Testable hook `internal func handleResignActiveForTesting(mouseInAnchor: Bool, mousePressed: Bool)`.

- [ ] **Step 1: Add regression tests in `QuickDropTests.swift` verifying `.hoveringDrag` does NOT dismiss on resign-active while `.awaitingSelection` DOES dismiss cleanly with zero retain cycles**
- [ ] **Step 2: Implement updated `DropPanelController.swift`**
- [ ] **Step 3: Run full `swift test` to verify all unit tests pass**

---

### Task 5: Post-Implementation Code Review, Live Build, Frame-by-Frame Self-Test & Leak Audit

**Files:**
- Verify only (no untracked `GeminiCarbon/` touched).

- [ ] **Step 1: Dispatch independent Senior Code Reviewer subagent (`code-reviewer.md` template) across full diff `9f954ed..HEAD` and address all Critical / Important issues**
- [ ] **Step 2: Run full `swift test` and `bash scripts/build-dmg.sh`, verify `otool -l` (`minos 13.0 / sdk 27.3`) & `codesign --verify --deep --strict`**
- [ ] **Step 3: Install `/Applications/BatteryMonitor.app`, launch live, and run automated macOS 27.4 live visual verification (capturing actual rendered Dark/Light Liquid Glass optics, mid-flight open bloom, mid-flight page slide, transparent-gap click dismiss, Classic Frosted switch, and verifying `0.0%` idle CPU, `< 50 MB` RAM, and `0 leaks for 0 total leaked bytes`)**
- [ ] **Step 4: Clean up temporary scratch lab files if desired, commit cleanly on `main` (never touching `GeminiCarbon/`), and report verified evidence to the user before any GitHub push**
