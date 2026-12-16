# Liquid Glass Top-Layer Optics, Locked Control Center Motion & Auto-Dismiss Design

**Date:** 2026-12-16
**Project:** BatteryMonitor (`v1.4.0`)
**Status:** Approved (Approach A — Hybrid Native Architecture)

## 1. Intent & Why

Previous iterations of BatteryMonitor's macOS 26/27 Liquid Glass UI hit three compounding problems observed in real screen recordings on macOS 27.4:

1. **Dull, flat glass lacking Apple Control Center's top-layer specular sheen:** Empirical side-by-side renders on macOS 27.4 (`NSGlassEffectView` `.regular`/`.clear` and SwiftUI `.glassEffect`) proved that public third-party `NSGlassEffectView` renders a conservative, low-luminance rim in Dark Mode compared to first-party macOS 27 Control Center, and our linear `white: 0.14` tint further dulled cards at 75% transparency.
2. **Broken or stripped animations:** `NSGlassEffectContainerView` hoists all descendant `NSGlassEffectView` `CASDFElementLayer`s into an independent sibling `EffectsLayer`. Any `CALayer.transform` applied inside `NSGlassEffectContainerView` detached foreground text from the glass cards; removing all transforms in `9f954ed` left Liquid Glass with almost zero animation and stripped Classic Frosted animations as well.
3. **Subdued gray dead-panel bug on transparent gap clicks:** Transparent gaps (`alpha == 0`) inside the modular Liquid Glass window passed clicks through to the underlying application, deactivating `BatteryMonitor` and causing macOS 27 to drop `NSGlassEffectView` into its flat opaque subdued state—while `globalClickMonitor` refused to close because `panel.frame.contains(mouseLocation)` returned `true`.

## 2. Goals, Non-Goals & Anti-Goals

### Goals
- **Apple Control Center Liquid Glass optics:** Luminous top skylight crown + bottom caustic meniscus, two-tier `.continuous` squircle Fresnel specular rim (soft inner refraction bevel + crisp diagonal specular edge), subtle outer contact hairline, non-linear transparency modulation (`0%–100%`) with zero cliff, and readable secondary text over busy dark/light backdrops.
- **100%-locked animations across both modes:** Open bloom/glide, snappy `ease-out` symmetric close, multi-level Settings directional page transitions with synchronized height morph, mode switch without pixel shift (`0.00pt` card alignment), and tactile single-pop Q-弹 press/release in both Liquid Glass and Classic Frosted modes.
- **Zero subdued-glass lingering:** Clicking any transparent gap, shadow halo, or external app cleanly dismisses the panel without double-toggling the status bar icon or breaking drag/file-picker flows.
- **Zero regressions & zero idle cost:** `0.0%` idle CPU, `0%` idle GPU, `< 50 MB` RAM, `0 leaks for 0 total leaked bytes`, full macOS 13–15 compatibility (`macos-15` CI green), `Reduce Motion`, `Reduce Transparency`, and `Increase Contrast` support.

### Non-Goals
- No third-party UI libraries or private/undocumented CGS/AppKit SPIs.
- No SwiftUI migration (must compile cleanly on `macos-15` Xcode 16 CI while activating macOS 26/27 Liquid Glass via runtime bridging + `sdk 27.3` linking).

### Anti-Goals
- Never detach text from glass or frosted backdrop/mask during any animation frame.
- Never allow layer-level `opacity < 1` to darken macOS 27 SwiftUI-hosted `NSSegmentedControl` / `NSSwitch`.
- Never leave dead subdued flat-gray glass cards on screen after losing focus.
- Never steal focus away from System Settings or host apps when auto-dismissing.

## 3. Global Constraints
- Minimum deployment target: `macOS 13.0` (`Package.swift`), CI runner: `macos-15` (Xcode 16), local build SDK: `27.3` via `scripts/build-dmg.sh`.
- Pure Apple public frameworks (`AppKit`, `QuartzCore`, `CoreGraphics`, `Foundation`).
- Never touch or commit untracked workspace directory `GeminiCarbon/`.
- Preserve git safety tags `backup/pre-redesign` and `backup/pre-liquid-glass`.

## 4. Approaches Considered

| Dimension | Approach A (Selected): Hybrid Native Architecture | Approach B: Unified Transparent Shadow-Host |
| --- | --- | --- |
| **Liquid Glass (macOS 26+)** | Plain transparent `panel.contentView` → `animationRootView` → standalone `NSGlassEffectView` modules + 4-layer specular optics (NO `NSGlassEffectContainerView`). Full anchor-pivot scale bloom/collapse, directional page slide, and Q-弹 press. | Same as Approach A. |
| **Classic Frosted (and macOS 13–15)** | Keeps native `BorderedVibrancyView` (`maskImage` + `panel.hasShadow = true`), atomic window-level glide+fade open/close, full directional page slide & Q-弹 press inside the box, `0.00pt` card parity across mode switch, and fixes live Light↔Dark appearance observation. | Removes `maskImage` & native window shadow; wraps rounded `NSVisualEffectView` inside a wide `372pt+` transparent gutter with even-odd `CALayer` shadow cutout. |
| **Trade-offs** | Classic Frosted open/close uses smooth glide+fade rather than scale bloom, in exchange for authentic WindowServer shadow, strict `NSScrollView` clipping inside the `316pt` box, zero Light Mode shadow darkening, and zero macOS 13–15 corner-bleed risk. | Gives Classic Frosted scale bloom and zero `panel.contentView` swap, at the cost of ~64pt wider multi-monitor overhang, dynamic even-odd shadow-path maintenance, and unverified macOS 13–15 corner-bleed risk. |

**Decision:** User selected **Approach A**.

## 5. Detailed Design

### 5.1 Surface Host & Appearance Observation (`LiquidGlassSurfaceView.swift`)
- **Drop `NSGlassEffectContainerView` completely.**
- **Liquid Glass mode (`panel.hasShadow = false`)**:
  - `panel.contentView` is `TransparentSurfaceHostView` (`appearance = nil`, observes `viewDidChangeEffectiveAppearance()`, handles `mouseDown` + `rightMouseDown` outside interactive content via `onBackdropClick`).
  - Inside `TransparentSurfaceHostView` sits a full-bounds `animationRootView` (`wantsLayer = true`) which hosts `contentContainer`. AppKit never clobbers `animationRootView.layer.transform` during layout or backing-scale changes.
- **Classic Frosted mode (`panel.hasShadow = true`)**:
  - `panel.contentView` is `BorderedVibrancyView` (`maskImage` 9-slice rounded corners, `appearance = nil`, observes `viewDidChangeEffectiveAppearance()` via `onAppearanceChanged` callback — fixing the latent bug where pinning `contentContainer.appearance` blocked Light ↔ Dark updates!).
  - `contentContainer` stays pinned edge-to-edge inside `BorderedVibrancyView` with `contentContainer.appearance = .darkAqua / .aqua` (preventing macOS 27 `VibrantDark` electric-cyan switch flash).
- `PanelSurfaceHost.panelContentViewIsSurfaceForTesting` verifies `panel.contentView` is either `classicVibrancyView` or `transparentHostView`.

### 5.2 Four-Layer Control Center Specular Optics (`AdaptiveGlassModuleView`)
- Always keep `NSGlassEffectView.style = .regular` (`0`) across `0%–100%` transparency so text over code/wallpaper remains legible with zero mid-slider cliff.
- **Transparency & Specular Coupling** (`t = clamp(transparency, 0, 1)`):
  - `frosted = pow(1.0 - t, 1.35)`
  - Tint veil: Dark `NSColor(white: 0.10, alpha: frosted * 0.40)` / Light `NSColor(white: 0.98, alpha: frosted * 0.52)` (`nil` when `alpha <= 0.008`).
  - `specularGain = 0.65 + 0.40 * t` (`0.65` at 0% → `0.95` at 75% → `1.05` at 100%).
- **`GlassSpecularOpticsLayer` (mounted inside `bodyContainer.layer` at `zPosition = -1`, synced in `layout()` with disabled implicit actions; hidden when not in Liquid Glass or when `Reduce Transparency` is on)**:
  - Size tiers (`OpticsTier`):
    - `.card` (`cornerRadius >= 20`): `sizeScale = 1.00`, `bevelWidth = 2.8`, `rimWidth = 1.05`
    - `.capsule` (interactive rows `QuickDrop`, `SettingsNavRow`): `sizeScale = 0.92`, `bevelWidth = 2.2`, `rimWidth = 0.95`
    - `.pill` (small pills `Peripherals`, footer status, footnote, `cornerRadius <= 15`): `sizeScale = 0.80`, `bevelWidth = 1.5`, `rimWidth = 0.80`
  - **Layer 1 — Crown & Caustic Meniscus (`CAGradientLayer`)**: `cornerCurve = .continuous`, top `0..14%` skylight + bottom `85..100%` bounce, clear `34..85%` core; Y coordinates respect `isGeometryFlipped`.
  - **Layer 2 — Soft Inner Refraction Bevel (`CAGradientLayer`)**: masked by transparent `.continuous` squircle `CALayer` with `borderColor = .white`, `borderWidth = bevelWidth`, inset `0.5pt`.
  - **Layer 3 — Crisp Diagonal Fresnel Specular Rim (`CAGradientLayer`)**: masked by transparent `.continuous` squircle `CALayer` with `borderColor = .white`, `borderWidth = rimWidth`, `startPoint (0.10, top) → endPoint (0.90, bottom)`.
  - **Layer 4 — Outer Contact Hairline (`CALayer`)**: `0.5pt`, `.continuous`, `black @ 0.24` Dark / `black @ (t > 0.85 ? 0.14 : 0.10)` Light.
  - **Interactive shimmer**: Hover boosts crown & rim gain by `+16%` (`0.14s` smooth update); press boosts crown by `+25%` (`0.09s`).
- **Accessibility**:
  - `accessibilityDisplayShouldReduceTransparency`: hides glass & optics, switches to solid `windowBackgroundColor` / `controlBackgroundColor` + `0.75pt` `separatorColor`.
  - `accessibilityDisplayShouldIncreaseContrast`: enforces tint floor (`0.38` Dark / `0.48` Light), hides decorative crown sheen, replaces gradient rim with crisp uniform `1.0pt` high-contrast border (`white @ 0.55` Dark / `black @ 0.38` Light), and bumps Classic borders to `1.0pt`.
- **Control Center Radii, Contrast & HIG `effectIsInteractive`**:
  - Device tiles: `24pt`; large cards: `22pt`; `InteractiveQuickDropRowView`: `19pt` (H=38 true capsule); `SettingsNavRowView`: `22pt` (H=44 true capsule); small pills: `14pt`/`13pt`.
  - Runtime estimates & `活跃时长` lifted from `.tertiaryLabelColor` to `NSColor.labelColor.withAlphaComponent(0.64)` (monospacedDigit) for legibility over dark code; `CircularGaugeView` track ring lifted to `0.18` in Dark Mode (`0.14` in Light Mode).
  - `effectIsInteractive` stays `false` on static info/control cards, `DropPanelController.dropGlassModule`, AND interactive cards driven by `AppleSpringMotion` (avoiding double-squish).

### 5.3 Five Synchronized Animations (`GlassControls.swift`, `FloatingPanelController.swift`, `DropPanelController.swift`, `PopoverContentViewController.swift`)
1. **Open**:
   - **Liquid Glass**: `AppleSpringMotion.animateControlCenterBloom` on `surfaceHost.animationRootView` with exact `anchorButton.midX` pivot (clamped `[24, w-24]`, top edge): `scale 0.915`, `dy +4pt → Identity`, `mass: 0.80, stiffness: 505, damping: 35.4, v0: 0` (`ζ ≈ 0.88`, zero overshoot clip, zero child stagger). Fade driven atomically by WindowServer `panel.animator().alphaValue` (`0 → 1`, `0.14s`, `(0.23, 1, 0.32, 1)`).
   - **Classic Frosted**: Atomic WindowServer glide (`dy +10pt → 0`, `ctx.allowsImplicitAnimation = true`, `0.18s`, `(0.23, 1, 0.32, 1)`) + `panel.animator().alphaValue` (`0 → 1`, `0.14s`).
   - **Drop Panel**: Matches active mode (Liquid Glass bloom from anchor pivot; Classic Frosted atomic glide+fade).
2. **Close (Interruptible & Snappy `ease-out`)**:
   - **Liquid Glass**: `AppleSpringMotion.animateControlCenterCollapse` on `animationRootView` from `layer.presentation()` → `scale 0.92, dy +4pt` (`0.15s`, `(0.23, 1, 0.32, 1)` — NEVER `ease-in`), paired with `panel.animator().alphaValue = 0` (`0.13s`, `(0.23, 1, 0.32, 1)`). `setPopoverVisible(false)` runs on completion (not before close starts), guarded by `animationGeneration`. Re-opening mid-collapse interrupts seamlessly from live `presentation()` transform and `panel.alphaValue`.
   - **Classic Frosted**: Atomic WindowServer retract (`dy +8pt`, `ctx.allowsImplicitAnimation = true`, `0.14s`, `(0.23, 1, 0.32, 1)`) + `panel.animator().alphaValue = 0` (`0.12s`).
3. **Multi-Level Settings Navigation (`Dashboard ↔ SettingsRoot ↔ Subpages`) — Both Modes**:
   - Distance-adaptive shared duration `d = min(0.26, max(0.20, 0.18 + Double(deltaHeight) / 1100.0))` and shared curve `(0.22, 1.0, 0.36, 1.0)` for BOTH `panel.animator().setFrame` AND incoming page `transform.translation.x` (`±18pt → 0` in Liquid Glass `< 26pt` gutter, `±16pt → 0` in Classic; page `opacity` strictly `1.0` so `NSSegmentedControl`/`NSSwitch` never darken).
   - Header morph: `titleLabel` translates `±10pt → 0` (`0.20s`) + fades `0 → 1` (`0.15s`); `backButton`/`refreshButton`/`settingsButton` pop (`0.86 → 1.0` + fade `0.16s`) ONLY when `isHidden` actually flips (`depth 0 ↔ 1`; `backButton` stays static during `depth 1 ↔ 2`).
4. **Mode Switch (`经典磨砂 ↔ 液态玻璃`)**:
   - `0.16s` handoff after user segment click so macOS 27's native capsule glides smoothly, then `0.00pt` visible card coordinate preservation + smooth height morph (`0.22s` reveal / `0.18s` collapse) + subtle `transparencySliderSection` slide (`+6pt → 0`, `0.20s`).
5. **Q-弹 Press & Release — Both Modes**:
   - Enabled identically in Liquid Glass AND Classic Frosted!
   - `InteractiveQuickDropRowView` & `SettingsNavRowView`: press `0.972` (Glass) / `0.968` (Classic), `90ms`, specular boost `+25%`; release `mass: 0.72, stiffness: 460, damping: 25.5, v0: 1.4` (`ζ ≈ 0.70`, single refined pop).
   - `GlassActionButton`: circle `0.935` (`damping: 23.8`), capsule `0.960` (`damping: 25.0`), plus subtle hover pill background in Classic mode.
   - `DropTargetCardView`: release damping raised to `24.5` (`ζ ≈ 0.68`).

### 5.4 Bulletproof Transparent-Gap Click & Auto-Dismiss Guards
- **Global click monitor (both `FloatingPanelController` & `DropPanelController`)**: Remove `if self.panel.frame.contains(mouseLocation) { return }`. Only exempt `anchorButton`'s screen rect. Any click delivered by WindowServer to another app (including pass-through clicks on `alpha == 0` gaps) immediately dismisses the panel (`restoreFocus: false`).
- **Shadow-halo backdrop clicks (both panels)**: Root transparent view overrides both `mouseDown` and `rightMouseDown`, firing `onBackdropClick` when the click falls outside the visible content frame (in `DropPanelController`, active only when `state == .awaitingSelection`).
- **Application / Window Resign observers**:
  - `FloatingPanelController`: observes `NSApplication.didResignActiveNotification` + `NSWindow.didResignKeyNotification` (for `panel`), installed ONLY while open with `anchorButton != nil`, torn down unconditionally in `removeEventMonitors()` and `deinit`. Exempts clicks where `anchorFrame.contains(NSEvent.mouseLocation) && NSEvent.pressedMouseButtons != 0` to prevent `StatusItemMorphView` `mouseUp` double-toggle! Always calls `close(restoreFocus: false)`.
  - `DropPanelController`: observes `NSApplication.didResignActiveNotification` ONLY while `anchorButton != nil && state == .awaitingSelection`, with the same `anchorButton` exemption and `restoreFocus: false` (skips `didResignKeyNotification` so `NSOpenPanel` / Finder 150ms key bounces never falsely dismiss waiting sessions; never fires during `.hoveringDrag`).
