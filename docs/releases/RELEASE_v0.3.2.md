# OpenRing `v0.3.2` (`0.3.2`) Release Notes

> [!NOTE]
> Superseded by **[`v0.3.3`](RELEASE_v0.3.3.md)** (`0.3.3`, build `8`), which adds UI polish across Readiness & Sleep (score gauge/tier padding, interactive 7d/14d/30d trend chart window scaling, explicit percentages for all 4 sleep stages, and the shared `Raw Sensors` vs. `Ring Burst` overnight data-source pill). The historical `v0.3.2` release notes are preserved below.

**Release Version:** `v0.3.2` (`0.3.2`, build `7`)  
**Release Tag:** [`v0.3.2`](https://github.com/AMathur20/OpenRing/releases/tag/v0.3.2)  
**Builds On:** [`v0.3.1.1`](RELEASE_v0.3.1.1.md) (`88c3a95`), [`v0.3.1`](RELEASE_v0.3.1.md) (`36ab9d4`), [`v0.3`](RELEASE_v0.3.md) (`689b76c`), [`v0.2-testable`](RELEASE_v0.2.md) (`e3f3a7a`), & [`v0.1-testable`](RELEASE_v0.1.md) (`c3b9226`)  
**Target Platforms:** iOS 17.0+ (iPhone & iPad), macOS 14.0+  
**Toolchain:** Swift 6 (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`; verified with 0 errors / 0 warnings on **both** Apple CLT Swift `6.1.2` / Xcode 16 and Xcode 27.3 / Swift `6.4.4`)  
**License:** GNU General Public License v3.0 (with Apple App Store & Google Play Exception)  
**Hardware Validated:** Physical Oura Ring Gen 3 (`oura_A038F8A7331B`, firmware `2.10.4` / API `1.18.0` / bootloader `1.0.1` / BT stack `5.0.12` — Night 1 & Night 2 captures) + macOS `OuraRingMock` Virtual Ring  

---

## Executive Summary

**OpenRing `v0.3.2` (`0.3.2`, build `7`)** ships the **`DEC-024`** scoring calibration across the entire DSP, storage, AI prompt, and SwiftUI presentation stack following Night 2 physical Gen 3 (`fw 2.10.4`) validation (`2026-12-20`: 181-page incremental sync, `11,555` new events, `51,199` total archived raw packets, battery `71%`, zero BLE errors — confirming immediate morning heuristic scoring `readiness=82, sleep=84` while Gen 3's post-wake `0x5A`/`0x76`/`0x58` summary burst arrives ~3–4 hours after waking). OpenRing now computes a **7-contributor Sleep Score**, a **3-pillar multi-window Readiness Score** (including the **6-Hour Recovery Index** hammock rule, `±2.5 bpm` RHR deadband, two-sided `±0.50 °C` temperature symmetry, and dual-window 14d vs. 60d slow EMA baselines), decodes Gen 3 **`0x58` (`sleep_summary_4`)**, surfaces clean contributor breakdowns and `85/70/60` qualitative score tiers across Readiness and Sleep views, and automatically recomputes existing stored nights losslessly on launch (`org.openring.rawReprocessVersion = 3`) while preserving AI syntheses.

> [!NOTE]
> **Scope Transparency (`v0.3.2` vs. Upcoming Milestones — see [`ROADMAP.md`](../ROADMAP.md)):**
> - **Edge AI:** Continues running the offline simulated backend (`MockInferenceBackend`, tag `simulated-mock-v0.1`), explicitly labeled in the UI as `"Simulated AI (Mock Backend — On-Device llama.cpp Deferred)"`. No `.gguf` download is required to build or deploy in Xcode. Real on-device `llama.cpp` + Metal GPU inference with an opt-in, RAM-recommended in-app `.gguf` downloader is **next up in `v0.4` (Phase 6B)**.
> - **`v1.0` Hardening & Future Milestones:** Background `willRestoreState` BLE sync, native Apple `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` encryption, and `Assets.xcassets`/`AppIcon` follow in **`v1.0`**, with **Daily Steps Counter** in **`v2.0`** and opt-in **Write to Apple Health (HealthKit)** in **`v3.0`**.

---

## What's New Since `v0.3.1.1` (`88c3a95`)

### 1. `DEC-024` Scoring Engine & `0x58` Decoder (`OpenRingCore`)
* **Qualitative `ScoreTier` (`85/70/60`):** Added `ScoreTier` (`.optimal` `85–100`, `.good` `70–84`, `.fair` `60–69`, `.payAttention` `0–59`) with standardized labels (`"Optimal"`, `"Good"`, `"Fair"`, `"Pay Attention"`).
* **7-Contributor Sleep Score (`SleepContributors`, `SignalProcessor.computeSleepContributors`):**
  * **Total Sleep (`w=0.30`):** `100` for `7–9 h` (`420–540 min`), linear ramp below `7 h`, gentle taper above `10 h`.
  * **Efficiency (`w=0.15`):** `100` at `≥ 85%`, linear below.
  * **Deep Sleep (`w=0.15`):** `60%` proportion (`13–23%` target) + `40%` duration floor (`60 min`), replacing flat `90 min`.
  * **REM Sleep (`w=0.15`):** `20–25%` of total sleep, replacing flat `90 min`.
  * **Latency (`w=0.08`, New):** U-curve — `100` for `10–20 min`, penalizes **both** `< 10 min` (`60` at `0m` → `100` at `10m`) **and** `> 20 min` (`100` → `0` at `≥ 90m`), computed from `0x76`/`0x5A` stages (`85` neutral if unavailable).
  * **Timing (`w=0.07`, New):** Optimal local sleep midpoint `12:00 AM – 3:00 AM` (`-15 pts/hr` circular distance outside `[0, 3]`, `85` neutral if unavailable).
  * **Restfulness (`w=0.10`, New):** Penalizes nocturnal wake transitions (`0x5A` sleep→awake per hour above `0.5/hr`) and high-motion bursts (`0x72`/`0x6A`).
* **3-Pillar Multi-Window Readiness Score (`ReadinessContributors`, `SignalProcessor.computeReadinessContributors`):**
  * **Recovery Pillar (`45%`):**
    * **HRV Balance (`40%`):** `60%` acute `hrvNight` vs. 14-day EMA + `40%` trend `hrvBaseline14d` vs. 60-day slow EMA (`updateEMA60d`, `alpha = 2/61`).
    * **Resting HR (`35%`):** **`±2.5 bpm` deadband** (zero penalty for normal `1–2 bpm` jitter), `-12 pts/bpm` above `+2.5 bpm`, and `-5 pts/bpm` outlier guard below `-10.0 bpm`.
    * **Recovery Index (`25%`, "6-Hour Rule"):** Computed via `computeRecoveryIndexHours` from timestamped nocturnal `0x5D` HR inside `[sleepStartMs, sleepEndMs]` — `100` when `≥ 6.0 h` of sleep remains after minimum HR, decaying linearly down to `40` at `≤ 0.5 h` (`85` neutral if unavailable).
  * **Sleep Pillar (`35%`):** `65%` previous night's Sleep Score + `35%` **Sleep Balance** (`sleepDurationBaseline14d` vs. `max(sleepDurationBaseline60d, 420 min)`).
  * **Body Balance Pillar (`20%`):** **Two-sided** nocturnal skin temperature (`|ΔT| <= 0.50 °C` → `100`, `-10 pts` per `0.10 °C` beyond `±0.50 °C` in **either** direction) blended with optional nocturnal respiratory rate deviation (`|Δ| <= 1.0 brpm` → `100`).
* **Gen 3 `0x58` (`sleep_summary_4`) Decoder (`EventPayloads.swift`, `RingEvent.swift`):** Added `SleepSummaryContributors(rawScores: [UInt8])` decoding the 7-byte `0–100` hardware contributor vector (verified against real capture `49 60 63 4c 56 47 47` → `[73, 96, 99, 76, 86, 71, 71]`) and promoted `0x58` to **Recognized** in `RawTagSummary`. Legacy `computeSleepScore` / `computeReadinessScore` helpers remain intact for backwards compatibility.

### 2. Lossless `v4` SQLite Migration, `DailyEvaluationEngine` & `PromptBuilder` (`OpenRingStorage`, `OpenRingAI`)
* **Idempotent `v4_dec024_scoring_v2` Migration (`DatabaseService.swift`):** Adds 7 nullable columns to `daily_evaluations` guarded per-column by `PRAGMA table_info(daily_evaluations)` (`rhr_baseline_60d`, `hrv_baseline_60d`, `sleep_duration_baseline_14d`, `sleep_duration_baseline_60d`, `recovery_index_hours`, `sleep_contributors_json`, `readiness_contributors_json`) so upgrading existing `v3` iPhone databases is 100% lossless.
* **Dual-Window Evaluation Engine (`DailyEvaluationEngine.swift`):** Wires `evaluateSleepSession` and chronological `recomputeEvaluations(from:)` to `DEC-024` contributors and 14d/60d EMAs while preserving missing-biometric carry-forward protection and per-day AI syntheses.
* **AI Synthesis Preservation & Prompt Enrichment (`OpenRingAI`):** `LLMInferenceService.synthesizeDailyRecovery` preserves all 7 `v4` columns when committing AI markdown back to SQLite; `PromptBuilder` enriches the biometric table with `Recovery Index`, `Sleep Latency Score`, and `Sleep Restfulness Score` when present.
* **Lossless `v3` Launch Auto-Recompute (`OpenRingApp.swift`):** Bumps `org.openring.rawReprocessVersion` from `2` → **`3`** so Night 1 & Night 2 (and any prior stored history) recalculate cleanly on next launch while preserving existing AI syntheses.

### 3. Readiness & Sleep Contributors UI & Tier Alignment (`OpenRingUI`)
* **Readiness & Sleep Contributor Cards (`ReadinessDashboardView.swift`, `SleepArchitectureView.swift`):**
  * Aligned score gauge subtitles and tier badges to `ScoreTier(score:)` (`Optimal` / `Good` / `Fair` / `Pay Attention`) and aligned `DashboardViewModel.tempStatus` to two-sided `±0.50 °C` warning symmetry.
  * Added crisp single-line **`Readiness Contributors`** (`HRV Balance`, `Resting HR`, `Recovery Index` with `Xh Ym` remaining-sleep detail, `Previous Night`, `Sleep Balance`, `Body Temp`, plus optional `Respiratory Rate`) and **`Sleep Contributors`** (`Total Sleep`, `Efficiency`, `Deep Sleep`, `REM Sleep`, `Latency`, `Timing`, `Restfulness`) cards with `0–100` monospaced scores, tier pills, progress bars, and VoiceOver labels — leaving the Readiness 2×2 top metric grid completely untouched.
* **Settings & Version Metadata (`Theme.swift`, `SettingsView.swift`, `Info.plist`):** Updated `OpenRingVersion` to **`0.3.2` / `v0.3.2`** (build `7`) and updated the in-app **Roadmap** Current Release card.

---

## Automated Test Suite Verification

Verified with **0 errors and 0 compiler warnings** on **both** **Apple CLT / Swift `6.1.2` (Xcode 16)** and **Xcode 27.3 / Swift `6.4.4`** (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`):

### 1. SwiftPM Swift Testing Targets (`141 tests in 9 suites — 0 failed`)
| Test Target | Suites | Tests | Delta vs `v0.3.1.1` | Coverage Highlights |
| :--- | :---: | :---: | :---: | :--- |
| `OpenRingCoreTests` | 5 | **64** | +5 | `ScoreTier` `85/70/60`, `updateEMA60d`, all 7 `SleepContributors` curves (Latency U-curve, Timing midpoint, Deep/REM %, Restfulness), `ReadinessContributors` (6-Hour Rule, RHR `±2.5 bpm` deadband & `-10 bpm` guard, two-sided `±0.50 °C` temp), `0x58` real capture (`[73, 96, 99, 76, 86, 71, 71]`), plus all `v0.1`–`v0.3.1.1` BLE/decoder/DSP tests |
| `OpenRingMockTests` | 1 | **10** | — | Deterministic clock-anchored 190-event stream, MTU chunking, odd response tags, multi-page `bytesLeft` sync |
| `OpenRingStorageTests` | 1 | **36** | +3 | `v3` → `v4` SQLite migration & contributor JSON persistence, Recovery Index hammock vs. downward-slope scoring, 14d vs. 60d EMA cascade & missing-vitals protection, `0x58` recognized metadata, `0x5A`+`0x76` assembly, `0x80` filter, 30-day `<10 ms` benchmark |
| `OpenRingAITests` | 1 | **11** | +1 | `DEC-024` prompt enrichment (`Recovery Index`, latency/restfulness) & `v4` column preservation when committing AI markdown, foreground Jetsam gate, `isBusy` recovery |
| `OpenRingUITests` | 1 | **20** | +1 | `OpenRingVersion` (`0.3.2`/`v0.3.2`), `ScoreTier` & `SleepContributors`/`ReadinessContributors` ViewModel hydration in `DashboardViewModel` & `SleepViewModel`, `.txt` export, `°F`/`°C`, file-based exports |
| **Total** | **9** | **141** | **+10** | **141 Passed, 0 Failed** |

### 2. Standalone Consolidated `TestRunner` (`58 Passed, 0 Failed`)
* All **58** consolidated tests pass (updated for `DEC-024` contributors & `ScoreTier` assertions) with **0 errors, 0 warnings**; 30-day SQLite range query benchmark (8,640 samples) completes in **`< 1.0 ms`** (target `< 10.0 ms`).

---

## Upcoming Milestones ([`ROADMAP.md`](../ROADMAP.md))

* **`v0.4` — On-Device Edge AI (Phase 6B — Next Up):** Real `llama.cpp` + Apple Metal GPU inference with an explicit, user-triggered, SHA-256-verified in-app `.gguf` downloader recommending Standard (`~2.02 GB` Llama-3.2-3B) vs. Compact (`~0.80 GB` Llama-3.2-1B) by device RAM (`DEC-021`).
* **`v1.0` — Production Sideload Release (Phase 8):** Background `willRestoreState` BLE sync (`<30 s`, `30–60 MB` RAM), native Apple `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` encryption at rest, `Assets.xcassets` + 1024×1024 `AppIcon`, and biometric zero-egress audit.
* **`v2.0` — Future:** Opt-in similar-size model updater, custom `.gguf` model swapping via Files, **Daily Steps Counter**, 5th Workout Tracking tab, iPad/macOS adaptive layouts, and Android client.
* **`v3.0` — Apple Health Integration:** Opt-in **Write to Apple Health (HealthKit)** — local on-device write of sleep stages, RHR, HRV, skin temperature, and steps with zero cloud egress.
