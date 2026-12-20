# OpenRing `v0.3.3` (`0.3.3`) Release Notes

> [!NOTE]
> Superseded by **[`v0.4`](RELEASE_v0.4.md)** (`0.4.0`, build `9`), which ships Phase 6B real on-device Edge AI via official `ggml-org/llama.cpp` `b13556` + Metal GPU, curated Apache 2.0 Qwen3-1.7B (`~1.11 GB`) & Qwen3-4B (`~2.50 GB`) `/no_think` models with an explicit SHA-256-verified in-app downloader (`EdgeAIManagerView`), and automatic `MockInferenceBackend` fallback (`DEC-025`). The historical `v0.3.3` release notes are preserved below.

**Release Version:** `v0.3.3` (`0.3.3`, build `8`)  
**Release Tag:** [`v0.3.3`](https://github.com/AMathur20/OpenRing/releases/tag/v0.3.3)  
**Builds On:** [`v0.3.2`](RELEASE_v0.3.2.md) (`8e1ca28`), [`v0.3.1.1`](RELEASE_v0.3.1.1.md) (`88c3a95`), [`v0.3.1`](RELEASE_v0.3.1.md) (`36ab9d4`), [`v0.3`](RELEASE_v0.3.md) (`689b76c`), [`v0.2-testable`](RELEASE_v0.2.md) (`e3f3a7a`), & [`v0.1-testable`](RELEASE_v0.1.md) (`c3b9226`)  
**Target Platforms:** iOS 17.0+ (iPhone & iPad), macOS 14.0+  
**Toolchain:** Swift 6 (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`; verified with 0 errors / 0 warnings on **both** Apple CLT Swift `6.1.2` / Xcode 16 and Xcode 27.3 / Swift `6.4.4`)  
**License:** GNU General Public License v3.0 (with Apple App Store & Google Play Exception)  
**Hardware Validated:** Physical Oura Ring Gen 3 (`oura_A038F8A7331B`, firmware `2.10.4` / API `1.18.0` / bootloader `1.0.1` / BT stack `5.0.12`) + macOS `OuraRingMock` Virtual Ring  

---

## Executive Summary

**OpenRing `v0.3.3` (`0.3.3`, build `8`)** is a focused UI polish release built directly on `v0.3.2`'s `DEC-024` scoring calibration. It improves visual spacing beneath circular score gauges and tier pills on both Readiness and Sleep tabs, fixes the 7d / 14d / 30d trend chart window switcher so every chart visibly rescales even with 1–2 recorded nights, adds explicit percentages for all 4 sleep stages (`Deep`, `REM`, `Light`, `Awake`), and introduces a shared **`OvernightSourceBadge`** pill distinguishing preliminary **`Raw Sensors`** from finalized **`Ring Burst`** data on both Readiness and Sleep views.

> [!NOTE]
> **Scope Transparency (`v0.3.3` vs. Upcoming Milestones — see [`ROADMAP.md`](../ROADMAP.md)):**
> - **Edge AI:** Continues running the offline simulated backend (`MockInferenceBackend`, tag `simulated-mock-v0.1`), explicitly labeled in the UI as `"Simulated AI (Mock Backend — On-Device llama.cpp Deferred)"`. No `.gguf` download is required to build or deploy in Xcode. Real on-device `llama.cpp` + Metal GPU inference with an opt-in, RAM-recommended in-app `.gguf` downloader is **next up in `v0.4` (Phase 6B)**.
> - **`v1.0` Hardening & Future Milestones:** Background `willRestoreState` BLE sync, native Apple `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` encryption, and `Assets.xcassets`/`AppIcon` follow in **`v1.0`**, with **Daily Steps Counter** in **`v2.0`** and opt-in **Write to Apple Health (HealthKit)** in **`v3.0`**.

---

## What's New Since `v0.3.2` (`8e1ca28`)

### 1. Score Gauge & Tier Breathing Room (`ScoreGaugeView`, `ReadinessDashboardView`, `SleepArchitectureView`)
* Contained `ScoreGaugeView` circular stroke overhang inside `.padding(lineWidth / 2)` so the ring never crowds text labels below it.
* Added clean vertical spacing beneath score circles (`VStack(spacing: 14)` + `.padding(.bottom, 6)`) and below tier pills before the following cards on both Readiness and Sleep tabs.

### 2. Interactive 7d / 14d / 30d Trend Chart Window Scaling (`TrendChartsView`, `DashboardViewModel`)
* Added `TrendRange.windowTitle` (`"Last 7 days"` / `"Last 14 days"` / `"Last 30 days"`), `TrendRange.xAxisStrideDays` (`2` / `3` / `7`), and `TrendRange.dateDomain(endingAt:calendar:)` so every chart binds an explicit `.chartXScale(domain: windowDomain)` and matching X-axis stride.
* Filtered plotted points to the active window, rendered charts cleanly even with 1–2 nights recorded (`PointMark` + `LineMark` when `>= 2`), added dynamic `"Last X days · N recorded"` subtitles, and animated range switches smoothly (`.animation(.easeInOut(duration: 0.22), value: selectedRange)`).

### 3. All-4-Stage Sleep Percentages (`SleepArchitectureView`, `SleepViewModel`)
* Added `SleepViewModel.totalTimeInBedSeconds`, `stagePercentage(for:)`, and `deepSleepPercent` / `remSleepPercent` / `lightSleepPercent` / `awakePercent` (`0...100`).
* Rendered a 4-chip percentage summary strip (`Deep X%`, `REM Y%`, `Light Z%`, `Awake W%`) right below the hypnogram AND prominent tinted `%` capsule pills across all 4 Stage Breakdown rows.

### 4. Overnight Data-Source Pill: `Raw Sensors` vs. `Ring Burst` (`OvernightSourceBadge.swift`)
* Added shared `OvernightDataSource` (`.ringBurst` vs. `.rawSensors`) and `OvernightSourceBadge` capsule pill with SF Symbol icons on **both** Readiness and Sleep tabs:
  * **`Ring Burst`** (`checkmark.seal.fill`, green/teal tint + `"Firmware 0x5A"` caption on Sleep) for finalized hardware hypnogram bursts (`0x5A`/`0x4B`/`0x4E`).
  * **`Raw Sensors`** (`waveform.path.ecg`, amber/indigo tint + `"Preliminary · awaiting burst"` caption on Sleep) for preliminary overnight sensor synthesis (`heuristic_sleep_...` from `0x5D`/`0x6A`/`0x72`).
* Exposed `DashboardViewModel.isHardwareSleepBurst` / `overnightDataSource` aligned with `SleepViewModel.overnightDataSource` / `usedHardwareHypnogram`.

---

## Automated Test Suite Verification

Verified with **0 errors and 0 compiler warnings** on **both** **Apple CLT / Swift `6.1.2` (Xcode 16)** and **Xcode 27.3 / Swift `6.4.4`** (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`):

### 1. SwiftPM Swift Testing Targets (`144 tests in 9 suites — 0 failed`)
| Test Target | Suites | Tests | Delta vs `v0.3.2` | Coverage Highlights |
| :--- | :---: | :---: | :---: | :--- |
| `OpenRingCoreTests` | 5 | **64** | — | `DEC-024` `ScoreTier` / `SleepContributors` / `ReadinessContributors` / `updateEMA60d`, `0x58` 7-byte decoder, `0x5A`+`0x76`, `0x6A`/`0x72`/`0x60`/`0x75`, FIFO BLE pump, DSP |
| `OpenRingMockTests` | 1 | **10** | — | Deterministic clock-anchored 190-event stream, MTU chunking, odd response tags, multi-page `bytesLeft` sync |
| `OpenRingStorageTests` | 1 | **36** | — | `v3` → `v4` SQLite migration & contributor JSON persistence, Recovery Index, 14d vs. 60d EMA cascade, `0x58` metadata, `0x5A`+`0x76` assembly, `0x80` filter, 30-day `<10 ms` benchmark |
| `OpenRingAITests` | 1 | **11** | — | `DEC-024` prompt enrichment & `v4` column preservation on AI commit, foreground Jetsam gate, `isBusy` recovery |
| `OpenRingUITests` | 1 | **23** | +3 | `OpenRingVersion` (`0.3.3`/`v0.3.3`), `testTrendRangeDistinctDateDomains`, `testSleepStagePercentagesAllFourStages`, `testOvernightDataSourceRawVsBurst`, `ScoreTier` & contributor hydration, `.txt` export, `°F`/`°C`, file-based exports |
| **Total** | **9** | **144** | **+3** | **144 Passed, 0 Failed** |

### 2. Standalone Consolidated `TestRunner` (`58 Passed, 0 Failed`)
* All **58** consolidated tests pass with **0 errors, 0 warnings**; 30-day SQLite range query benchmark (8,640 samples) completes in **`< 1.0 ms`** (target `< 10.0 ms`).

---

## Upcoming Milestones ([`ROADMAP.md`](../ROADMAP.md))

* **`v0.4` — On-Device Edge AI (Phase 6B — Next Up):** Real `llama.cpp` + Apple Metal GPU inference with an explicit, user-triggered, SHA-256-verified in-app `.gguf` downloader recommending Standard (`~2.02 GB` Llama-3.2-3B) vs. Compact (`~0.80 GB` Llama-3.2-1B) by device RAM (`DEC-021`).
* **`v1.0` — Production Sideload Release (Phase 8):** Background `willRestoreState` BLE sync (`<30 s`, `30–60 MB` RAM), native Apple `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` encryption at rest, `Assets.xcassets` + 1024×1024 `AppIcon`, and biometric zero-egress audit.
* **`v2.0` — Future:** Opt-in similar-size model updater, custom `.gguf` model swapping via Files, **Daily Steps Counter**, 5th Workout Tracking tab, iPad/macOS adaptive layouts, and Android client.
* **`v3.0` — Apple Health Integration:** Opt-in **Write to Apple Health (HealthKit)** — local on-device write of sleep stages, RHR, HRV, skin temperature, and steps with zero cloud egress.
