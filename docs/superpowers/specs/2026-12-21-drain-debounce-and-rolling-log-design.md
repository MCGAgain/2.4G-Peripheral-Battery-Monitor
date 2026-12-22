# Drain Estimator Debounce & 3-Day Rolling Diagnostic Log

**Date:** 2026-12-21  
**Scope:** `BatteryCore` only (zero UI / layout changes)

---

## 1. Intent & Why

Real-world telemetry on `Akko Air 01` showed a `+3%` wireless level jump (`53% -> 56%`) that stayed at `56%` for 5+ hours, causing Plan B (`pendingChargeMinRise = 3`, 10 min active confirmation) to misclassify a voltage dip/rebound as wireless charging and wipe both continuous and daily drain models back to `"统计耗电中"`.

Two root causes were identified:
1. **Unconditional drop anchor shift:** Any reading below `anchorLevel` immediately pulled `anchorLevel` down (even for implausible or multi-percent voltage sags), setting up a trap when voltage rebounded to the true level.
2. **Overly sensitive wireless charge threshold:** `pendingChargeMinRise = 3` falsely fires on lithium voltage rebounds (`+3%..+5%`), whereas Mac USB wired charging is already detected directly via `RongyuanWiredDriver`.
3. **No multi-day diagnostic trail:** `UserDefaults` history only holds 48 points (~4–5h active), making it hard to inspect earlier dip/rebound sequences after the fact.

---

## 2. Goals & Constraints

- **No UI or layout changes** — all modifications stay in `BatteryCore` and `BatteryCoreTests` (plus wiring logger in `BatteryStore` / `AppDelegate` if needed).
- **Strict $O(1)$ time & space** in `BatteryDrainState`, zero extra HID polling, zero disk churn on unchanged 30s polls.
- **Preserve existing behavior for genuine charging:**
  - USB wired charging via `RongyuanWiredDriver` continues to reset drain models on unplug when `level > baseLevel`.
  - Large wireless jumps (battery swap or off-Mac wall charge) still reset drain models.

---

## 3. Approaches Considered

1. **Threshold-only bump (`pendingChargeMinRise` 3 → 10):** Simple, avoids `+3%..+9%` bounce resets, but leaves dip-and-rebound (`56% -> 53% -> 56%`) able to pull `anchorLevel` down to `53%` and distort the next drop rate.
2. **Bidirectional debounce + higher wireless threshold (Recommended):**
   - Add an $O(1)$ `pendingDrop` confirmation guard for suspicious drops (`delta >= 2%`, `< 120s/%`, or `> 25%/h`): hold `anchorLevel` unchanged until the lower reading persists for **5 minutes of active usage** (`300s`). If voltage rebounds before confirmation, discard the dip with zero distortion. Normal `-1%` drops (`>= 120s`) commit immediately as before.
   - Raise `pendingChargeMinRise` from `+3%` to **`+10%`** (with existing 10-minute active confirmation), keeping `immediateChargeMinRise = +15%`. Since Mac USB charging is detected by `RongyuanWiredDriver`, `+1%..+9%` wireless rises are treated as voltage rebounds and never wipe learned models.
3. **Always keep warm-prior EMA on charge:** Avoids `"统计耗电中"` after charging, but conflicts with the preference to keep real post-charge model reset separate from noise immunity.

**Selected:** Approach 2 + dedicated 3-day rolling diagnostic logger.

---

## 4. Detailed Design

### 4.1 `BatteryDrainState` Debounce (`Sources/BatteryCore/BatteryDrainEstimator.swift`)
- New persisted $O(1)$ fields (backward-compatible `decodeIfPresent` defaults):
  - `pendingDropLevel: Int?`
  - `pendingDropActiveSeconds: Double`
- New constants:
  - `pendingDropConfirmActiveSeconds: TimeInterval = 300.0` (5 min active)
  - `pendingChargeMinRise: Int = 10` (raised from `3`)
- Drop handling (`level < anchor`):
  - **Normal `-1%` drop** (`delta == 1`, `accumulatedActiveSeconds >= 120s`, `rawRate <= 25%/h`): commit immediately (unchanged UX & tests).
  - **Suspicious drop** (`delta >= 2`, or `accumulatedActiveSeconds < delta * 120s`, or `rawRate > 25%/h`):
    - Do **not** shift `anchorLevel` yet; record/update `pendingDropLevel = min(existing, level)` and accumulate `pendingDropActiveSeconds += validDt`.
    - Once `pendingDropActiveSeconds >= 300s`: commit the drop (`anchorLevel = level`, incorporate rate if plausible, reset `accumulatedActiveSeconds = 0`, clear pending drop).
    - If a later reading returns to `>= anchor` before confirmation: clear `pendingDropLevel` / `pendingDropActiveSeconds` as a transient voltage dip, keeping `anchorLevel` and `accumulatedActiveSeconds` intact.
- Diagnostic event callback / return value:
  - `recordOnline(...)` optionally emits a lightweight `BatteryDrainEvent` (or returns structured transition info) so `BatteryStore` can log exact estimator decisions without coupling `BatteryDrainState` to file I/O.

### 4.2 3-Day Rolling Diagnostic Logger (`Sources/BatteryCore/BatteryDiagnosticLogger.swift`)
- **Directory:** `~/Library/Logs/BatteryMonitor/` (configurable in `init` for unit tests using temp dirs).
- **File naming:** `battery-YYYY-MM-DD.jsonl` (local calendar date).
- **Retention:** Keep 3 calendar days (today + 2 previous days); prune older `battery-*.jsonl` files on initialization and when crossing into a new local day.
- **Event-driven (zero steady-poll spam):** Only append a JSONL line on:
  - Level changes (`level_changed`)
  - Connection/charging state transitions (`state_changed`, `wired_charge_start`, `wired_charge_end`)
  - Drain estimator transitions (`drop_accepted`, `drop_pending`, `drop_rebounded`, `drop_confirmed`, `drop_rejected`, `charge_pending`, `charge_cancelled`, `charge_confirmed_reset`, `wired_charge_reset`, `daily_rollover`, `stale_pruned`)
- **Thread-safe & fault-tolerant:** Serialized on a dedicated `.utility` queue (or lock); any I/O failure is silently ignored so logging can never block or crash battery polling.
