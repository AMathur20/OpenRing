# OpenRing `v0.7` (`0.7.0`) Release Notes

**Release Version:** `v0.7` (`0.7.0`, build `13`) *(Ready for Hardware Testing — Uncommitted / Pre-Tag)*  
**Target Tag:** [`v0.7`](https://github.com/AMathur20/OpenRing/releases/tag/v0.7)  
**Builds On:** [`v0.6`](RELEASE_v0.6.md) (`ebcab70`), [`v0.5.5`](RELEASE_v0.5.5.md) (`6928b88`), [`v0.5`](RELEASE_v0.5.md) (`2156f87`), [`v0.4`](RELEASE_v0.4.md) (`9edc38d`), [`v0.3.3`](RELEASE_v0.3.3.md) (`1eaf8f8`), [`v0.3.2`](RELEASE_v0.3.2.md) (`8e1ca28`), [`v0.3.1.1`](RELEASE_v0.3.1.1.md) (`88c3a95`), [`v0.3.1`](RELEASE_v0.3.1.md) (`36ab9d4`), [`v0.3`](RELEASE_v0.3.md) (`689b76c`), [`v0.2-testable`](RELEASE_v0.2.md) (`e3f3a7a`), & [`v0.1-testable`](RELEASE_v0.1.md) (`c3b9226`)  
**Target Platforms:** iOS 17.0+ (`ios-arm64`), macOS 14.0+ (`macos-arm64_x86_64`)  
**Toolchain:** Swift 6 (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`; Swift `6.1.2` / Xcode 16 and Xcode 27.3 / Swift `6.4.4`)  
**License:** GNU General Public License v3.0 (with Apple App Store & Google Play Exception)  
**Hardware Validated:** Physical Oura Ring Gen 3 (`fw 2.10.4` 6-day wear `2026-12-18`–`2026-12-23` calibrated against iPhone Fitness: `7,230` vs. `6,937` steps on Dec 23) + macOS `OuraRingMock` Virtual Ring  

---

## Executive Summary

**OpenRing `v0.7` (`0.7.0`, build `13`, `DEC-029`)** delivers the **Daily Steps Counter** pulled forward ahead of `v1.0` (`DEC-022`, `DEC-027`). It decodes real Oura Ring Gen 3 `fw 2.10.4` `0x50` (`activity_info` active-pair + quiet MET format, calibrated against 6 days of physical wear and iPhone Fitness ground truth: `7,230` steps / `3.42 mi` / `290` active min / `434 kcal` vs. `6,937` iPhone Fitness steps on `2026-12-23`), `0x47` (`motion_event` conservative fallback), and `0x6B` (`motion_period`) telemetry into a new idempotent SQLite WAL `v7_activity_steps` table (`activity_intervals`) with day-level `activity_0x50` precedence and `rawReprocessVersion = 8` automatic purge-and-rebuild backfill, surfaces a Readiness **`DailyStepsCard`** with 24-hour distribution and a clipped multi-day steps trend, adds a configurable **Daily Step Goal** under Settings, and supports file-based **Activity & Steps** CSV/JSON export — all while preserving zero Readiness step penalties (`DEC-024`) and OpenRing's biometric air-gap.

> [!NOTE]
> **Scope Transparency (`v0.7` vs. Upcoming Milestones — see [`ROADMAP.md`](../ROADMAP.md)):**
> - **Zero Phantom Desk Steps & Zero Readiness Penalty (`DEC-024` / `DEC-029`):** Step and active-calorie estimation gates strictly at `>= 1.5 MET`, and Readiness scoring remains untouched so rest days are never arbitrarily penalized.
> - **Biometric Air-Gap Preserved (`DEC-006` / `DEC-021` / `DEC-025`):** No `.gguf` model is bundled or required to build/run in Xcode. Sole network capability remains the explicit user-triggered SHA-256 Qwen3 download; all step/activity metrics stay 100% local on-device.
> - **Next Up (`DEC-027` / `DEC-028`):** **`v0.8`** (5th Tab — Workout Tracking via `0x22`) → **`v0.9`** (Remaining Gen 3 `.raw` Decoders, Overnight SpO2 & Daytime Stress) → **`v1.0`** (Production Sideload Release).

---

## What's New Since `v0.6` (`ebcab70`)

### 1. Calibrated `0x50` Active-Pair & `0x47`/`0x6B` Decoders + Activity DSP (`OpenRingCore`)
* **Typed Gen 3 Activity & Motion Decoders ([`EventPayloads.swift`](../../Sources/OpenRingCore/Decoders/EventPayloads.swift), [`RingEvent.swift`](../../Sources/OpenRingCore/Decoders/RingEvent.swift)):**
  * **`0x50` (`activity_info` → `ActivityInfoEvent` + `ActivitySample`):** Calibrated against real physical Gen 3 `fw 2.10.4` 6-day wear (`2026-12-23`: **`7,230` steps**, **`3.42 mi`**, **`290` active min**, **`434 kcal`** vs. `6,937` iPhone Fitness steps): bytes `>= 50` decode 2-byte active pairs `(steps: Int(b), met: min(18.0, decodeMetByte(next)))` (with clamped `2.0...5.0 MET` fallback on trailing boundary bytes), bytes `9...49` decode quiet 1-byte MET readings (`0` steps), and bytes `< 9` (`0x00`, `0x07`, `0x08` mode/non-wear headers) are skipped. Verified on real captured Dec 23 25B walk payload (`1,088` steps, `7.9` peak MET, `10` active pairs) and quiet 14B capture (`0` steps, `6` active min).
  * **`0x47` (`motion_event` → `MotionEvent`):** Slice-safe 4–6B 30-second motion decoder (`motionState`, `motionSeconds` `0–30s`, 3-axis `Int8`, optional `stepSignal`/`highActivityFlag`/`secondarySignal`) with tightened conservative fallback for `0x47`-only days (`motionSeconds >= 10` when `stepSignal == nil`, `1.0×` / `1.4×` high-activity scaling capped at `motionSeconds * (highActivityFlag ? 2 : 1)`).
  * **`0x6B` (`motion_period` → `MotionPeriod`):** Slice-safe 12-bit `periodCode` + unpacked 2-bit symbols decoder (preserving legacy `.motion(intensityValues:)` fallback for short payloads).
* **Deterministic Activity DSP ([`SignalProcessor.swift`](../../Sources/OpenRingCore/DSP/SignalProcessor.swift)):** Added `ActivityIntensityZone` (`.inactive < 1.5`, `.low 1.5..<3.0`, `.medium 3.0..<6.0`, `.high >= 6.0`), `decodeMetByte` (piecewise MET per [`Th0rgal/open_oura`](https://github.com/Th0rgal/open_oura) `docs/native-decoder.md`), `classifyActivityZone`, `estimateStepsFromMet` (`0` steps below `1.5 MET`, piecewise `0 -> 90 -> 135 -> 190` spm), `estimateDistanceMeters` (`0.762 m` default stride), and `estimateActiveCalories` (ACSM active kcal above `1.0 MET`, gated at `>= 1.5 MET`).

### 2. SQLite `v7_activity_steps` Storage, Day-Level Precedence & Launch Auto-Heal (`OpenRingStorage`, `OpenRingApp`)
* **`v7_activity_steps` Migration & Day-Level `activity_0x50` Precedence ([`DatabaseService.swift`](../../Sources/OpenRingStorage/DatabaseService.swift), [`Models.swift`](../../Sources/OpenRingStorage/Models.swift)):**
  * Promoted `0x50` (`activity_info`) to **Recognized** in `RawTagSummary`.
  * Added idempotent `activity_intervals` table + `idx_activity_ts`, `ActivityIntervalRecord`, `DailyActivitySummary` (24-bin local `hourlySteps`, `goalProgress`, intensity minutes, `usesActivityMetPackets`), `DatabaseStats.activityCount`, `RawReprocessSummary.activityIntervalsUpdated`, and `deleteAllActivityIntervals()`.
  * Enforced both per-minute `ON CONFLICT(timestampMs)` precedence and **day-level `activity_0x50` precedence** in `buildDailyActivitySummary`: on any day containing authoritative `activity_0x50` intervals, all daily totals and hourly bins compute strictly from `activity_0x50` (eliminating overnight sleep and daytime gap `motion_0x47` noise), while `0x47`-only days continue to use the tightened `motion_0x47` fallback.
* **1-Minute Binning & `rawReprocessVersion = 8` Launch Auto-Heal ([`SyncCoordinator.swift`](../../Sources/OpenRingStorage/SyncCoordinator.swift), [`OpenRingApp.swift`](../../Sources/OpenRingApp/OpenRingApp.swift)):**
  * Wired `SyncCoordinator` 1-minute binning (`alignToMinuteBin`) across `ActivityInfoEvent.samples`, 30-second coalescing for `0x47`, completion events on activity-only syncs, and full `deleteAllActivityIntervals()` purge + lossless rebuild inside `reprocessStoredRawPackets` (`0x47`, `0x50`, `0x6B`).
  * Bumped `org.openring.rawReprocessVersion` from `6` → **`8`** so existing local databases cleanly purge stale rows and self-heal historical Daily Steps from `raw_ingestion_log` on launch without altering Readiness scoring (`DailyEvaluationEngine` untouched).

### 3. Recovery AI Prompt Enriched with Daily Activity Load (`OpenRingAI`)
* **Contextual Activity Load in Coaching ([`PromptBuilder.swift`](../../Sources/OpenRingAI/Prompt/PromptBuilder.swift), [`LLMInferenceService.swift`](../../Sources/OpenRingAI/Service/LLMInferenceService.swift)):**
  * `LLMInferenceService.generateRecoverySynthesis(for:)` now fetches prior-day and current-day `DailyActivitySummary` records (honoring the user's configured Daily Step Goal and independent **Distance Units** `mi`/`km` preference) and passes them to `PromptBuilder`.
  * Injects compact **Yesterday's Steps & Distance** (`mi`/`km`), **Yesterday's Active Burn** (kcal + Med/High minutes), and — when non-trivial (`>= 500` steps or `>= 50` kcal) — **Today's Activity So Far** into the Biometric Status Table so Qwen3's *Actionable Recovery Protocol* accounts for recent training/movement load without imposing any Readiness step penalty (`DEC-024`).

### 4. Readiness `DailyStepsCard`, Clipped Multi-Day Steps Trend, Configurable Goal & Export (`OpenRingUI`, `OpenRingApp`)
* **Readiness `DailyStepsCard` ([`DailyStepsCard.swift`](../../Sources/OpenRingUI/Components/DailyStepsCard.swift), [`DashboardViewModel.swift`](../../Sources/OpenRingUI/ViewModels/DashboardViewModel.swift), [`ReadinessDashboardView.swift`](../../Sources/OpenRingUI/Views/ReadinessDashboardView.swift)):**
  * Displays monospaced step count, zero-`GeometryReader` `StepsProgressBarShape` goal progress bar, Distance formatted via independent `DistanceUnit` (`mi` vs. `km`), Active Minutes, Active Burn kcal, compact 24-hour `BarMark` distribution (`12A`/`6A`/`12P`/`6P`), honest `"Ring Activity"` (`0x50`) vs. `"Motion Est."` (`0x47`) badge, intensity footer (`Low · Med · High`), and full VoiceOver accessibility.
  * Visible on Readiness in both evaluated and daytime-only states, refreshing immediately when the user changes their Daily Step Goal or syncs new daytime packets.
* **Clipped Multi-Day Daily Steps Trend ([`TrendChartsView.swift`](../../Sources/OpenRingUI/Components/TrendChartsView.swift)):** Added a **Daily Steps** `BarMark` chart aligned to a `+1 day` X-domain (`barWindowDomain`) with `.chartPlotStyle { $0.clipped() }`, a dashed `RuleMark` daily step goal reference line, and compact trailing `k` Y-axis labels (`0`, `5k`, `10k`, `1.5k`) so the rightmost day bar never overflows onto Y-axis labels.
* **Configurable Daily Step Goal, Storage Stats & CSV/JSON Export ([`Theme.swift`](../../Sources/OpenRingUI/Theme/Theme.swift), [`SettingsView.swift`](../../Sources/OpenRingUI/Views/SettingsView.swift), [`SettingsViewModel.swift`](../../Sources/OpenRingUI/ViewModels/SettingsViewModel.swift), [`AdvancedSettingsView.swift`](../../Sources/OpenRingUI/Views/AdvancedSettingsView.swift), [`AboutOpenRingView.swift`](../../Sources/OpenRingUI/Views/AboutOpenRingView.swift)):**
  * Added independent `DistanceUnit` (`mi` / `km`, default `mi`) segmented toggle and `DailyStepGoalPreference` (`4,000`–`20,000`, default `8,000`) picker under **Settings → Preferences**.
  * Surfaced **Activity Intervals** count in **Settings → Advanced Options → Local Database (SQLite WAL)** and added file-based **Activity & Steps** CSV (`openring-activity.csv`) & JSON (`openring-activity.json`) export.
  * Bumped `OpenRingVersion` and [`Info.plist`](../../Sources/OpenRingApp/Info.plist) to **`0.7.0` / `v0.7`** (build `13`) and updated `AboutOpenRingView` roadmap (`v0.8` next up).

---

## Automated Test Suite Verification

Compiled across all 5 SwiftPM modules (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`) with **0 errors and 0 warnings**; final dual-toolchain `swift test` + `TestRunner` gate confirmed by `@tests-health` ahead of physical iPhone testing and tagging:

### 1. SwiftPM Swift Testing Targets (`191 tests in 9 suites`)
| Test Target | Suites | Tests | Delta vs `v0.6` | Coverage Highlights |
| :--- | :---: | :---: | :---: | :--- |
| `OpenRingCoreTests` | 5 | **77** | +4 | Real captured `0x50` active pairs (Dec 23 25B walk: `1,088` steps / `7.9` peak MET; quiet 14B: `0` steps / `6` active min; `0x07` header skip), tightened `0x47` 4B/5B/6B + short fallback, `0x6B` 12-bit + 2-bit symbols, `SignalProcessor` activity zones/steps/distance/ACSM calories, `v0.6` staging & stillness-gated vitals, BLE/crypto/DSP |
| `OpenRingMockTests` | 1 | **10** | — | Deterministic clock-anchored 190-event stream, MTU chunking, odd response tags, multi-page `bytesLeft` sync |
| `OpenRingStorageTests` | 1 | **47** | +3 | `testV7ActivityStepsMigrationStatsAndPrecedence`, day-level `activity_0x50` precedence over `motion_0x47` (zero 3 AM phantom steps), Dec 23 25B walk (`1,088` steps) & quiet 14B ingestion, `deleteAllActivityIntervals()` purge + lossless `reprocessStoredRawPackets()` rebuild, `v1`–`v7` migrations, 30-day `< 10 ms` benchmark |
| `OpenRingAITests` | 1 | **21** | +2 | `testPromptBuilderActivityLoadRowsAndUnits` (`mi`/`km`, non-trivial `>= 500`-step guard), `testLLMInferenceServiceInjectsPriorDayActivityIntoPrompt`, linked `llama.xcframework` `b13556`, memory-warning notice, `raw_sensors`/`ring_burst` synthesis metadata, `ProcessMemorySampler`, `PromptBuilder` `priorEvaluation`, Qwen3 `/no_think`, streaming SHA-256 |
| `OpenRingUITests` | 1 | **36** | +3 | `OpenRingVersion` (`0.7.0`/`v0.7`), `testDailyStepGoalPreferenceAndDistanceFormatting`, `testSettingsActivityStatsAndFileBasedExports`, `testDashboardDailyActivitySummaryTrendAndGoalRefresh`, `v0.6` date auto-advance & stale-coaching banner |
| **Total** | **9** | **191** | **+12** | **191 Swift Testing Cases** |

### 2. Standalone Consolidated `TestRunner` (`58 Tests`)
* Consolidated end-to-end Swift 6 runner (`58` assertions + 30-day SQLite WAL query benchmark `< 10.0 ms`).

---

## Upcoming Milestones ([`ROADMAP.md`](../ROADMAP.md))

* **`v0.8` — 5th Tab: Workout Tracking (Next Up):** Live HR zone streaming via `0x22` feature mode + local workout session history (ref. `Th0rgal/open_oura`).
* **`v0.9` — Remaining Gen 3 `.raw` Decoders, Overnight SpO2 & Daytime Stress:** Decode `0x4A`/`0x5C`/`0x6C`/`0x6D` & `CAP_CVA_PPG_SAMPLER`, surface `0x6F`/`0x70` overnight SpO2 & daytime stress.
* **`v1.0` — Production Sideload Release:** Full `willRestoreState` background BLE sync, native Apple `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` encryption at rest, `Assets.xcassets` + 1024×1024 `AppIcon`, and formal biometric zero-egress audit.
* **`v2.0` / `v3.0`:** Opt-in similar-size model updater, custom `.gguf` import, App Store / iPad / macOS / Android (`v2.0`); opt-in **Write to Apple Health (HealthKit)** & **Oura Ring Gen 4 / Gen 5 Support** (`v3.0`, ref. `Th0rgal/open_oura` & `adhikary97/RingScope`).
