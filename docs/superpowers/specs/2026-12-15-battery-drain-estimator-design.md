# BatteryMonitor O(1) Dynamic Drain Rate & Remaining Runtime Estimator

**Date:** 2026-12-15  
**Target Version:** v1.2.0  
**Target Platform:** macOS 13.0+ (`arm64`)

---

## 1. Goals & Constraints

- **Zero Extra Polling:** Piggybacks 100% on existing `BatteryStore` sync passes (`applyPollResults` / `applyDeviceUpdates`). No extra timers, no extra threads, no extra HID queries.
- **Strict $O(1)$ Time & $O(1)$ Space per Device:**
  - Every online sync runs constant-time scalar floating-point arithmetic (~5–10 CPU ops, zero heap allocations, zero array scans, zero `exp()`/`pow()`).
  - Fixed per-device state (`BatteryDrainState` struct, ~72 bytes).
- **Batched Estimate Refresh & Zero Churn:** Recomputes cached remaining runtime immediately on an actual percentage drop (`level < anchorLevel`) or once every **≥ 3 online syncs AND ≥ 5 minutes** (`estimateSyncStride = 3`, `minBatchedRefreshInterval = 300s`). Combined with $O(1)$ `hasMeaningfulSnapshotChange` (ignoring timestamp-only ticks on 30s Rongyuan dongle polls), steady unchanged polls incur zero JSON encoding, zero `UserDefaults` disk writes, and zero main-thread UI churn.
- **First-Drop Quantization Bias Guard:** Cold-start partial drops occurring in `< 3 min` (`minPartialFirstDropSeconds = 180s`) are ignored to avoid artificial spikes when launching near an integer percentage boundary; the crossing establishes an exact integer edge (`anchorIsExactEdge = true`), and the first full unbiased interval locks on quickly (`exactEdgeCorrectionAlpha = 0.70`).
- **Dynamic Load Adaptation (e.g., Keyboard RGB Backlight ON / OFF):**
  - **Sudden increase in drain (Backlight ON):** Adaptive dual-sensitivity EWMA switches from smooth `alpha = 0.30` to fast `alpha = 0.55` whenever instantaneous drop rate deviates by `≥ 1.6×` (or `≤ 0.6×`), converging within 1–2 drops.
  - **Sudden decrease in drain (Backlight OFF):** If an online interval without dropping exceeds `1.5×` the expected seconds-per-percent (`3600 / ema`), relaxes `ema` smoothly toward the mathematical upper bound `3600 / accumulatedActiveSeconds` on the batched sync pass.
- **Strict Sleep Isolation:**
  - When a peripheral enters `.asleep` (or `.disconnected` / wired charging), active-time accumulation stops immediately (`lastActiveTimestamp = nil`) and `cachedRemainingSeconds` stays **frozen** (no countdown, no recalculation while asleep).
  - When macOS enters sleep or screen lock (`onSleep`), `BatteryStore.pauseActiveTracking()` freezes all devices; any inter-poll gap `> 15 min` (`900s`) is also rejected as a session break so overnight Mac sleep never corrupts drain rates.
- **Hardware Noise & Lifecycle Handling:**
  - Dry-cell `+1%..+4%` voltage bounce: ignored without shifting `anchorLevel` or polluting `ema`.
  - Dry-cell battery replacement (`≥ +15%` jump): resets anchor, active accumulator, and learned `ema`.
  - Rechargeable USB charge completion (`≥ +5%` rise): resets discharge anchor & accumulator while preserving learned `ema` as a warm prior for the freshly charged battery.
- **Bounded Data & Automatic Stale Record Maintenance:**
  - **History sparkline buffer:** capped at `≤ 48` samples AND automatically pruned by **24-hour TTL** (`86_400s`) on append and cold launch (amortized $O(1)$). Persisted cleanly across restarts via backward-compatible `UserDefaults`.
  - **Drain estimator state:** automatically expired after **7 days** (`604_800s`) without online activity so stale historical rates never persist indefinitely.
  - **Zero background disk/console logs:** no file logs created; memory strictly bounded.

---

## 2. UI Presentation (Native Apple / Stats Style)

- Displayed directly inside each `DeviceCard` beneath the status subtitle (`2.4G · 在线` / `2.4G · 休眠`), using `9.5pt` monospaced digits in `.tertiaryLabelColor`:
  - **Online with learned rate:** e.g. `约 14小时 · 4.5%/时` (or `约 36天 · 2.4%/天` for ultra-low-drain `< 0.2%/时` mice), with full tooltip `预计可用 约 14小时 · 耗电约 4.5%/时（仅统计活跃时段）`.
  - **Online collecting first drop:** `统计耗电中`.
  - **Asleep with frozen estimate:** `约 14小时` (frozen value, no active burn rate, tooltip notes `设备休眠中，已暂停计算`).
  - **Charging or disconnected:** hidden cleanly.
