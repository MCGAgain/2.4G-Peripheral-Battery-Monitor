# BatteryMonitor (macOS) Design Specification

**Date:** 2026-12-12  
**Target Platform:** macOS (Apple Silicon `arm64`, macOS 13.0+ deployment target)  
**Repository:** `MCGAgain/2.4G-Peripheral-Battery-Monitor`  
**Distribution Format:** Native macOS `.app` packaged inside a ready-to-install `.dmg`

---

## 1. Intent & Why

On Windows, the user relies on the open-source `BatteryHub` (`ferloom/Wireless-Device-Battery-Monitor`) utility to see wireless peripheral battery levels in the taskbar. On macOS, existing open-source menu bar tools (such as `BatteryDock`) do not support the user's two 2.4GHz peripherals:

1. **Akko Air 01** (2.4GHz Rongyuan wireless keyboard receiver)
2. **Xiaomi Wireless Mouse 4 Pro** (`XMWXMS04PYM`, 2.4GHz receiver, dry-cell battery reporting exact 1% granularity)

The goal is a minimal, native macOS menu bar application—visually modeled after **`Stats` (`exelban/stats`)**—that monitors both 2.4GHz receivers directly over macOS `IOKit.hid` with near-zero system resource impact, packaged cleanly as a `.dmg`.

---

## 2. Goals, Non-Goals, and Anti-Goals

### Goals
- Support a **pluggable 2.4GHz HID driver architecture (`HIDBatteryDriver` + `DriverRegistry`)** designed for GitHub open-source extensibility:
  - **`RongyuanDriver`**: ships with the full community-verified **80+ Rongyuan 2.4GHz receiver VID:PID table** (Akko, Attack Shark, AJAZZ, EWEADN, etc.), dynamically reading paired keyboard and/or mouse slots and deriving clean device names (`0x38EE:0x0004` → `Akko Air 01`).
  - **`XiaomiMouseDriver`**: supports Xiaomi Wireless Mouse 4 Pro (`0x2717:0x50FC`, dry-cell battery with exact 1% granularity) and structured cleanly for additional Xiaomi G-HUB devices.
- Dynamically track **1..N discovered 2.4GHz devices**, displaying enabled devices inside a **single menu bar icon slot** with circular ring gauge + numeric percentage for each device.
- Provide **multi-device management in the Settings (`⚙`) control page**: per-device toggle to show/hide in the menu bar, and ability to forget/remove disconnected cached devices.
- Match Apple HIG and `Stats` monochrome aesthetics: pure monochrome template ink (`NSImage.isTemplate = true`) that automatically switches black/white with macOS wallpaper and light/dark mode, with a **100% transparent background** (no capsule/pill/box fill; macOS owns the menu bar background).
- Provide a clean, native **Stats-style frosted-glass popover** on click displaying per-device circular gauges, online/sleep/disconnected status, lightweight battery trend history (from already-polled readings), and essential connection metadata.
- Deliver ultra-low resource usage:
  - **Memory:** Total process RSS strictly **< 100 MB**, targeting **≤ 50 MB** (expected ~15–25 MB).
  - **CPU:** **~0.0%** idle; brief millisecond wakeups only on coalesced poll ticks or user click, never preventing system sleep or disturbing foreground workloads.
  - **GPU:** **0.0%** (no WebView, no Metal/OpenGL continuous rendering, no `CVDisplayLink`; static CoreGraphics bitmaps redrawn only when displayed state changes).
- Require **zero macOS Input Monitoring permission** (all supported drivers talk strictly to Vendor-Defined HID collections).
- Package cleanly for GitHub open-source release (MIT license, generic bundle ID `io.github.batterymonitor.app`, clear `README.md` with supported devices & contributor guide for adding new drivers, and installable `.dmg`).

### Non-Goals
- Cross-platform support (Windows/Linux).
- Bluetooth battery monitoring or third-party vendor devices beyond Akko Air 01 and Xiaomi Mouse 4 Pro (though the HID driver abstraction should remain clean enough to add new devices later).
- Keystroke / mouse-click counting: **explicitly excluded**. Live protocol inspection confirmed neither device's firmware exposes hardware key/click counters over HID, and software counting via `CGEventTap` would require Input Monitoring permission and wake CPU on every input event—violating core constraints.
- Configuration/remapping/DPI-editing features (read-only battery monitoring only).

### Anti-Goals (What Would Make This a Failure)
- Putting a filled rectangle/pill background behind the menu bar icon.
- Showing polling interval text (such as "每 60s" / "refreshes every 60s") in the main popover UI.
- Using colorful, skeuomorphic, or non-native UI chrome/icons that clash with macOS and `Stats`.
- Bundling heavy runtimes (Electron, Tauri/WebView, Python interpreter) or GPU-driven UI toolkits (egui, iced).
- Clearing valid battery percentages to `0%` or `--` every time a 2.4GHz mouse or keyboard enters short idle sleep.

---

## 3. Verified Hardware & HID Protocols

Both protocols were extracted from authoritative sources and **verified live on the user's actual hardware on macOS via `IOKit.hid`**.

> **Important macOS IOKit Note:** When `reportID == 0`, macOS `IOHIDDeviceSetReport` / `IOHIDDeviceGetReport` and `IOHIDDeviceRegisterInputReportCallback` pass **only the payload bytes** without prepending a leading `0x00` report ID byte (unlike Windows `HidD_*` / `hidapi` which prepend `buf[0] = 0x00`). All byte indices below are macOS IOKit payload offsets (verified directly against hardware).

### 3.1 Akko Air 01 (`Akko 2.4G Wireless Keyboard`, Rongyuan 2.4G Protocol)
- **Source:** `ferloom/Wireless-Device-Battery-Monitor` (`src/drivers/rongyuan.rs`) & `qu1ncky/BatteryTray`
- **USB / HID Matching:**
  - `VendorID`: `0x38EE` (14574)
  - `ProductID`: `0x0004` (4)
  - `PrimaryUsagePage`: `0xFFFF` (65535)
  - `PrimaryUsage`: `0x0002` (2)
  - `MaxFeatureReportSize`: `64`
- **Query Sequence (Feature Report, Report ID `0`):**
  1. `IOHIDDeviceSetReport(dev, kIOHIDReportTypeFeature, 0, cmd, 64)` where `cmd = [0xF7, 0x00, 0x00, ...]` (64 bytes).
  2. Sleep `25 ms`.
  3. `IOHIDDeviceGetReport(dev, kIOHIDReportTypeFeature, 0, &resp, &len)` (64 bytes).
  4. Retry up to 3 times (100 ms apart) if `resp[1..5]` are all zero (receiver not yet populated).
- **Verified Live Response:** `00 40 00 00 01 01 01 00 ...`
  - `resp[0]`: `canRead` (`0x00` or `0x01`)
  - `resp[1]`: Keyboard battery percentage (`0x40` = `64%`; valid range `1...100`; `0` right after wake means "not yet reported")
  - `resp[2]`: Mouse slot battery percentage (unused on this keyboard-only receiver, `0x00`)
  - `resp[3]`: Keyboard offline flag (`0x00` = online/awake; non-zero = asleep/offline)
  - `resp[4]`: Mouse offline flag (`0x01` = offline)
  - `resp[5]`: `canSend` flag
- **Parsing Rules:**
  - If `(resp[1] | resp[2] | resp[3] | resp[4] | resp[5]) == 0`: treat as "not ready" and retry.
  - If `resp[3] == 0` and `(1...100).contains(resp[1])`: `.online(level: Int(resp[1]))`.
  - If `resp[3] != 0`: `.asleep` (preserve last known level if available).
  - If `resp[3] == 0` and `resp[1] == 0`: `.onlinePendingLevel` (preserve last known level if available).

### 3.2 Xiaomi Wireless Mouse 4 Pro (`Mi Mouse 4 Pro Receiver`, `M001`)
- **Source:** Official Xiaomi G-HUB WebHID frontend (`https://d.mihub.fun` → `index-BbzxWOJP.js`, class `_6` & `M001` handlers)
- **USB / HID Matching:**
  - `VendorID`: `0x2717` (10007)
  - `ProductID`: `0x50FC` (20732)
  - `PrimaryUsagePage`: `0xFF03` (65283)
  - `PrimaryUsage`: `0x0000` (0)
  - `MaxInputReportSize`: `32`, `MaxOutputReportSize`: `32`
- **Query Sequence (Output Report → Input Report, Report ID `0`):**
  1. Register input report callback via `IOHIDDeviceRegisterInputReportCallback` and schedule on a dedicated background `CFRunLoop` (or run temporarily on a worker thread only during the query, then unschedule & close—keeping zero persistent thread wakeups!).
  2. Send Output Report: `IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0, cmd, 32)` where `cmd = [0x00, 0x16, 0x00, ...]` (32 bytes; `0x16` = 22 = `getBatteryInfo`).
  3. Wait up to `1.0 s` for an Input Report with `reportLength >= 5` and `bytes[1] == 0x16`.
- **Verified Live Response:** `00 16 02 01 58 00 00 00 ...`
  - `bytes[0]`: `deviceStatus` (`0` or `1` = awake/online; `2` = sleeping)
  - `bytes[1]`: Command echo (`0x16` = 22)
  - `bytes[2]`: Payload length (`0x02`)
  - `bytes[3]`: `batteryStatus` (`0x01`)
  - `bytes[4]`: Exact battery percentage (`0x58` = `88%`; valid range `1...100`)
- **Parsing Rules:**
  - If `bytes[0] == 2`: `.asleep` (preserve last known level).
  - Else if `(bytes[0] == 0 || bytes[0] == 1)` and `(1...100).contains(bytes[4])`: `.online(level: Int(bytes[4]))`.
  - If `bytes[4] == 0`: ignore zero glitch (as the official web driver explicitly ignores `battery === 0`) and preserve last known level.
  - If no `0x16` reply arrives within timeout while the receiver is still attached: `.asleep` (mouse is asleep and did not answer radio poll; preserve last known level).

---

## 4. Approaches Considered & Selected Approach

| Approach | Summary | Trade-offs | Decision |
| :--- | :--- | :--- | :--- |
| **A. Pure Swift + AppKit + Native `IOKit.hid`** | Same native stack as `exelban/stats`. Zero third-party dependencies. CoreGraphics monochrome `NSImage(isTemplate: true)` + `NSVisualEffectView` popover. Compiled directly with local Apple Swift 6.4 and packaged via `hdiutil`. | macOS-only (matches user's exact target). Fastest path to pixel-accurate Stats aesthetics and guaranteed `< 25 MB` RAM / `0%` GPU. | **Selected** |
| **B. Pure Rust + `objc2-app-kit` + `IOKit` FFI** | Native macOS UI via Rust Objective-C bindings without WebView or GPU UI crates. | Comparable runtime footprint (~15–25 MB), but requires installing Rust/Cargo toolchain and writing substantial unsafe AppKit FFI boilerplate for Stats-style popover layouts and refinements. | Not selected |
| **C. Tauri / Electron / egui / Python+rumps** | WebView, Metal-rendered Rust GUI, or Python scripting. | Violates core constraints: WebView exceeds 100 MB RAM + uses GPU; egui/iced uses Metal GPU and looks non-native; Python complicates `.dmg` packaging and footprint. | Ruled out |

---

## 5. UX & Visual Design

### 5.1 Menu Bar Single-Slot Icon (`NSStatusItem`)
- **Single status item** (`NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)`).
- **Zero background fill:** Transparent `NSImage` rendered at exact Retina backing scale (`2x`/`3x`) with `image.isTemplate = true`. Only vector strokes, glyphs, and text are drawn—macOS automatically handles light/dark menu bar ink and hover highlight.
- **Typography:** System monospaced digits (`NSFont.monospacedDigitSystemFont`) so icon width never jitters when numbers change.
- **Three Built-In Layouts (Switchable in Settings `⚙`, Default = Layout 1):**
  1. **Layout 1 (Default — Ring + Mini Glyph + Percentage Side-by-Side, ~94pt × 22pt):**
     - Left block (Akko Air 01): 14pt circular ring arc (28% alpha track + full-opacity foreground arc) with a minimal monochrome line-art keyboard glyph centered inside + `64%` (`11pt` medium tabular digits) beside it.
     - Right block (Mi Mouse 4 Pro): matching 14pt circular ring arc with a minimal monochrome line-art mouse glyph centered inside + `88%` beside it.
  2. **Layout 2 (Compact Stacked Two-Row, ~46pt × 22pt):**
     - Top row: `K` + 7.5pt mini ring + `64%` (`8.8pt` semibold tabular digits).
     - Bottom row: `M` + 7.5pt mini ring + `88%` (`8.8pt` semibold tabular digits).
  3. **Layout 3 (Pure Dual Rings with Digits Inside + `K`/`M`, ~58pt × 22pt):**
     - `K` + 16pt ring containing `64` centered inside; `M` + 16pt ring containing `88` centered inside.
- **Visual States:**
  - **Online:** Full monochrome foreground opacity (100%).
  - **Asleep (receiver attached, device sleeping, last known percentage exists):** Keep last known percentage and ring arc rendered at reduced opacity (~45%) so the user still knows the battery level while immediately recognizing the device is asleep.
  - **Disconnected / No reading yet:** Track ring only (no fill arc) + `--` at reduced opacity (~45%).
- **Dynamic Redraw Policy:** Redraw the `NSImage` **only** when `(keyboardState, mouseState, selectedLayout, backingScale)` actually changes. Zero timers tied to drawing.

### 5.2 Click-to-Open Detail Popover (Stats Style)
- **Container:** Non-activating floating `NSPanel` (or `NSPopover` configured without awkward arrow chrome if cleaner—Stats uses a floating borderless `NSPanel` positioned neatly 4–6pt below the status item) backed by `NSVisualEffectView(material: .popover, blendingMode: .behindWindow, state: .active)`, 12pt corner radius, 0.5pt `separatorColor` border. Auto-dismisses when clicking anywhere outside or pressing `Esc`.
- **Main View (~276pt wide):**
  - **Header Row:** Title `Peripherals` (13pt semibold) on the left; two monochrome SF Symbol icon buttons on the right: `arrow.clockwise` (manual refresh) and `gearshape` (toggle Settings subview).
  - **Dashboard Section (2-Column Equal Cards):**
    - Two subtle translucent inner cards (`controlTextColor` at ~5% alpha fill, 8pt radius), one for **Akko Air 01** and one for **Mi Mouse 4 Pro**.
    - Each card displays:
      - Large 64pt circular ring gauge (monochrome system foreground arc, tabular percentage centered e.g. `64%` or `--`, dimmed when asleep/disconnected).
      - Device name (`Akko Air 01` / `Mi Mouse 4 Pro`).
      - Concise status subtitle (`2.4G · 在线` / `2.4G · 休眠` / `未连接`).
  - **Battery Trend Sparkline (Lightweight, Stats-Inspired):**
    - Compact dual-series (solid line = Keyboard, dashed line = Mouse) monochrome sparkline chart showing up to the last 48 recorded samples (in-memory only, plus optional lightweight persistence of last known percentage across restarts via `UserDefaults`).
    - Drawn with CoreGraphics only when the popover is opened or new data arrives while open. Hidden cleanly or showing a quiet baseline until ≥ 2 samples exist.
  - **Details Key-Value Table:**
    - Clean hairline-separated Stats-style rows (left muted label, right tabular value):
      - `Akko Air 01`: `2.4GHz · 38EE:0004` (or `未连接`)
      - `Mi Mouse 4 Pro`: `2.4GHz · 2717:50FC` (or `未连接`)
      - `上次更新`: relative/clock time (e.g. `刚刚` / `11:25`) — **explicitly omitting any polling-interval text like "每 60s"**.
  - **Footer Row:**
    - Left: clean subtle status or app version (`v1.0`).
    - Right: `退出` button (monochrome, native hover).
- **Settings Subview (Toggled in-place by clicking `⚙`, back button returns to Dashboard):**
  - **设备管理 (Multi-Device Control):** Lists all known/discovered 2.4G devices (with live status dot/badge and USB VID:PID); each row has a native toggle for **在菜单栏显示** (so users with multiple peripherals choose which devices occupy the menu bar slot) and, for disconnected cached devices, a subtle **移除** button to forget stale history.
  - **菜单栏样式:** Segmented / radio selector for Layout 1 (图标+环+百分比), Layout 2 (上下双行), Layout 3 (字母+环内数字) with instant live update.
  - **登录时启动:** Native `NSSwitch` bound to `SMAppService.mainApp` (gracefully reports status if app hasn't been moved to `/Applications`).
  - **低电量提醒:** Native `NSSwitch` (default ON), hooked into **macOS Notification Center (`UNUserNotificationCenter`)** to display clean native macOS top-right notification banners at **20%**, **10%**, and **5%** (once per tier per discharge cycle).
    - **Concise Copy:**
      - `≤ 20%`: Title `<DeviceName> 电量低`, Body `剩余 XX%`
      - `≤ 10%`: Title `<DeviceName> 电量过低`, Body `剩余 XX%，建议充电` (rechargeable) / `剩余 XX%，建议更换电池` (replaceable dry-cell like Mi Mouse 4 Pro)
      - `≤ 5%`: Title `<DeviceName> 电量即将耗尽`, Body `剩余 XX%，请立即充电` / `剩余 XX%，请立即更换电池`
    - **Jump & Jitter Protection:** If battery drops across multiple tiers between polls (e.g. 24% → 8%), mark all crossed tiers as notified and emit **only one** notification (for the lowest crossed tier). Each tier resets only after battery rises strictly above `tier + 5%` (`> 25%`, `> 15%`, `> 10%`) so dry-cell voltage bounce never causes repeat popups.
    - **Bundle Safety:** Only access `UNUserNotificationCenter.current()` when running inside a `.app` bundle (`Bundle.main.bundleURL.pathExtension == "app"`), and implement `UNUserNotificationCenterDelegate.userNotificationCenter(_:willPresent:)` returning `[.banner, .sound]` so alerts display cleanly even while the popover is open.
  - **退出应用:** Clean quit button. (Also a clean Quit link in popover footer.)

---

## 6. Power, Concurrency, and Resource Architecture

- **Process Model:** Single `LSUIElement = true` process (no Dock icon, no helper daemon, no background web server).
- **HID Access Model:**
  - Persistent `IOHIDManager` registered ONLY for USB device matching/removal notifications (two matching dictionaries: `0x38EE:0x0004` and `0x2717:0x50FC`) so hot-plug/unplug of either receiver is detected instantly without polling USB buses.
  - Actual HID report queries run off the main thread on a dedicated serial `DispatchQueue(qos: .utility)`.
  - Each poll opens the matched vendor HID interface, runs the quick read-only query (`~30 ms` for Akko, `< 100 ms` typical / `1000 ms` max timeout for Xiaomi), and immediately closes the interface—leaving zero active RunLoop listeners when idle!
- **Polling & Power Management:**
  - Single `DispatchSourceTimer` firing every **60 seconds** with **10 seconds leeway** (`DispatchTimeInterval.seconds(10)`) so macOS coalesces wakeups with existing system activity.
  - Observe `NSWorkspace.willSleepNotification`, `NSWorkspace.screensDidSleepNotification`, and `DistributedNotificationCenter` `com.apple.screenIsLocked` → **pause timer** while sleeping/locked.
  - Observe `NSWorkspace.didWakeNotification`, `NSWorkspace.screensDidWakeNotification`, and `com.apple.screenIsUnlocked` → **resume timer** and trigger a single delayed refresh (after 2s so USB receivers finish re-enumerating).
  - Clicking the menu bar icon to open the popover triggers an immediate asynchronous refresh (debounced to at most once every 5s to avoid rapid spam).
  - On first launch, restore last known percentages from `UserDefaults` (marked as stale/asleep until first live poll succeeds) so a sleeping peripheral immediately shows a meaningful cached reading rather than blank `--`.

---

## 7. Build, Packaging (`.dmg`), and Verification Criteria

### Build & Packaging
- **Build System:** Swift Package Manager (`Package.swift`) or clean `Makefile`/build script invoking `swiftc -O -target arm64-apple-macosx13.0` with zero external dependencies (linking only `AppKit`, `IOKit`, `ServiceManagement`, `UserNotifications`).
- **App Bundle (`BatteryMonitor.app`):**
  - `Contents/MacOS/BatteryMonitor`
  - `Contents/Info.plist` (`LSUIElement = true`, `CFBundleIdentifier`, `CFBundleShortVersionString`, `NSHighResolutionCapable = true`)
  - `Contents/Resources/AppIcon.icns` (minimal monochrome macOS-style battery-ring app icon generated programmatically at build time via CoreGraphics + `iconutil`)
  - Ad-hoc signed (`codesign --force --deep --sign - BatteryMonitor.app`) so macOS launches cleanly and `UNUserNotificationCenter` / `SMAppService` work properly.
- **DMG Artifact (`dist/BatteryMonitor-1.0.0-arm64.dmg`):**
  - Created via native `hdiutil create -volname "BatteryMonitor" -srcfolder <staging> -ov -format UDZO ...` containing `BatteryMonitor.app` and a symlink to `/Applications`.

### Verification Criteria
1. **Protocol Unit Tests (`swift test`):**
   - Akko/Rongyuan parser tests: valid online level (`00 40 00 00 01 01`), sleeping (`resp[3] == 1`), not-ready all-zero reply, boundary levels (`0`, `1`, `100`, `101`).
   - Xiaomi 4 Pro parser tests: valid online reply (`00 16 02 01 58`), sleeping (`deviceStatus == 2`), zero-battery glitch ignored, non-`0x16` packets ignored, short frames rejected.
   - Device state machine tests: online → asleep retains last level dimmed; asleep → online restores full opacity; receiver unplugged → disconnected; multi-tier low-battery notification logic (`20%`, `10%`, `5%` each fire once per discharge cycle, multi-tier jump emits only the lowest crossed tier, and `+5%` hysteresis prevents dry-cell bounce re-triggers).
2. **Live Hardware Verification (on user's Mac):**
   - Run compiled binary / `.app` against connected Akko Air 01 and Xiaomi Mouse 4 Pro receivers and verify live battery readings match hardware without triggering any Input Monitoring permission dialog.
3. **Resource Budget Verification:**
   - Launch `BatteryMonitor.app`, let it run across idle & poll cycles, and measure via `ps` / `top` / `footprint`:
     - Total memory (RSS / physical footprint) strictly `< 100 MB` (target `≤ 50 MB`).
     - Idle CPU `~0.0%`.
     - GPU usage `0.0%`.
4. **DMG Verification:**
   - Mount `dist/BatteryMonitor-1.0.0-arm64.dmg` via `hdiutil attach`, verify `.app` + `/Applications` symlink, verify `codesign --verify`, and confirm clean launch.

---

## 8. Left to the Builder

The builder has discretion over:
- Exact Swift source file layout and module boundaries inside the repository.
- Subpixel Retina stroke widths, padding constants, and exact SVG/Bezier paths for the miniature monochrome keyboard/mouse glyphs (must remain crisp at 1×/2× Retina in 22pt height with zero background fill).
- Popover positioning geometry (edge clamping near right/bottom screen margins and MacBook notch handling) and subtle open/close transitions (avoiding continuous GPU animations).
- Exact `CFBundleIdentifier` naming (e.g. `com.local.BatteryMonitor`) and programmatic app icon artwork consistent with the monochrome ring aesthetic.
