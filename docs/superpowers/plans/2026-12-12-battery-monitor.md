# BatteryMonitor (macOS) Universal Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build an open-source, extensible native macOS menu bar app (`BatteryMonitor.app` + `dist/BatteryMonitor-1.0.0-arm64.dmg`) in pure Swift + AppKit + `IOKit.hid` with a pluggable 2.4GHz HID driver architecture (shipping 80+ Rongyuan 2.4G receivers including Akko Air 01 + Xiaomi Wireless Mouse 4 Pro), dynamic 1..N device UI in a single transparent monochrome menu bar slot, Stats-style frosted-glass popover with multi-device management, and 20%/10%/5% macOS notifications.

**Architecture:** Split into three SwiftPM targets with zero third-party dependencies: `BatteryCore` (dynamic multi-device models, `HIDBatteryDriver` protocol + `DriverRegistry`, `RongyuanDriver` with 80+ receiver VID:PIDs, `XiaomiMouseDriver`, multi-device `BatteryStore` with history ring buffer & visibility preferences, 20%/10%/5% `LowBatteryEvaluator`, and `IOKit.hid` transport + hot-plug `PeripheralPoller`), `BatteryUI` (AppKit zero-background monochrome template `MenuBarRenderer` for 1..N devices across 3 layouts, Stats-style `FloatingPanelController`, `PopoverContentViewController` with dashboard + multi-device management Settings subview, `CircularGaugeView`, `BatterySparklineView`, `AppRuntimeGuards`), and `BatteryMonitor` (thin executable wiring `AppDelegate`, `UNUserNotificationCenter`, `SMAppService`, and sleep/lock/wake observers).

**Tech Stack:** Swift 6.4 (SwiftPM), AppKit, CoreGraphics, IOKit (`IOKit.hid`), ServiceManagement (`SMAppService`), UserNotifications (`UNUserNotificationCenter`), `iconutil`, `codesign`, `hdiutil`.

**Spec:** `docs/superpowers/specs/2026-12-12-battery-monitor-design.md`

## Global Constraints

- Platform: macOS 13.0+ (`arm64`), zero external Swift packages or third-party dependencies.
- Open-source hygiene: MIT license, generic `CFBundleIdentifier = io.github.batterymonitor.app`, clean `README.md` with supported devices and contributor guide for new drivers.
- Process & permissions: single `LSUIElement = true` agent process; zero Input Monitoring permission required (Vendor-Defined HID collections only).
- Resource budget: total RSS strictly `< 100 MB` (target `≤ 50 MB`), idle CPU `~0.0%`, GPU `0.0%` (no WebView, no Metal/OpenGL, no `CVDisplayLink`, no background animation timers).
- Menu bar item: single `NSStatusItem`, `NSImage.isTemplate = true`, **100% transparent background** (zero pill/card/box fill; macOS owns menu bar background and light/dark ink).
- Popover copy rule: **never** display polling-interval text (such as "每 60s") in the main popover.
- No keystroke/mouse-click counters anywhere.
- macOS IOKit Report ID `0` payload semantics: `IOHIDDeviceSetReport` / `IOHIDDeviceGetReport` / input report callbacks pass payload bytes directly without a leading `0x00` report ID byte.

## Review Focus

1. **Duplicate app launch** — Launching `BatteryMonitor.app` twice must not spawn duplicate menu bar icons; `AppRuntimeGuards.shouldTerminateAsDuplicate` exits cleanly (Task 5).
2. **Sleep / zero-glitch / physical unplug across dynamic 1..N devices** — Sleeping mouse timing out or sending `battery == 0`, or sleeping Rongyuan slot (`offline != 0`), preserves last known level dimmed; physical USB removal marks only that receiver's device(s) `.disconnected` (Task 2).
3. **Dry-cell voltage bounce & multi-tier jump on 20%/10%/5% alerts** — `tier + 5%` hysteresis prevents bounce spam; multi-tier jump emits only ONE notification for the lowest crossed tier; rechargeable devices say `"充电"` while replaceable dry-cell devices say `"更换电池"` (Task 2).
4. **Menu bar zero-background transparency, Retina scaling, and 0/1/2/3+ device layouts** — All 3 layouts set `isTemplate = true`, stay `≤ 22pt` tall, leave corner/background pixels strictly alpha `0`, and gracefully render 0 visible devices (subtle placeholder) as well as 1, 2, or 3+ visible devices (Task 4).
5. **Bundle safety outside `.app` & multi-device settings persistence** — Guard `UNUserNotificationCenter.current()` behind `.app` bundle check; per-device `showInMenuBar` toggles and `removeDevice(id:)` persist cleanly across restarts (Tasks 2 & 5).

---

### Task 1: Project Scaffolding, Multi-Device Models & Pluggable HID Drivers (`BatteryCore`)

**Files:**
- Create: `.gitignore`
- Create: `Package.swift`
- Create: `Sources/BatteryCore/DeviceModel.swift`
- Create: `Sources/BatteryCore/Drivers/HIDBatteryDriver.swift`
- Create: `Sources/BatteryCore/Drivers/RongyuanDriver.swift`
- Create: `Sources/BatteryCore/Drivers/XiaomiMouseDriver.swift`
- Create: `Sources/BatteryCore/Drivers/DriverRegistry.swift`
- Create: `Sources/BatteryMonitor/main.swift` (minimal placeholder)
- Test: `Tests/BatteryCoreTests/ProtocolDriverTests.swift`

**Interfaces:**
- Produces in `BatteryCore`:
  - `public enum PeripheralKind: String, Codable, CaseIterable, Sendable { case keyboard, mouse, headset, gamepad }`
  - `public enum PowerSource: String, Codable, Equatable, Sendable { case rechargeable, replaceableBattery }`
  - `public enum ConnectionState: String, Codable, Equatable, Sendable { case online, asleep, disconnected }`
  - `public struct BatterySample: Codable, Equatable, Sendable { public let timestamp: Date; public let level: Int }`
  - `public struct DeviceDescriptor: Codable, Equatable, Hashable, Sendable { public let id: String; public let name: String; public let kind: PeripheralKind; public let powerSource: PowerSource; public let vendorID: Int; public let productID: Int; public let transportLabel: String }` with computed `usbIdentifier: String` (`"XXXX:YYYY"` uppercase hex).
  - `public struct DeviceSnapshot: Equatable, Sendable { public let descriptor: DeviceDescriptor; public let state: ConnectionState; public let level: Int?; public let lastUpdated: Date?; public let history: [BatterySample]; public let showInMenuBar: Bool }`
  - `public enum MenuBarLayout: String, Codable, CaseIterable, Sendable { case ringWithIconAndPercent, compactStacked, letterAndRingDigits }`
  - `public enum HIDReadingResult: Equatable, Sendable { case online(level: Int); case onlinePendingLevel; case asleep; case notReady; case ignored }`
  - `public struct HIDDeviceMatch: Equatable, Hashable, Sendable { public let vendorID: Int; public let productID: Int; public let usagePage: Int; public let usage: Int }`
  - `public struct HIDInterfaceInfo: Equatable, Sendable { public let vendorID: Int; public let productID: Int; public let usagePage: Int; public let usage: Int; public let productName: String; public let maxFeatureReportSize: Int; public let maxInputReportSize: Int; public let maxOutputReportSize: Int }`
  - `public protocol HIDSession { func sendFeatureReport(_ data: [UInt8], reportID: Int) -> Bool; func getFeatureReport(reportID: Int, length: Int) -> [UInt8]?; func sendOutputReport(_ data: [UInt8], reportID: Int) -> Bool; func readInputReport(timeoutSeconds: TimeInterval, matcher: ([UInt8]) -> Bool) -> [UInt8]? }`
  - `public struct DriverPollResult: Equatable, Sendable { public let descriptor: DeviceDescriptor; public let reading: HIDReadingResult }`
  - `public protocol HIDBatteryDriver: Sendable { var driverID: String { get }; var matchCriteria: [HIDDeviceMatch] { get }; func matches(_ info: HIDInterfaceInfo) -> Bool; func poll(info: HIDInterfaceInfo, session: HIDSession) -> [DriverPollResult] }`
  - `public struct RongyuanDriver: HIDBatteryDriver` (full 80+ VID:PID receiver table including `0x38EE:0x0004` → `"Akko Air 01"`, clean product-name normalizer, `static func makeStatusRequest(length: Int = 64) -> [UInt8]`, `static func parseStatus(_ payload: [UInt8]) -> (keyboard: HIDReadingResult, mouse: HIDReadingResult)?`)
  - `public struct XiaomiMouseDriver: HIDBatteryDriver` (`0x2717:0x50FC`, `"Mi Mouse 4 Pro"`, `.replaceableBattery`, `static func makeBatteryRequest(length: Int = 32) -> [UInt8]`, `static func parseBatteryReport(_ payload: [UInt8]) -> HIDReadingResult`)
  - `public struct DriverRegistry: Sendable` (`public static let `default`: DriverRegistry`, `public let drivers: [any HIDBatteryDriver]`, `public var allMatchCriteria: [HIDDeviceMatch]`, `public func driver(for info: HIDInterfaceInfo) -> (any HIDBatteryDriver)?`)

- [ ] **Step 1: Create `.gitignore` and `Package.swift`**
- [ ] **Step 2: Write failing tests in `Tests/BatteryCoreTests/ProtocolDriverTests.swift`** verifying `RongyuanDriver` (live `00 40 00 00 01 01` → 64% keyboard online, dual-slot reply, asleep, pending, notReady, 80+ receiver list including `0x38EE:0x0004` and `0x3151:0x402D`, product name cleaning), `XiaomiMouseDriver` (live `00 16 02 01 58` → 88% `.replaceableBattery`, asleep `deviceStatus == 2`, timeout → `.asleep`, `battery == 0` glitch ignored), and `DriverRegistry` matching.
- [ ] **Step 3: Run `swift test --filter ProtocolDriverTests` and verify it fails.**
- [ ] **Step 4: Implement models and drivers to pass all tests.**
- [ ] **Step 5: Run `swift test --filter ProtocolDriverTests` and verify PASS.**
- [ ] **Step 6: Commit.**

---

### Task 2: Multi-Device State Store, History Ring Buffer & 20%/10%/5% Low-Battery Evaluator (`BatteryCore`)

**Files:**
- Create: `Sources/BatteryCore/LowBatteryEvaluator.swift`
- Create: `Sources/BatteryCore/BatteryStore.swift`
- Test: `Tests/BatteryCoreTests/StateAndAlertsTests.swift`

**Interfaces:**
- Consumes from Task 1: `DeviceDescriptor`, `DeviceSnapshot`, `ConnectionState`, `BatterySample`, `MenuBarLayout`, `HIDReadingResult`, `DriverPollResult`, `PowerSource`.
- Produces in `BatteryCore`:
  - `public struct LowBatteryAlert: Equatable, Sendable { public let deviceID: String; public let deviceName: String; public let tier: Int; public let level: Int; public let title: String; public let body: String }`
  - `public final class LowBatteryEvaluator` (`tiers = [20, 10, 5]`, `hysteresisMargin = 5`, `func evaluate(device: DeviceDescriptor, level: Int, enabled: Bool) -> LowBatteryAlert?`, `func reset(deviceID: String)`)
  - `public final class BatteryStore` (`init(defaults: UserDefaults = .standard, historyLimit: Int = 48)`, `var onChange: (() -> Void)?`, `var onAlert: ((LowBatteryAlert) -> Void)?`, `var layout: MenuBarLayout`, `var lowBatteryAlertsEnabled: Bool`, `var devices: [DeviceSnapshot]`, `var menuBarDevices: [DeviceSnapshot]`, `func snapshot(for deviceID: String) -> DeviceSnapshot?`, `func applyPollResults(_ results: [DriverPollResult], attachedReceiverKeys: Set<String>, at date: Date = Date())`, `func markReceiverDisconnected(vendorID: Int, productID: Int)`, `func setShowInMenuBar(_ visible: Bool, for deviceID: String)`, `func removeDevice(id: String)`)

- [ ] **Step 1: Write failing tests in `Tests/BatteryCoreTests/StateAndAlertsTests.swift`** covering:
  - 20%/10%/5% exact Chinese alert copy for `.rechargeable` (`"建议充电"` / `"请立即充电"`) vs `.replaceableBattery` (`"建议更换电池"` / `"请立即更换电池"`).
  - Multi-tier jump (`26 → 8`) emitting only ONE alert (`tier == 10`, `level == 8`).
  - Dry-cell voltage bounce hysteresis (`20 → 25 → 19` does NOT re-trigger; `26 → 20` DOES re-trigger).
  - Dynamic 1..N device registration, sleep level preservation (dimmed), zero-glitch ignored, physical receiver unplug marking only that receiver's devices `.disconnected` (`level == nil`), cold-start cached restore as `.asleep`.
  - Multi-device management: `setShowInMenuBar(false, for:)` filters `menuBarDevices` while keeping device in `devices` and persisting across restarts; `removeDevice(id:)` forgets a disconnected device and clears its cache.
  - 48-sample history ring buffer cap.
- [ ] **Step 2: Run `swift test --filter StateAndAlertsTests` and verify FAIL.**
- [ ] **Step 3: Implement `LowBatteryEvaluator.swift` and `BatteryStore.swift`.**
- [ ] **Step 4: Run `swift test --filter StateAndAlertsTests` and verify PASS.**
- [ ] **Step 5: Commit.**

---

### Task 3: Native `IOKit.hid` Transport & Hot-Plug Power-Aware `PeripheralPoller` (`BatteryCore`)

**Files:**
- Create: `Sources/BatteryCore/HIDTransport.swift`
- Create: `Sources/BatteryCore/PeripheralPoller.swift`
- Test: `Tests/BatteryCoreTests/PollerTests.swift`

**Interfaces:**
- Consumes from Tasks 1–2: `HIDBatteryDriver`, `DriverRegistry`, `HIDInterfaceInfo`, `HIDSession`, `DriverPollResult`, `BatteryStore`.
- Produces in `BatteryCore`:
  - `public protocol PeripheralScanner: Sendable { func scanAndPoll(registry: DriverRegistry) -> (results: [DriverPollResult], attachedReceiverKeys: Set<String>) }`
  - `public final class IOKitHIDScanner: PeripheralScanner, @unchecked Sendable` (enumerates matched vendor HID interfaces via `IOHIDManager`, opens each matched `IOHIDDevice`, invokes its matched `HIDBatteryDriver.poll(info:session:)` using an `IOKitHIDSession`, and closes it immediately so zero persistent HID threads/callbacks remain when idle).
  - `public final class PeripheralPoller` (`init(store: BatteryStore, registry: DriverRegistry = .default, scanner: PeripheralScanner = IOKitHIDScanner(), pollInterval: TimeInterval = 60, leeway: TimeInterval = 10, debounceInterval: TimeInterval = 5)`, `func start()`, `func stop()`, `func pause()`, `func resume(after delay: TimeInterval = 2.0)`, `func refreshNow(force: Bool = false)`).

- [ ] **Step 1: Write failing tests in `Tests/BatteryCoreTests/PollerTests.swift`** with a mock `PeripheralScanner` testing multi-device poll updates, unplug reconciliation via `attachedReceiverKeys`, non-forced debounce vs `force: true`, and `pause()`/`resume()`.
- [ ] **Step 2: Run `swift test --filter PollerTests` and verify FAIL.**
- [ ] **Step 3: Implement `HIDTransport.swift` and `PeripheralPoller.swift` (with `IOHIDManager` hot-plug attach/detach callbacks for all `registry.allMatchCriteria` receivers).**
- [ ] **Step 4: Run `swift test --filter PollerTests` and verify PASS, plus run a live `IOKitHIDScanner` smoke test verifying both Akko Air 01 and Xiaomi Mouse 4 Pro read live on this Mac.**
- [ ] **Step 5: Commit.**

---

### Task 4: Zero-Background Monochrome Template Menu Bar Renderer (`BatteryUI`)

**Files:**
- Modify: `Package.swift` (add `BatteryUI` library target depending on `BatteryCore`; add `BatteryUI` to `BatteryMonitor` and `BatteryCoreTests`)
- Create: `Sources/BatteryUI/MenuBarRenderer.swift`
- Test: `Tests/BatteryCoreTests/MenuBarRendererTests.swift`

**Interfaces:**
- Consumes from Task 1: `DeviceSnapshot`, `PeripheralKind`, `ConnectionState`, `MenuBarLayout`.
- Produces in `BatteryUI`:
  - `public struct MenuBarItemRenderKey: Equatable { public let id: String; public let kind: PeripheralKind; public let level: Int?; public let state: ConnectionState }`
  - `public struct MenuBarRenderKey: Equatable { public let items: [MenuBarItemRenderKey]; public let layout: MenuBarLayout }`
  - `public enum MenuBarRenderer`:
    - `public static func renderKey(devices: [DeviceSnapshot], layout: MenuBarLayout) -> MenuBarRenderKey`
    - `public static func renderImage(devices: [DeviceSnapshot], layout: MenuBarLayout) -> NSImage`

- [ ] **Step 1: Update `Package.swift` and write failing tests in `Tests/BatteryCoreTests/MenuBarRendererTests.swift`** verifying:
  - For 0, 1, 2, and 3 devices across all 3 `MenuBarLayout` cases: `image.isTemplate == true`, `image.size.height == 22`, non-empty ink pixels, and **strictly `alpha == 0` at all four corners & background** (100% transparent background!).
  - `renderKey` ignores `lastUpdated` timestamp changes and detects level/state/layout/device-list changes.
  - Asleep/disconnected items render dimmed (lower total alpha) and disconnected shows track ring + `"--"`.
- [ ] **Step 2: Run `swift test --filter MenuBarRendererTests` and verify FAIL.**
- [ ] **Step 3: Implement `Sources/BatteryUI/MenuBarRenderer.swift`** using `NSImage(size:flipped:drawingHandler:)` with `isTemplate = true` and **zero background fill**:
  - Layout 1 (`.ringWithIconAndPercent`, default): horizontal list of 1..N blocks, each = 14pt ring + centered crisp vector keyboard/mouse/headset/gamepad glyph + `XX%` tabular digits.
  - Layout 2 (`.compactStacked`): pairs devices into 2-row compact columns (`K ○ 64%` / `M ○ 88%`, or single centered row if 1 device).
  - Layout 3 (`.letterAndRingDigits`): horizontal `K`/`M` + 16pt ring with centered digits inside.
  - 0 visible devices: single quiet 14pt dashed/dimmed battery ring placeholder (`--`) so the user can always click to open the popover & Settings.
- [ ] **Step 4: Run `swift test --filter MenuBarRendererTests` and verify PASS.**
- [ ] **Step 5: Commit.**

---

### Task 5: Stats-Style Frosted-Glass Popover, Multi-Device Control Page & macOS Integrations (`BatteryUI` + `BatteryMonitor`)

**Files:**
- Create: `Sources/BatteryUI/AppRuntimeGuards.swift`
- Create: `Sources/BatteryUI/CircularGaugeView.swift`
- Create: `Sources/BatteryUI/BatterySparklineView.swift`
- Create: `Sources/BatteryUI/PopoverContentViewController.swift`
- Create: `Sources/BatteryUI/FloatingPanelController.swift`
- Create: `Sources/BatteryMonitor/SystemIntegrations.swift`
- Create: `Sources/BatteryMonitor/AppDelegate.swift`
- Modify: `Sources/BatteryMonitor/main.swift`
- Test: `Tests/BatteryCoreTests/PopoverAndIntegrationsTests.swift`

**Interfaces:**
- Consumes from Tasks 1–4: `BatteryStore`, `PeripheralPoller`, `LowBatteryAlert`, `MenuBarRenderer`, `MenuBarLayout`, `DeviceSnapshot`.
- Produces in `BatteryUI`:
  - `public enum AppRuntimeGuards` (`canUseUserNotifications(bundleURL:)`, `shouldTerminateAsDuplicate(bundleIdentifier:matchingProcessCount:)`)
  - `public final class CircularGaugeView: NSView`
  - `public final class BatterySparklineView: NSView`
  - `public final class PopoverContentViewController: NSViewController` (main Dashboard + in-place `⚙` Settings/Control view with **multi-device management**: per-device menu bar visibility toggle + forget/remove disconnected device + 3-layout selector + Launch at Login + 20%/10%/5% Low-Battery Alerts + Quit)
  - `public final class FloatingPanelController` (borderless `.nonactivatingPanel` `NSPanel` with `NSVisualEffectView(.popover)`, screen-edge clamping, click-outside & `Esc` dismiss with zero active monitors when closed)
- Produces in `BatteryMonitor`:
  - `SystemIntegrations` (`UNUserNotificationCenterDelegate` returning `[.banner, .sound]`, `SMAppService.mainApp`, `NSWorkspace` + `DistributedNotificationCenter` sleep/lock/wake observers, single-instance guard)
  - `AppDelegate` & `main.swift`.

- [ ] **Step 1: Write failing tests in `Tests/BatteryCoreTests/PopoverAndIntegrationsTests.swift`** covering:
  - Main dashboard contains device names, percentages, VID:PID, and **strictly NO** `"60s"`, `"60秒"`, `"每 60"`, `"轮询"` copy.
  - Multi-device control page lists all known devices, toggles `showInMenuBar`, and allows removing a disconnected device.
  - `AppRuntimeGuards.canUseUserNotifications` and `shouldTerminateAsDuplicate`.
- [ ] **Step 2: Run `swift test --filter PopoverAndIntegrationsTests` and verify FAIL.**
- [ ] **Step 3: Implement `AppRuntimeGuards.swift`, `CircularGaugeView.swift`, `BatterySparklineView.swift`, `PopoverContentViewController.swift`, `FloatingPanelController.swift`, `SystemIntegrations.swift`, `AppDelegate.swift`, and `main.swift`.**
- [ ] **Step 4: Run `swift test && swift build` and verify ALL tests pass and binary builds cleanly.**
- [ ] **Step 5: Commit.**

---

### Task 6: Icon Generator, `.app` & `.dmg` Packaging, GitHub Docs (`README.md` + `LICENSE`) & Live Verification

**Files:**
- Create: `LICENSE` (MIT)
- Create: `README.md` (clean open-source README: features, supported 2.4G devices, installation, how to contribute a new `HIDBatteryDriver`)
- Create: `scripts/generate-icon.swift`
- Create: `scripts/build-dmg.sh`

**Interfaces:**
- Produces:
  - `build/BatteryMonitor.app` (bundle ID `io.github.batterymonitor.app`, `LSUIElement = true`, `AppIcon.icns`, ad-hoc signed)
  - `dist/BatteryMonitor-1.0.0-arm64.dmg` (`BatteryMonitor.app` + `/Applications` symlink)

- [ ] **Step 1: Create `LICENSE`, `README.md`, `scripts/generate-icon.swift`, and `scripts/build-dmg.sh`.**
- [ ] **Step 2: Run `bash scripts/build-dmg.sh` and verify exit 0, `codesign --verify --deep --strict build/BatteryMonitor.app`, and clean `hdiutil attach` / `detach` of `dist/BatteryMonitor-1.0.0-arm64.dmg`.**
- [ ] **Step 3: Live hardware & resource verification** — launch `build/BatteryMonitor.app`, confirm live battery detection for Akko Air 01 and Xiaomi Mouse 4 Pro, measure `ps` / `footprint` memory (< 50 MB target / < 100 MB cap), idle CPU (~0.0%), linked frameworks (`otool -L` confirming zero Metal/WebKit/GPU frameworks), then terminate cleanly.
- [ ] **Step 4: Commit packaging scripts and open-source docs.**
