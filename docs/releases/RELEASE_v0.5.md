# OpenRing `v0.5` (`0.5.0`) Release Notes

> [!NOTE]
> Superseded by **[`v0.5.5`](RELEASE_v0.5.5.md)** (`0.5.5`, build `11`), which fixes Sleep/Readiness stability (`≥ 3h` primary & Ring Burst priority, rejecting `< 15m`/all-awake heuristic fragments, `0x6A` respiratory rate inheritance across restarts, atomic `SleepViewModel`, smooth hypnogram scrubbing & zero-flash bars, clean Ring Burst pill), adds live Ring Charging indicators (`0x0D`) on Readiness & Settings, and adds the Edge AI Active Model dropdown selector. The historical `v0.5` release notes are preserved below.

**Release Version:** `v0.5` (`0.5.0`, build `10`)  
**Release Tag:** [`v0.5`](https://github.com/AMathur20/OpenRing/releases/tag/v0.5)  
**Builds On:** [`v0.4`](RELEASE_v0.4.md) (`9edc38d`), [`v0.3.3`](RELEASE_v0.3.3.md) (`1eaf8f8`), [`v0.3.2`](RELEASE_v0.3.2.md) (`8e1ca28`), [`v0.3.1.1`](RELEASE_v0.3.1.1.md) (`88c3a95`), [`v0.3.1`](RELEASE_v0.3.1.md) (`36ab9d4`), [`v0.3`](RELEASE_v0.3.md) (`689b76c`), [`v0.2-testable`](RELEASE_v0.2.md) (`e3f3a7a`), & [`v0.1-testable`](RELEASE_v0.1.md) (`c3b9226`)  
**Target Platforms:** iOS 17.0+ (`ios-arm64`), macOS 14.0+ (`macos-arm64_x86_64`)  
**Toolchain:** Swift 6 (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`; verified with 0 errors / 0 warnings on **both** Apple CLT Swift `6.1.2` / Xcode 16 and Xcode 27.3 / Swift `6.4.4`)  
**License:** GNU General Public License v3.0 (with Apple App Store & Google Play Exception)  
**Hardware Validated:** Physical Oura Ring Gen 3 (`oura_A038F8A7331B`, firmware `2.10.4` / API `1.18.0` / bootloader `1.0.1` / BT stack `5.0.12`) + macOS `OuraRingMock` Virtual Ring  

---

## Executive Summary

**OpenRing `v0.5` (`0.5.0`, build `10`)** delivers live on-device Edge AI performance/memory profiling, pre-night EMA prompt alignment, full `0x6A` nocturnal respiratory rate integration into `DEC-024`'s Readiness Body Balance pillar, six new structural firmware decoders (`0x49`/`0x4C`/`0x4F`/`0x44`/`0x6F`/`0x70`), persistent `0x42` clock-anchor survival across restarts, hardened BLE framing & `0x25`-gated key provisioning, and a dedicated **`AboutOpenRingView`** Settings sub-page (`DEC-026`).

> [!NOTE]
> **Scope Transparency (`v0.5` vs. Upcoming Milestones — see [`ROADMAP.md`](../ROADMAP.md)):**
> - **Biometric Air-Gap Preserved (`DEC-006` / `DEC-021` / `DEC-025`):** No `.gguf` model is bundled in git or required to build/run in Xcode. Sole network call remains the explicit user-triggered SHA-256 Qwen3 download; biometric data never leaves your device.
> - **Next Up (`v1.0` — Production Sideload Release, Phase 8):** Full `willRestoreState` background BLE sync (`< 30 s`, `30–60 MB` RAM), native Apple `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` SQLite encryption at rest, `Assets.xcassets` + 1024×1024 `AppIcon`, `com.apple.developer.kernel.increased-memory-limit` entitlement, and formal biometric zero-egress audit.

---

## What's New Since `v0.4` (`9edc38d`)

### 1. Live Edge AI Performance Profiling & Memory Indicator (`OpenRingAI`, `OpenRingUI`)
* **Darwin `phys_footprint` & Inference Telemetry (`InferencePerformanceMetrics.swift`, `LLMInferenceService.swift`):**
  * Added `ProcessMemorySampler` (reading Darwin `TASK_VM_INFO` `phys_footprint` with `MACH_TASK_BASIC_INFO` `resident_size` fallback) and `InferencePerformanceMetrics` capturing baseline, peak, and post-unload memory, TTFT (ms), total generation latency (with `< 5.0 s` target badge), tokens generated, and tokens/sec — logged via `[EdgeAI Perf]` and broadcast live on `EdgeAIRuntimeSnapshot.lastPerformanceMetrics`.
* **Recovery & Settings Indicators (`TypewriterTextCard.swift`, `EdgeAIManagerView.swift`, `CoachViewModel.swift`, `SettingsViewModel.swift`):**
  * Added a compact performance indicator strip at the bottom of `TypewriterTextCard` (green `< 5 s` / amber dot, latency, tok/s, TTFT, peak memory, and live `Now XXX MB` memory pill) and a dedicated **Performance & Memory** section in **Settings → Edge AI Engine** (`EdgeAIManagerView`).

### 2. Pre-Night `priorEvaluation` EMA Prompt Alignment (`OpenRingStorage`, `OpenRingAI`)
* Added `DatabaseService.fetchPreviousDailyEvaluation(before:)` and wired `LLMInferenceService.synthesizeDailyRecovery` to pass the uncontaminated pre-night `priorEvaluation` into `PromptBuilder.buildPrompt(evaluation:episode:priorEvaluation:format:)` so RHR, HRV, and respiratory-rate deltas match `computeReadinessContributors` without same-night EMA contamination.

### 3. Nocturnal Respiratory Rate (`0x6A`) in Readiness Body Balance (`v5_respiratory_rate`, `DEC-024`)
* Added idempotent `PRAGMA table_info`-guarded **`v5_respiratory_rate`** SQLite migration adding `sleep_episodes.average_respiratory_rate`, `daily_evaluations.nocturnal_respiratory_rate`, and `daily_evaluations.respiratory_rate_baseline`.
* Aggregated valid nocturnal `0x6A` `breathRatePerMin` (`8.0...28.0 brpm`) medians across live sync (`0x4B`/`0x4E`, `0x5A+0x76`, heuristic) and `reprocessStoredRawPackets()`, computed 14-day EMA baselines in `DailyEvaluationEngine`, passed both into `SignalProcessor.computeReadinessContributors(nightlyRespiratoryRate:respiratoryRateBaseline:)` (completing `DEC-024`'s Body Balance pillar), preserved both `v5` columns in `LLMInferenceService`, and bumped **`org.openring.rawReprocessVersion = 4`** in `OpenRingApp.swift` to automatically backfill existing devices on launch while preserving AI syntheses.

### 4. Six New Structural Decoders (`0x49`/`0x4C`/`0x4F`/`0x44`/`0x6F`/`0x70`)
* Implemented slice-safe (`startIndex`-safe) structural decoders in `EventPayloads.swift` & `RingEvent.swift` (with `.raw` fallback on short/invalid payloads) and promoted all 6 tags to **Recognized** in `RawTagSummary`:
  * **`0x49` (`sleep_summary_1`):** `SleepSummary1` (`asleepEpochs30s`, `awakeEpochs30s`, `totalSeconds`, `efficiencyRatio`).
  * **`0x4C` (`sleep_summary_2`):** `SleepSummary2` (`stageEpochs30s`, `totalBedMinutes`, `lowestHeartRateBpm`, `efficiencyScore`, `flags`, `averageRmssdMs`).
  * **`0x4F` (`sleep_summary_3`):** `SleepSummary3` (`rawFields`, `byteValues`).
  * **`0x44` (`ibi_event`):** `RawIBIEvent` (`UInt16 LE` pairs filtered to physiological `300...2000 ms`, `rawSampleCount`).
  * **`0x6F` & `0x70` (`spo2_event`, `spo2_event_alt`):** `SpO2Event` (`spo2Percent` validated `70...100%`, `qualityOrFlags`, `rawBody`).

### 5. Persistent `0x42` Ring-Clock Anchor & BLE Framing / `0x25` Provisioning Hardening (`OpenRingCore`, `OpenRingStorage`)
* **Persistent `0x42` Clock Anchor (`SyncCoordinator.swift`, `SettingsViewModel.swift`):** Persists `(org.openring.lastClockAnchorRingDs, org.openring.lastClockAnchorUnixSec)` in `UserDefaults` across app restarts (eliminating host-fallback timestamp drift when `0x42` arrives late in a multi-page sync), cleared via `clearPersistedClockAnchor()` on ring reboot or Full Re-Sync.
* **`PacketReassemblyEngine` Buffer Cap & Desync Recovery:** Enforces a hard `maxBufferBytes = 4096` cap, skips impossible headers (`tag == 0x00` or `2 + len > maxBufferBytes`), increments `desyncDropCount`, logs warnings via `DiagnosticLogger`, and recovers cleanly on the next valid TLV packet.
* **`0x25`-Gated `provisionAuthKey` (`BLEEngine.swift`):** Awaits the ring's `0x25` provisioning ACK via a leak-proof `CheckedContinuation` with a `5.0 s` timeout and disconnect/cancellation/`deinit` cleanup — only committing the new key and triggering automatic `0x2F/0x2B` re-auth when `status == 0x00`, and throwing `BLEEngineError.provisioningFailed` / `.provisioningTimedOut` otherwise.

### 6. Dedicated `AboutOpenRingView` Settings Sub-Page (`OpenRingUI`)
* Extracted the multi-row About OpenRing details (Zero-Telemetry posture, App Version `0.5.0`, clickable Release Tag `v0.5`, GPLv3 license, Credits, and Product Roadmap) into **`AboutOpenRingView.swift`**, leaving top-level **Settings** with 5 crisp rows (`Ring Connection`, `Edge AI Engine`, `Temperature Units`, `About OpenRing`, `Advanced Options`).

---

## Automated Test Suite Verification

Verified with **0 errors and 0 compiler warnings** on **both** **Apple CLT / Swift `6.1.2` (Xcode 16)** and **Xcode 27.3 / Swift `6.4.4`** (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`):

### 1. SwiftPM Swift Testing Targets (`167 tests in 9 suites — 0 failed`)
| Test Target | Suites | Tests | Delta vs `v0.4` | Coverage Highlights |
| :--- | :---: | :---: | :---: | :--- |
| `OpenRingCoreTests` | 5 | **71** | +7 | `0x49`/`0x4C`/`0x4F`/`0x44`/`0x6F`/`0x70` structural decoders, `PacketReassemblyEngine` `4096 B` cap & desync recovery, `0x25`-gated `provisionAuthKey` accept/reject/timeout/disconnect, `DEC-024`, `0x58`, `0x5A`+`0x76`, DSP |
| `OpenRingMockTests` | 1 | **10** | — | Deterministic clock-anchored 190-event stream, MTU chunking, odd response tags, multi-page `bytesLeft` sync |
| `OpenRingStorageTests` | 1 | **40** | +4 | `v4 → v5_respiratory_rate` migration & `fetchPreviousDailyEvaluation`, `0x6A` respiratory rate → `ReadinessContributors.respiratoryRateScore` + raw reprocessing, persistent `0x42` clock anchor + clear, `v0.5` recognized tags, 30-day `<10 ms` benchmark |
| `OpenRingAITests` | 1 | **18** | +2 | `ProcessMemorySampler` + `InferencePerformanceMetrics` runtime snapshots, `PromptBuilder` `priorEvaluation` pre-night EMA alignment & `v5` column preservation on AI commit, Qwen3 `/no_think`, streaming SHA-256 |
| `OpenRingUITests` | 1 | **28** | +2 | `OpenRingVersion` (`0.5.0`/`v0.5`), `testPerformanceMetricsSurfaceInSettingsViewModel`, `testFullResyncClearsPersistedClockAnchor`, `0x44` recognized tag check, `parseCoachingSections`, `EdgeModelCatalog`, `TrendRange` |
| **Total** | **9** | **167** | **+15** | **167 Passed, 0 Failed** |

### 2. Standalone Consolidated `TestRunner` (`58 Passed, 0 Failed`)
* All **58** consolidated tests pass with **0 errors, 0 warnings**; 30-day SQLite range query benchmark (8,640 samples) completes in **`< 1.0 ms`** (target `< 10.0 ms`).

---

## Upcoming Milestones ([`ROADMAP.md`](../ROADMAP.md))

* **`v1.0` — Production Sideload Release (Phase 8 — Next Up):** Full `willRestoreState` background BLE sync (`<30 s`, `30–60 MB` RAM), native Apple `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` encryption at rest, `Assets.xcassets` + 1024×1024 `AppIcon`, `com.apple.developer.kernel.increased-memory-limit` entitlement, and formal biometric zero-egress audit.
* **`v2.0` — Future:** Opt-in similar-size model updater, custom `.gguf` model swapping via Files, **Daily Steps Counter**, 5th Workout Tracking tab, iPad/macOS adaptive layouts, and Android client.
* **`v3.0` — Apple Health Integration:** Opt-in **Write to Apple Health (HealthKit)** — local on-device write of sleep stages, RHR, HRV, skin temperature, and steps with zero cloud egress.
