# OpenRing `v0.6` (`0.6.0`) Release Notes

**Release Version:** `v0.6` (`0.6.0`, build `12`)  
**Release Tag:** [`v0.6`](https://github.com/AMathur20/OpenRing/releases/tag/v0.6)  
**Builds On:** [`v0.5.5`](RELEASE_v0.5.5.md) (`6928b88`), [`v0.5`](RELEASE_v0.5.md) (`2156f87`), [`v0.4`](RELEASE_v0.4.md) (`9edc38d`), [`v0.3.3`](RELEASE_v0.3.3.md) (`1eaf8f8`), [`v0.3.2`](RELEASE_v0.3.2.md) (`8e1ca28`), [`v0.3.1.1`](RELEASE_v0.3.1.1.md) (`88c3a95`), [`v0.3.1`](RELEASE_v0.3.1.md) (`36ab9d4`), [`v0.3`](RELEASE_v0.3.md) (`689b76c`), [`v0.2-testable`](RELEASE_v0.2.md) (`e3f3a7a`), & [`v0.1-testable`](RELEASE_v0.1.md) (`c3b9226`)  
**Target Platforms:** iOS 17.0+ (`ios-arm64`), macOS 14.0+ (`macos-arm64_x86_64`)  
**Toolchain:** Swift 6 (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`; verified with 0 errors / 0 warnings on **both** Apple CLT Swift `6.1.2` / Xcode 16 and Xcode 27.3 / Swift `6.4.4`)  
**License:** GNU General Public License v3.0 (with Apple App Store & Google Play Exception)  
**Hardware Validated:** Physical Oura Ring Gen 3 (`oura_A038F8A7331B`, firmware `2.10.4` / API `1.18.0` / bootloader `1.0.1` / BT stack `5.0.12`) + macOS `OuraRingMock` Virtual Ring  

---

## Executive Summary

**OpenRing `v0.6` (`0.6.0`, build `12`, `DEC-028`)** tightens morning Raw Sensors-to-afternoon Ring Burst score alignment (inspired by [`Th0rgal/open_oura`](https://github.com/Th0rgal/open_oura) / `ecore`), pulls the iOS **`com.apple.developer.kernel.increased-memory-limit`** entitlement forward for smooth on-device `Qwen3-4B` Metal GPU inference alongside explicit memory-warning interruption notices, adds SQLite `v6_ai_synthesis_metadata` stale-coaching detection when afternoon Ring Burst arrives, and resolves all seven UI/UX issues captured in physical iPhone morning and afternoon sync recordings.

> [!NOTE]
> **Scope Transparency (`v0.6` vs. Upcoming Milestones — see [`ROADMAP.md`](../ROADMAP.md)):**
> - **Biometric Air-Gap Preserved (`DEC-006` / `DEC-021` / `DEC-025`):** No `.gguf` model is bundled in git or required to build/run in Xcode. Sole network call remains the explicit user-triggered SHA-256 Qwen3 download; biometric data never leaves your device.
> - **Xcode Sideload Entitlement Note:** [`Sources/OpenRingApp/OpenRing.entitlements`](../../Sources/OpenRingApp/OpenRing.entitlements) grants `com.apple.developer.kernel.increased-memory-limit = true`. When sideloading in Xcode, attach it under **Signing & Capabilities → Increased Memory Limit** with your Apple Development team.
> - **Next Up (`DEC-027` / `DEC-028`):** **`v0.7`** (Daily Steps Counter) → **`v0.8`** (5th Tab — Workout Tracking via `0x22`) → **`v0.9`** (Remaining Gen 3 `.raw` Decoders, Overnight SpO2 & Daytime Stress) → **`v1.0`** (Production Sideload Release).

---

## What's New Since `v0.5.5` (`6928b88`)

### 1. Tighter Morning-vs-Afternoon Score Alignment (`OpenRingCore`, `OpenRingStorage`, `OpenRingApp`)
* **Percentile + Ultradian + Smoothed Nocturnal Heuristic Staging (`SignalProcessor.classifyNocturnalSleepStages`):** Replaced brittle fixed `±5%` HR bands with within-night HR percentiles (`p18/p25/p28/p50/p70/p78/p92`) strictly separated around median nocturnal HR (`p50 ± 0.5 bpm`), circadian first-half Deep / post-onset REM weighting, optional HRV confirmation, and 3-epoch interior temporal smoothing (preserving onset latency and high-motion Awake bursts) — eliminating morning Deep/REM under-reporting on tight-HR nights.
* **Stillness-Gated Nocturnal Vitals (`SignalProcessor.aggregateNocturnalVitals`):** Excludes high-motion awake spikes (`motionIntensity > 0.30`) when computing nocturnal lowest HR and mean rMSSD whenever calm samples exist, shrinking morning Raw Sensors → afternoon Ring Burst Readiness/HRV drift.
* **Lossless `v6` Launch Auto-Reprocess (`OpenRingApp.swift`):** Bumped `org.openring.rawReprocessVersion` from `5` → **`6`** to recompute existing local databases with the calibrated staging & stillness-gated vitals while preserving AI syntheses and `0x6A` nocturnal respiratory rate.

### 2. Edge AI Memory Protection & Stale Ring Burst Coaching Detection (`OpenRingAI`, `OpenRingStorage`, `OpenRingApp`, `OpenRingUI`)
* **`increased-memory-limit` Entitlement & Explicit Memory-Warning Notice:** Added [`Sources/OpenRingApp/OpenRing.entitlements`](../../Sources/OpenRingApp/OpenRing.entitlements) (`com.apple.developer.kernel.increased-memory-limit = true`) and wired `UIApplication.didReceiveMemoryWarningNotification` → `LLMInferenceService.unloadModel(reason: .memoryWarning)` so mid-stream iOS memory pressure publishes a clear user-facing notice (`EdgeAIRuntimeSnapshot.lastInterruptionMessage`) and restores previous coaching in `CoachViewModel` instead of silently halting after a 1-word partial.
* **Stale-Coaching Detection (`v6_ai_synthesis_metadata`):** Added idempotent SQLite migration `v6_ai_synthesis_metadata` (`ai_synthesis_generated_at`, `ai_synthesis_source`) on `daily_evaluations` and surfaced an **"Updated Ring Burst Data Available"** banner in `RecoveryCoachView` whenever finalized afternoon Ring Burst supersedes morning Raw Sensors coaching.

### 3. Screen-Recording UI & Polish Fixes (`OpenRingUI`)
* **Sleep Tab Auto-Advance on Sync (`MainTabView.swift`, `SleepViewModel.swift`):** Passed `event.evaluationDate` into `sleepVM.refresh(for:)` and pinned older dates only when `hasExplicitDateSelection == true` (automatically clearing the pin when stepping forward to the latest date) so Sleep never gets stuck on yesterday after morning/afternoon syncs.
* **Metal GPU Warming State (`TypewriterTextCard.swift`):** Renders a dedicated spinner + `"Loading Qwen3 onto Metal GPU..."` state when `sections.isEmpty && isStreaming` instead of the empty placeholder.
* **Liquid Glass Tab Swipe Sync, Subtitle & Monospaced Sync `%` (`MainTabView.swift`, `SettingsView.swift`, `ReadinessDashboardView.swift`):** Removed the outer `withAnimation` around `navigationModel.selectedTab` so iOS 26 Liquid Glass tab bar highlights stay locked in sync on swipe; switched Settings' `About OpenRing` subtitle to `.caption2` + `.minimumScaleFactor(0.85)` so `"Zero-Telemetry Biometric Air-Gap"` never truncates; added `.monospacedDigit()` on Readiness's `Syncing XX%` pill.

---

## Automated Test Suite Verification

Verified with **0 errors and 0 compiler warnings** on **both** **Apple CLT / Swift `6.1.2` (Xcode 16)** and **Xcode 27.3 / Swift `6.4.4`** (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`):

### 1. SwiftPM Swift Testing Targets (`179 tests in 9 suites — 0 failed`)
| Test Target | Suites | Tests | Delta vs `v0.5.5` | Coverage Highlights |
| :--- | :---: | :---: | :---: | :--- |
| `OpenRingCoreTests` | 5 | **73** | +1 | `testNocturnalPercentileUltradianStagingAndStillnessGatedVitals`, `0x0D` Ring Charging + disconnect reset, structural `0x49`/`0x4C`/`0x4F`/`0x44`/`0x6F`/`0x70`, `PacketReassemblyEngine` `4096 B` cap & desync recovery, `0x25`-gated `provisionAuthKey`, `DEC-024`, DSP |
| `OpenRingMockTests` | 1 | **10** | — | Deterministic clock-anchored 190-event stream, MTU chunking, odd response tags, multi-page `bytesLeft` sync |
| `OpenRingStorageTests` | 1 | **44** | +1 | `testV6AISynthesisMetadataPersistenceAndPreservation`, `v1`–`v6` migrations, `≥ 3h` primary & Ring Burst priority, cross-restart `0x6A` respiratory rate inheritance, persistent `0x42` clock anchor, 30-day `<10 ms` benchmark |
| `OpenRingAITests` | 1 | **19** | +1 | `testMemoryWarningInterruptionNoticeAndRawSensorsSourceMetadata`, `ProcessMemorySampler` + `InferencePerformanceMetrics`, `PromptBuilder` `priorEvaluation` pre-night EMA alignment & `v5`/`v6` preservation, Qwen3 `/no_think`, streaming SHA-256 |
| `OpenRingUITests` | 1 | **33** | +2 | `OpenRingVersion` (`0.6.0`/`v0.6`), `testSleepViewModelAutoAdvancesOnNewSyncedDate`, `testCoachViewModelStaleRingBurstBannerAndMemoryInterruption`, Ring Charging badges, Active Model dropdown, atomic `SleepViewModel` |
| **Total** | **9** | **179** | **+5** | **179 Passed, 0 Failed** |

### 2. Standalone Consolidated `TestRunner` (`58 Passed, 0 Failed`)
* All **58** consolidated tests pass with **0 errors, 0 warnings**; 30-day SQLite range query benchmark (8,640 samples) completes in **`< 1.0 ms`** (`0.79 ms`, target `< 10.0 ms`).

---

## Upcoming Milestones ([`ROADMAP.md`](../ROADMAP.md))

* **`v0.7` — Daily Steps Counter (Next Up):** Decode daily step counts, distance & MET totals from `0x50`/`0x47`/`0x6B` (ref. `Th0rgal/open_oura`) into local SQLite WAL & Readiness/Activity views.
* **`v0.8` — 5th Tab: Workout Tracking:** Live HR zone streaming via `0x22` feature mode + local workout session history (ref. `Th0rgal/open_oura`).
* **`v0.9` — Remaining Gen 3 `.raw` Decoders, Overnight SpO2 & Daytime Stress:** Decode `0x4A`/`0x5C`/`0x6C`/`0x6D` & `CAP_CVA_PPG_SAMPLER`, surface `0x6F`/`0x70` overnight SpO2 & daytime stress.
* **`v1.0` — Production Sideload Release:** Full `willRestoreState` background BLE sync, native Apple `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` encryption at rest, `Assets.xcassets` + 1024×1024 `AppIcon`, and formal biometric zero-egress audit.
* **`v2.0` / `v3.0`:** Opt-in similar-size model updater, custom `.gguf` import, App Store / iPad / macOS / Android (`v2.0`); opt-in **Write to Apple Health (HealthKit)** & **Oura Ring Gen 4 / Gen 5 Support** (`v3.0`, ref. `Th0rgal/open_oura` & `adhikary97/RingScope`).
