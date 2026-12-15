# BatteryMonitor Cross-Device Quick Drop Design Specification

**Date:** 2026-12-15  
**Target Platform:** macOS 13.0+ (Apple Silicon `arm64`)  
**Repository:** `BatteryMonitor` (integrated directly into existing menu bar app)

---

## 1. Intent & Goals

Integrate a unified, Apple-native drag-and-drop file sharing flow ("隔空快传") directly into `BatteryMonitor` so the user can drop or pick files from a single menu bar slot and route them seamlessly to:

1. **AirDrop** (`com.apple.share.AirDrop.send` — Apple devices)
2. **小米互联服务** (`com.xiaomi.hyperConnect.ShareExtension` — Xiaomi devices)
3. **鸿蒙星河互联** (`com.HarmonyOSInterconnection.app.MacShare` — HarmonyOS devices)

### Design Principles (Apple HIG + BatteryMonitor Invariants)
- **Single Menu Bar Slot, Zero Clutter:** No extra status bar icon. When idle, the menu bar shows only `BatteryMonitor`'s monochrome peripheral battery rings (`isTemplate = true`).
- **Seamless Menu Bar Morph & Clarity:** Dragging files over the status item (or entering Quick Drop from the Dashboard) locks `statusItem.length` so neighboring icons never jump, smoothly cross-morphs the battery indicator via Apple spring physics (`CASpringAnimation`) into a crisp monochrome `[paperplane.fill  • • •]` cluster (`isTemplate = true`), and runs a continuous paperplane float + radar halo + staggered 3-dot floating wave animation until transfer starts or cancels. On send, the dots dissolve and the paperplane plays a smooth takeoff glide before the battery indicator springs cleanly back into place.
- **Unified Drop Panel:** A frosted-glass floating `NSPanel` matching `FloatingPanelController` (`NSVisualEffectView(.popover)` + 9-slice `12pt` rounded mask + `0.5pt` hairline border + `SubtleCardView` cards) showing the enabled share targets side-by-side.
- **Two Entry Points, One Shared Session Flow:**
  1. **Menu bar drag-and-drop:** Hover to expand drop panel → release over target card to send in 1 gesture (or release directly on menu bar icon to keep panel in `.awaitingSelection` waiting state for click or `1`/`2`/`3`, `Esc` to cancel).
  2. **Dashboard bottom Quick Drop row:** Styled identically to `BatteryMonitor`'s main popover (`SubtleCardView` row right above the footer). Clicking opens native `NSOpenPanel` (multi-file & folder selection), then invokes the exact same `presentWaitingSession(with:relativeTo:)` flow (paperplane morph + waiting animation + 3-target drop panel).
- **Strict Zero-Copy File Handling:** `BatteryMonitor` extracts only original `file://` URLs from `NSPasteboard` / `NSOpenPanel` (`urlReadingFileURLsOnly: true`), never reads file bytes, never generates temporary copies, and never decodes dragged file thumbnails.
- **Strict Zero-Leak & 0% Idle Overhead:**
  - Single long-lived `SystemFileShareDispatcher` (`NSSharingServiceDelegate`) with zero per-transfer retained service/delegate arrays.
  - `pendingFileURLs` cleared synchronously on dispatch, cancel, close, and `deinit`.
  - Target icons downsampled once to a fixed `32×32pt` Retina bitmap cache (`< 50 KB` total).
  - All `NSEvent` monitors, leave-grace `DispatchWorkItem`, drag-abort watchdog timer, and Core Animation layers exist strictly while a Quick Drop session is active and tear down unconditionally on close and `deinit`.

---

## 2. Architecture & Component Boundaries

- **`BatteryCore/QuickDropModel.swift` + `BatteryStore.swift`**:
  - `ShareTargetID`, `ShareTargetAvailability`, `ShareTargetDescriptor`, `QuickDropSessionState`, `QuickDropFileValidator`.
  - Persistent preferences in `BatteryStore` (`quickDropEnabled`, per-target visibility switches).
- **`BatteryUI/FileShareDispatcher.swift`**:
  - Protocol `ShareServiceDispatching` + `SystemFileShareDispatcher` implementing zero-copy `NSSharingService` lookup, availability probing (`.ready` / `.extensionDisabled` / `.notInstalled`), `32×32pt` icon caching, and one-click jump to macOS Sharing Extension settings.
- **`BatteryUI/StatusItemMorphView.swift`**:
  - Transparent clickable + draggable overlay view hosted inside `statusItem.button`.
  - Handles `[.fileURL]` dragging, width-locking callback, Retina `isTemplate = true` battery ↔ paperplane morph animations, continuous waiting animation, and takeoff/cancel teardown with animation generation tokens.
- **`BatteryUI/DropPanelController.swift`**:
  - Shared `BorderedVibrancyView` frosted-glass chrome + reusable `DropTargetCardView`s + `DropPanelController` session coordinator (`beginHoverDrag`, `presentWaitingSession`, `dispatch`, `cancelSession`, `close`).
  - Handles hover handoff grace period (`0.28s`), hover-drag abort watchdog (`0.15s`, active only during `.hoveringDrag`), `1`/`2`/`3`/`Esc` keyboard shortcuts, global outside-click dismissal, and haptic feedback.
- **`BatteryUI/PopoverContentViewController.swift` + `BatteryMonitor/AppDelegate.swift`**:
  - Adds bottom `隔空快传` action row on Dashboard (reusing `presentWaitingSession` via `NSOpenPanel`).
  - Adds compact `隔空快传` section in Settings page (master switch + 3 target switches + live availability badge / `去开启` action).
  - Coordinates clean mutual exclusion between Battery Dashboard and Drop Panel and morph-aware battery icon updates.
