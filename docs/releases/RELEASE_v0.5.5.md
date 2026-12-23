# OpenRing `v0.5.5` (`0.5.5`) Release Notes

**Release Version:** `v0.5.5` (`0.5.5`, build `11`)  
**Release Tag:** [`v0.5.5`](https://github.com/AMathur20/OpenRing/releases/tag/v0.5.5)  
**Builds On:** [`v0.5`](RELEASE_v0.5.md) (`2156f87`), [`v0.4`](RELEASE_v0.4.md) (`9edc38d`), [`v0.3.3`](RELEASE_v0.3.3.md) (`1eaf8f8`), [`v0.3.2`](RELEASE_v0.3.2.md) (`8e1ca28`), [`v0.3.1.1`](RELEASE_v0.3.1.1.md) (`88c3a95`), [`v0.3.1`](RELEASE_v0.3.1.md) (`36ab9d4`), [`v0.3`](RELEASE_v0.3.md) (`689b76c`), [`v0.2-testable`](RELEASE_v0.2.md) (`e3f3a7a`), & [`v0.1-testable`](RELEASE_v0.1.md) (`c3b9226`)  
**Target Platforms:** iOS 17.0+ (`ios-arm64`), macOS 14.0+ (`macos-arm64_x86_64`)  
**Toolchain:** Swift 6 (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`; verified with 0 errors / 0 warnings on **both** Apple CLT Swift `6.1.2` / Xcode 16 and Xcode 27.3 / Swift `6.4.4`)  
**License:** GNU General Public License v3.0 (with Apple App Store & Google Play Exception)  
**Hardware Validated:** Physical Oura Ring Gen 3 (`oura_A038F8A7331B`, firmware `2.10.4` / API `1.18.0` / bootloader `1.0.1` / BT stack `5.0.12`) + macOS `OuraRingMock` Virtual Ring  

---

## Executive Summary

**OpenRing `v0.5.5` (`0.5.5`, build `11`)** resolves real-world Sleep/Readiness stability and UI polish issues observed during live `v0.5` physical iPhone testing, adds live **Ring Charging** indicators (`0x0D`) across Readiness and Settings, and streamlines **Edge AI Engine** model selection into a native **Active Model** dropdown menu. On launch, `org.openring.rawReprocessVersion = 5` automatically purges any stale zero-sleep or short daytime heuristic fragments from existing local databases while preserving per-day AI syntheses.

> [!NOTE]
> **Scope Transparency (`v0.5.5` vs. Upcoming Milestones — see [`ROADMAP.md`](../ROADMAP.md)):**
> - **Biometric Air-Gap Preserved (`DEC-006` / `DEC-021` / `DEC-025`):** No `.gguf` model is bundled in git or required to build/run in Xcode. Sole network call remains the explicit user-triggered SHA-256 Qwen3 download; biometric data never leaves your device.
> - **Next Up (`v1.0` — Production Sideload Release, Phase 8):** Full `willRestoreState` background BLE sync (`< 30 s`, `30–60 MB` RAM), native Apple `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` SQLite encryption at rest, `Assets.xcassets` + 1024×1024 `AppIcon`, `com.apple.developer.kernel.increased-memory-limit` entitlement, and formal biometric zero-egress audit.

---

## What's New Since `v0.5` (`2156f87`)

### 1. Readiness & Sleep Data Accuracy (`OpenRingStorage`, `OpenRingApp`)
* **Reject Daytime Zero-Sleep / Short Heuristic Fragments (`SyncCoordinator.swift`):** Enforced `asleepSec >= 15 * 60` (`deep + rem + light >= 15 min`) in `synthesizeHeuristicSleepEpisodes` so daytime all-awake motion bursts never pollute `sleep_episodes` with bogus 2-bar `Awake 100%` rows.
* **Primary Sleep & Hardware Ring Burst Priority (`DatabaseService.swift`):** Updated `fetchLatestSleepEpisode(timeZone:)` to prioritize the latest primary sleep (`>= 3h`, hardware `sleep_` ahead of `heuristic_sleep_`) and updated `fetchSleepEpisode(forDate:)` to always prefer hardware **Ring Burst (`sleep_`)** over overlapping `heuristic_sleep_` rows.
* **Preserve `0x6A` Respiratory Rate Across App Restarts (`SyncCoordinator.swift`):** When Ring Burst (`0x5A+0x76` or `0x4B`/`0x4E`) supersedes an overlapping `heuristic_sleep_` episode in a later app session, it inherits `overlapping.compactMap(\.averageRespiratoryRate).first` whenever in-memory `nocturnalRespiratorySamples` is empty — preventing artificial Readiness Body Balance shifts.
* **Lossless `v5` Launch Auto-Clean (`OpenRingApp.swift`):** Bumped `org.openring.rawReprocessVersion` from `4` → **`5`** to purge any stale daytime heuristic fragments on launch while preserving existing AI syntheses and `0x6A` nocturnal respiratory rate.

### 2. Sleep Page UI Stability & Polish (`OpenRingUI`)
* **Atomic, Flicker-Free `SleepViewModel`:** Prefetches episodes, evaluations, and deterministic-ID `HypnogramEpoch`s (`"\(sessionId)-\(index)"`, replacing random `UUID()`s) behind a monotonic `loadGeneration` guard and commits all `@Published` state in one atomic `@MainActor` batch — eliminating the 3-phase visual flicker, olive-green score color crossfade, and stale `selectedEpoch` X-axis stretching while preserving `selectedDateString` across tab switches and sync completions.
* **Gauge Seam, Scrubbing & Zero-Flash Progress Bars:** Fixed `ScoreGaugeView`'s `AngularGradient` 12 o'clock seam (`0°...360°` + `.animation(nil, value: scoreColor)`), replaced blocking `DragGesture(minimumDistance: 0)` in `HypnogramChartView` with scroll-friendly horizontal-intent scrubbing + synchronous `isScrubbing` guard (`0.25s` cooldown + left-edge pop-back protection in `MainTabView`) + fixed `28pt` header height (no 11pt vertical bounce), replaced all 11 `GeometryReader` progress bars in `SleepArchitectureView` with zero-flash `SleepProgressBarShape` capsule bars, and cleaned the **`Ring Burst`** badge to hide the redundant `"Firmware 0x5A"` caption (retaining `"Preliminary · awaiting burst"` for `Raw Sensors`).

### 3. Live Ring Charging Indicator (`0x0D`) (`OpenRingCore`, `OpenRingUI`)
* Exposed `BLEEngine.isRingCharging` and `BLEEngine.chargingStates: AsyncStream<Bool>` (interpreting `0x0D` `chargingByte != 0x00` and resetting to `false` on disconnect/connection failure), fanned out once by `MainTabView` to both `DashboardViewModel` and `SettingsViewModel`.
* Displays a crisp emerald **`battery.100.bolt` + `XX% · Charging`** indicator when connected and charging on **Readiness** (`ReadinessDashboardView`), top-level **Settings** (`SettingsView`), and **Ring Connection** (`RingConnectionView`), with matching VoiceOver accessibility labels.

### 4. Edge AI Active Model Dropdown (`EdgeAIManagerView.swift`)
* Replaced the static `"Active Engine"` / `"On-Device Metal GPU"` text row in `EdgeAIManagerView` with a native SwiftUI menu **`Picker`** (`Active Model`) displaying the exact running model name (`Qwen3 4B (Standard)`, `Qwen3 1.7B (Compact)`, or `Simulated AI (Fallback)`) and switching live across all downloaded catalog models + Simulated Fallback (`selectModel(id: nil)`).
* Removed the redundant bottom `"Simulated Fallback"` section for a cleaner Settings layout.

---

## Automated Test Suite Verification

Verified with **0 errors and 0 compiler warnings** on **both** **Apple CLT / Swift `6.1.2` (Xcode 16)** and **Xcode 27.3 / Swift `6.4.4`** (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`):

### 1. SwiftPM Swift Testing Targets (`174 tests in 9 suites — 0 failed`)
| Test Target | Suites | Tests | Delta vs `v0.5` | Coverage Highlights |
| :--- | :---: | :---: | :---: | :--- |
| `OpenRingCoreTests` | 5 | **72** | +1 | `testRingChargingStateAndDisconnectReset` (`0x0D` `0x01`/`0x02`/`0x00` + disconnect reset), structural `0x49`/`0x4C`/`0x4F`/`0x44`/`0x6F`/`0x70`, `PacketReassemblyEngine` `4096 B` cap & desync recovery, `0x25`-gated `provisionAuthKey`, `DEC-024`, DSP |
| `OpenRingMockTests` | 1 | **10** | — | Deterministic clock-anchored 190-event stream, MTU chunking, odd response tags, multi-page `bytesLeft` sync |
| `OpenRingStorageTests` | 1 | **43** | +3 | `testHeuristicSleepRejectsAllAwakeDaytimeCluster`, `testFetchLatestAndForDatePreferHardwarePrimarySleep`, `testRingBurstInheritsRespiratoryRateAcrossRestart`, `v1`–`v5` migrations, `0x6A` respiratory rate, persistent `0x42` clock anchor, 30-day `<10 ms` benchmark |
| `OpenRingAITests` | 1 | **18** | — | `ProcessMemorySampler` + `InferencePerformanceMetrics`, `PromptBuilder` `priorEvaluation` pre-night EMA alignment & `v5` preservation, Qwen3 `/no_think`, streaming SHA-256 |
| `OpenRingUITests` | 1 | **31** | +3 | `OpenRingVersion` (`0.5.5`/`v0.5.5`), `testChargingStateUpdatesAndDisconnectReset`, `testEdgeAIManagerModelSelectionAndFallbackSwitching`, `testSleepViewModelAtomicReloadPreservesSelectedDateAndDeterministicEpochIds`, `InferencePerformanceMetrics`, `parseCoachingSections`, `TrendRange` |
| **Total** | **9** | **174** | **+7** | **174 Passed, 0 Failed** |

### 2. Standalone Consolidated `TestRunner` (`58 Passed, 0 Failed`)
* All **58** consolidated tests pass with **0 errors, 0 warnings**; 30-day SQLite range query benchmark (8,640 samples) completes in **`< 1.0 ms`** (`0.77 ms`, target `< 10.0 ms`).

---

## Upcoming Milestones ([`ROADMAP.md`](../ROADMAP.md))

* **`v1.0` — Production Sideload Release (Phase 8 — Next Up):** Full `willRestoreState` background BLE sync (`<30 s`, `30–60 MB` RAM), native Apple `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` encryption at rest, `Assets.xcassets` + 1024×1024 `AppIcon`, `com.apple.developer.kernel.increased-memory-limit` entitlement, and formal biometric zero-egress audit.
* **`v2.0` — Future:** Opt-in similar-size model updater, custom `.gguf` model swapping via Files, **Daily Steps Counter**, 5th Workout Tracking tab, iPad/macOS adaptive layouts, and Android client.
* **`v3.0` — Apple Health Integration:** Opt-in **Write to Apple Health (HealthKit)** — local on-device write of sleep stages, RHR, HRV, skin temperature, and steps with zero cloud egress.
