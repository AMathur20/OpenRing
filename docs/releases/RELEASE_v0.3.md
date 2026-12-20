# OpenRing `v0.3` (`0.3.0`) Release Notes

> [!NOTE]
> **Historical Release Snapshot:** Git tag `v0.3` (`689b76c`) has been superseded by **`v0.3.1` (`0.3.1`)** — see [**`RELEASE_v0.3.1.md`**](RELEASE_v0.3.1.md) for current release notes.

**Release Version:** `v0.3` (`0.3.0`)  
**Release Tag:** [`v0.3`](https://github.com/AMathur20/OpenRing/releases/tag/v0.3)  
**Builds On:** [`v0.2-testable`](RELEASE_v0.2.md) (`e3f3a7a`) & [`v0.1-testable`](RELEASE_v0.1.md) (`c3b9226`)  
**Target Platforms:** iOS 17.0+ (iPhone & iPad), macOS 14.0+  
**Toolchain:** Swift 6 (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`; verified with 0 errors / 0 warnings on **both** Apple CLT Swift `6.1.2` / Xcode 16 and Xcode 27.3 / Swift `6.4.4`)  
**License:** GNU General Public License v3.0 (with Apple App Store & Google Play Exception)  
**Hardware Validated:** Physical Oura Ring Gen 3 (`oura_A038F8A7331B`, firmware `2.10.4` / API `1.18.0` / bootloader `1.0.1` / BT stack `5.0.12`) + macOS `OuraRingMock` Virtual Ring  

---

## Executive Summary

**OpenRing `v0.3` (`0.3.0`)** delivers both **Phase A (`v0.2.1` Quick Hardening)** and **Phase B (`v0.3` Core UX, Storage Hardening, Settings Declutter & CI)** on top of `v0.2-testable`. It transforms OpenRing from a single-day BLE tester into a polished, daily-driver local-first Oura Ring client with strict FIFO BLE framing, deduplicated SQLite WAL storage, historical date navigation, 7d/14d/30d trend charts, live daytime HR and skin temperature vitals, default US `°F`/`°C` temperature units, a streamlined Settings hub with **Advanced Options** and 3-step **Pairing Onboarding**, dual Swift `6.1.2`/`6.4.4` build parity, and automated GitHub Actions CI.

> [!NOTE]
> **Scope Transparency (`v0.3` vs. Upcoming Milestones — see [`ROADMAP.md`](../ROADMAP.md)):**
> - **Edge AI:** Continues running the offline simulated backend (`MockInferenceBackend`, tag `simulated-mock-v0.1`), explicitly labeled in the UI as `"Simulated AI (Mock Backend — On-Device llama.cpp Deferred)"`. No `.gguf` download is required to build or deploy in Xcode. Real on-device `llama.cpp` + Metal GPU inference with an opt-in, RAM-recommended in-app downloader arrives in **`v0.4` (Phase 6B)**.
> - **Overnight Decoders & `v1.0` Hardening:** Overnight physical Gen 3 decoders (`0x44`/`0x60`, `0x49`/`0x4C`/`0x4F`/`0x58`, `0x6F`/`0x70`, `0x47`/`0x6B`/`0x72`) are next in **`v0.3.1`**, followed by background `willRestoreState` sync, native Apple `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` encryption, and `Assets.xcassets`/`AppIcon` in **`v1.0`**.

---

## What's New Since `v0.2-testable` (`e3f3a7a`)

### 1. Phase A Hardening — BLE Framing, Decoders, DSP & Swift 6.1 Parity (`dc50f8a`)
* **Strict FIFO BLE Notification Pump & GATT Error Forwarding (`BLEEngine`):** Replaced per-callback unstructured `Task`s in `didUpdateValueFor` with a single ordered `AsyncStream` consumer and awaited `reassemblyEngine.reset()`, preventing 64-event MTU chunk reordering. Forwarded GATT errors from `didDiscoverServices`, `didDiscoverCharacteristicsFor`, and `didUpdateNotificationStateFor` so discovery failures never stall in `.discoveringServices`.
* **Decoder & DSP Correctness (`RingEvent`, `SignalProcessor`):** Fixed `0x41` `startIndex` slice safety, decoded `count / 2` pairs on odd-length `0x46`/`0x5D`/`0x80` payloads, deprecated misleading 1970-based `RingEvent.timestampDate`, and fixed `SignalProcessor.computeRmssd` to compute successive differences strictly across originally adjacent valid beats.
* **Nap Guard & EMA Protection (`DailyEvaluationEngine`):** Enforced the 3-hour `minimumPrimarySleepSeconds` nap guard and preserved `priorEvaluation` baselines instead of injecting synthetic constants when sleep stages arrive before biometrics.
* **Swift `6.1.2` Strict-Concurrency Parity & Markdown Rendering:** Fixed strict-concurrency errors in `DashboardViewModel` and `SettingsViewModel` so standard Xcode 16 / Apple CLT Swift `6.1.2` compiles with 0 errors and 0 warnings alongside Xcode 27.3 / Swift `6.4.4`, and rendered Markdown via `AttributedString(markdown:)` with an inline streaming cursor in `TypewriterTextCard`.

### 2. Storage Hardening, Multi-Night Sync & Backfill EMA (`OpenRingStorage`)
* **`v3_storage_hardening` Migration (`DatabaseService`):**
  * Deduplicated `raw_ingestion_log` via `ringTimestampDecisec` + partial unique index (`idx_raw_dedupe`) + `INSERT OR IGNORE` so overlapping `0x10` pages and Full Re-Syncs never bloat storage.
  * Added composite `idx_raw_tag_id`, dropped redundant primary-key indexes (`idx_samples_timestamp`, `idx_temp_timestamp`), added `DatabaseStats.rawPacketCount`, and added `pruneRawPackets(olderThanDays:)` + `checkpointWAL()`.
  * Added unbounded/ranged `fetchDailyEvaluations(from:to:)`, `fetchAllTemperatureRecords()`, `fetchAllSleepEpisodes()`, and `fetchDaytimeBiometricsSummary(forDate:)` (excluding sleep windows).
* **Monotonic Sequence & Multi-Night Seeding (`SyncCoordinator`):** Restored `eventsProcessedCount` from `fetchMaxRawSequenceId()` across launches and seeded `sleepAccumulators` with all existing sleep episodes overlapping `[minSleepTs - 30m, maxSleepTs + 30m]`.
* **Backfill EMA Cascade (`DailyEvaluationEngine`):** Added `recomputeEvaluations(from:)` to cascade 14-day RHR/HRV/temperature EMAs chronologically while preserving per-day `aiSynthesisMarkdown` and `aiModelTag`.

### 3. Core Product UX, Trends, Daytime Vitals & Decluttered Settings (`OpenRingUI`, `OpenRingApp`)
* **Historical Date Steppers & 7d / 14d / 30d Trends:** Added date navigation across Readiness, Sleep, and Recovery plus multi-day Swift Charts (`TrendChartsView`) plotting Readiness/Sleep Score, RHR/HRV vs. 14-day baseline, and Temperature offset.
* **Live Daytime Vitals & 1-Tap Sync (`ReadinessDashboardView`):** Added a **Live Daytime Vitals** card (Latest HR, Avg HR + range, Skin Temp — daytime HRV intentionally excluded) that displays daytime wear immediately even before an overnight sleep session exists, plus a 1-tap Sync button & live progress bar in `bleStatusBar`.
* **Visual Polish, Accessibility & Safe Startup:** Upgraded `HypnogramChartView` to floating 5-minute `RectangleMark` stage bands, fixed duplicated Temperature/Efficiency card deltas with driver-aware autonomic summaries, added empty-state `"Go to Settings"` deep links, added VoiceOver accessibility across core views/components, and replaced `OpenRingApp.init()` `fatalError` with a graceful SQLite init recovery screen.
* **Decluttered Settings (`DEC-021`), `°F`/`°C` Units & 3-Step Pairing Onboarding:**
  * Streamlined main **Tab 4: Settings** into **My Oura Ring** (plus **Pairing & Setup Guide...** opening `PairingOnboardingSheet`), **Edge AI Engine**, **Preferences** (default US **`°F` / `°C`** `TemperatureUnit` toggle), **About OpenRing** (showing **App Version `0.3.0`**, clickable **Release Tag [`v0.3`](https://github.com/AMathur20/OpenRing/releases/tag/v0.3)**, `AMathur20` + GitHub link, honest offline posture, GPLv3 credits, and the in-app Product Roadmap), and **Advanced Options** (`AdvancedSettingsView`).
  * Moved AES-128 hex key import/gen/`0x24` provisioning, 4 **file-based `.csv`/`.json` Data Exports** (Biometrics, Temperature, Sleep Episodes, Daily Evaluations via `ShareLink` temp URLs), **Full Re-Sync from Start (0x10)**, **Local Diagnostic Logs & Raw Event Tag Inspector**, and **Local Database (SQLite WAL)** stats + **Prune Raw Packets (> 30 Days)** into `AdvancedSettingsView`.

### 4. Test Hardening, Keychain Isolation, CI & Roadmap (`OpenRingCore`, `OpenRingMock`, `Tests`, `.github`)
* **Zero-Keychain Test Isolation:** Added `AuthKeyStoring` + `InMemoryAuthKeyStore` (`KeychainAuthKeyStore.swift`) and deterministic `referenceDate`/`calendar` parameters in `MockDataGenerator`.
* **Test Consolidation & Safe `TestRunner`:** Ported all 7 unique `TestRunner` tests into SwiftPM (`swift test`), replaced all 380 raw `assert()`/`fatalError()` calls in `Tests/TestRunner/main.swift` with throwing `expect()`/`fail()`, and switched `TestRunner` to `InMemoryAuthKeyStore()`.
* **GitHub Actions CI & Repo Roadmap:** Added `.github/workflows/ci.yml` *(removed in `v0.4` in favor of local verification)* (`macos-15`: repo hygiene guard, `Package.swift`/`pbxproj`/`xcscheme` lint, `swift test`, iOS Simulator `xcodebuild`) and [`ROADMAP.md`](../ROADMAP.md).

---

## Automated Test Suite Verification

Verified with **0 errors and 0 compiler warnings** on **both** **Apple CLT / Swift `6.1.2` (Xcode 16)** and **Xcode 27.3 / Swift `6.4.4`** (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`):

### 1. SwiftPM Swift Testing Targets (`113 tests in 9 suites — 0 failed`)
| Test Target | Suites | Tests | Delta vs `v0.2` | Coverage Highlights |
| :--- | :---: | :---: | :---: | :--- |
| `OpenRingCoreTests` | 5 | 50 | +9 | Strict FIFO BLE pump, GATT error forwarding, `0x41`/odd-byte decoders, adjacent-pair `computeRmssd`, `computeSleepScore`, heuristic stage classifier, 14-day EMA convergence, `InMemoryAuthKeyStore` |
| `OpenRingMockTests` | 1 | 10 | — | Deterministic clock-anchored 190-event stream, MTU chunking, odd response tags, multi-page `bytesLeft` sync |
| `OpenRingStorageTests` | 1 | 27 | +9 | `v3_storage_hardening` migration, `raw_ingestion_log` dedupe/pruning, monotonic `sequenceId`, multi-night accumulator seeding, `recomputeEvaluations(from:)` EMA cascade, `DaytimeBiometricsSummary`, on-disk WAL pragmas, 30-day `<10 ms` benchmark |
| `OpenRingAITests` | 1 | 10 | — | `PromptBuilder`, simulated backend metadata, foreground Jetsam gate, `isBusy` error recovery, pre-`finish()` persistence |
| `OpenRingUITests` | 1 | 16 | +7 | ViewModels, `Theme`/`HypnogramEpoch`, `°F`/`°C` `TemperatureUnit`, `OpenRingVersion` metadata (`0.3.0`/`v0.3`), daytime vitals & trends, date navigation, 4 file-based temp URL exports, raw packet pruning |
| **Total** | **9** | **113** | **+25** | **113 Passed, 0 Failed** |

### 2. Standalone Consolidated `TestRunner` (`58 Passed, 0 Failed`)
* All **58** consolidated tests pass using throwing `expect()`/`fail()` and `InMemoryAuthKeyStore()` with **0 errors, 0 warnings**; 30-day SQLite range query benchmark (8,640 samples) completes in **`< 1.0 ms`** (target `< 10.0 ms`).

---

## Upcoming Milestones (`ROADMAP.md`)

* **`v0.3.1` — Overnight Decoders (Next):** Run physical overnight sleep triage on Oura Ring Gen 3 to implement `0x44`/`0x60` nocturnal IBI, `0x49`/`0x4C`/`0x4F`/`0x58` sleep summaries, `0x6F`/`0x70` SpO2, `0x47`/`0x6B`/`0x72` motion/MAD decoders, and overnight fixture replay tests.
* **`v0.4` — On-Device Edge AI (Phase 6B):** Real `llama.cpp` + Apple Metal GPU inference with an explicit, user-triggered, SHA-256-verified in-app `.gguf` downloader recommending Standard (`~2.02 GB` Llama-3.2-3B) vs. Compact (`~0.80 GB` Llama-3.2-1B) by device RAM (`DEC-021`).
* **`v1.0` — Production Sideload Release (Phase 8):** Background `willRestoreState` BLE sync (`<30 s`, `30–60 MB` RAM), native Apple `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` encryption at rest, `Assets.xcassets` + 1024×1024 `AppIcon`, and biometric zero-egress audit.
* **`v2.0` — Future:** Opt-in same-tier model updater, custom `.gguf` model swapping via Files, 5th Workout Tracking tab, iPad/macOS adaptive layouts, App Store distribution, and Android client.
