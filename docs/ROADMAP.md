# OpenRing Roadmap: `v0.3.3` → `v1.0` (and `v2.0` / `v3.0`)

This roadmap synthesizes every requirement, bug, architectural gap, and release gate across `OpenRingCore`, `OpenRingStorage`, `OpenRingAI`, `OpenRingUI`/`OpenRingApp`, `OpenRing.xcodeproj`, and the project docs ([`Implementation Plan.md`](Implementation%20Plan.md), [`OpenRing App Engineering Docs.md`](OpenRing%20App%20Engineering%20Docs.md), [`Decisions Log.md`](Decisions%20Log.md), [`RELEASE_v0.3.3.md`](releases/RELEASE_v0.3.3.md), [`RELEASE_v0.3.2.md`](releases/RELEASE_v0.3.2.md)).

> [!TIP]
> **Current Release (`v0.3.3` / `0.3.3`, build `8`) & Next Up (`v0.4` Phase 6B On-Device Edge AI):**
> **[`v0.3.3`](https://github.com/AMathur20/OpenRing/releases/tag/v0.3.3)** polishes the Readiness and Sleep tabs on top of `v0.3.2`'s `DEC-024` scoring calibration — improving circular score gauge & tier spacing, fixing 7d / 14d / 30d trend chart window scaling (`TrendRange.dateDomain(endingAt:)`), displaying explicit percentages for all 4 sleep stages (`Deep`, `REM`, `Light`, `Awake`), and adding the shared **`OvernightSourceBadge`** pill distinguishing **`Raw Sensors`** from **`Ring Burst`** — verified with **144/144 Swift Testing tests across 9 suites (`64/10/36/11/23`)** + **58/58 `TestRunner` tests** (0 errors, 0 warnings on **both** Apple CLT Swift `6.1.2` / Xcode 16 and Xcode 27.3 / Swift `6.4.4`). **Next up is `v0.4` (Phase 6B): real `llama.cpp` + Apple Metal GPU inference** with the opt-in, RAM-recommended in-app `.gguf` downloader.

---

## Milestone Flow

```mermaid
flowchart LR
    V0311["v0.3.1.1 (88c3a95)"] --> V032["v0.3.2 (8e1ca28)"]
    V032 --> V033["v0.3.3 Current Release (UI Polish)"]
    V033 --> V04["v0.4 Phase 6B On-Device Edge AI (Next)"]
    V04 --> V10["v1.0 Production Sideload Release"]
    V10 --> V20["v2.0 Model Updater, Steps & Workouts"]
    V20 --> V30["v3.0 Write to Apple Health (HealthKit)"]
```

---

## Phase A — `v0.2.1` Quick Hardening (COMPLETED — `dc50f8a`)
*High-severity correctness, concurrency, and stability fixes.*

- [x] **P0 — BLE Framing:** Serialized BLE notification chunks in strict FIFO order via a single ordered `AsyncStream` consumer and awaited `reassemblyEngine.reset()` ([`BLEEngine.swift`](../Sources/OpenRingCore/Engine/BLEEngine.swift)).
- [x] **P0 — BLE Errors:** Forwarded GATT `error` callbacks in `didDiscoverServices`, `didDiscoverCharacteristicsFor`, and `didUpdateNotificationStateFor` so discovery failures never stall permanently in `.discoveringServices` ([`BLEEngine.swift`](../Sources/OpenRingCore/Engine/BLEEngine.swift)).
- [x] **P0 — Decoders:** Fixed `body[5..7]` `startIndex` slice safety in `0x41`, decoded `count / 2` pairs on odd-length `0x46`/`0x5D`/`0x80` payloads, and deprecated misleading 1970-based `RingEvent.timestampDate` ([`RingEvent.swift`](../Sources/OpenRingCore/Decoders/RingEvent.swift)).
- [x] **P0 — DSP Math:** Fixed `SignalProcessor.computeRmssd` outlier-adjacent diff bug so successive differences run strictly across originally adjacent valid beats ([`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift)).
- [x] **P0 — Toolchain:** Fixed Swift `6.0`/`6.1.2` strict-concurrency errors in [`DashboardViewModel.swift`](../Sources/OpenRingUI/ViewModels/DashboardViewModel.swift) and [`SettingsViewModel.swift`](../Sources/OpenRingUI/ViewModels/SettingsViewModel.swift) so **both** Apple CLT / Swift `6.1.2` (Xcode 16) and Xcode 27.3 / Swift `6.4.4` compile cleanly with 0 errors and 0 warnings.
- [x] **P0 — UI Polish:** Rendered Markdown via `AttributedString(markdown:)` with safe streaming fallback and inline cursor in [`TypewriterTextCard.swift`](../Sources/OpenRingUI/Components/TypewriterTextCard.swift).
- [x] **P1 — Eval Engine:** Enforced the 3-hour `minimumPrimarySleepSeconds` nap guard and preserved `priorEvaluation` baselines instead of substituting synthetic constants when sleep stages arrive before biometrics ([`DailyEvaluationEngine.swift`](../Sources/OpenRingStorage/DailyEvaluationEngine.swift)).

---

## Phase B — `v0.3` Core UX, Storage Hardening & CI (COMPLETED — `689b76c`)

### 1. Storage Hardening, Multi-Night Sync & Backfill EMA (COMPLETED)
- [x] **`v3_storage_hardening` Migration ([`DatabaseService.swift`](../Sources/OpenRingStorage/DatabaseService.swift)):** Deduplicated `raw_ingestion_log` via `ringTimestampDecisec` + partial unique index + `INSERT OR IGNORE`, added `rawPacketCount` to `DatabaseStats`, added `pruneRawPackets(olderThanDays:)` + `checkpointWAL()`, added composite `idx_raw_tag_id`, dropped redundant PK indexes (`idx_samples_timestamp`, `idx_temp_timestamp`), and added unbounded/ranged `fetchDailyEvaluations(from:to:)`, `fetchAllTemperatureRecords()`, `fetchAllSleepEpisodes()`, and `fetchDaytimeBiometricsSummary(forDate:)`.
- [x] **Monotonic `sequenceId` & Multi-Night Accumulator Seeding ([`SyncCoordinator.swift`](../Sources/OpenRingStorage/SyncCoordinator.swift)):** Restored `eventsProcessedCount` from `fetchMaxRawSequenceId()` across launches and seeded `sleepAccumulators` with all existing episodes overlapping `[minSleepTs - 30m, maxSleepTs + 30m]`.
- [x] **Backfill EMA Cascade ([`DailyEvaluationEngine.swift`](../Sources/OpenRingStorage/DailyEvaluationEngine.swift)):** Added `recomputeEvaluations(from:)` to cascade 14-day RHR/HRV/temperature EMAs chronologically while preserving each day's existing `aiSynthesisMarkdown` and `aiModelTag`.

### 2. Core Product UX, Settings Declutter & Onboarding (COMPLETED)
- [x] **Historical Date Steppers & 7d/14d/30d Trend Charts (`P0`):** Added date navigation across Readiness, Sleep, and Recovery plus multi-day Swift Charts in [`TrendChartsView.swift`](../Sources/OpenRingUI/Components/TrendChartsView.swift).
- [x] **Live Daytime Vitals Card (`P1`):** Surfaced synced daytime `0x80` heart rate (Latest HR, Avg HR + range) and `0x46` skin temperature on [`ReadinessDashboardView.swift`](../Sources/OpenRingUI/Views/ReadinessDashboardView.swift) (daytime HRV intentionally excluded), even before an overnight sleep session exists.
- [x] **1-Tap Sync & Live Progress (`P1`):** Added quick sync button and `HistorySyncStatus` bar to `ReadinessDashboardView.bleStatusBar` via [`MainTabView.swift`](../Sources/OpenRingUI/Views/MainTabView.swift).
- [x] **Settings Declutter (`DEC-021`) & Preferences (`P1`):** Streamlined [`SettingsView.swift`](../Sources/OpenRingUI/Views/SettingsView.swift) (`My Oura Ring`, `Edge AI Engine`, `Preferences` with default US `°F` / `°C` `TemperatureUnit` toggle, `About OpenRing` with **App Version `0.3.0`**, clickable **Release Tag `v0.3`**, `AMathur20` + GitHub link + full v0.3–v2.0 Roadmap, and `Advanced Options`) and moved AES-128 keys/`0x24`, file-based Data Export (`.csv`/`.json` temp URLs for Biometrics, Temperature, Sleep Episodes, and Daily Evaluations), Full Re-Sync (`0x10`), Local Diagnostics & Raw Tag Inspector, and SQLite WAL stats + Raw Packet pruning into [`AdvancedSettingsView.swift`](../Sources/OpenRingUI/Views/AdvancedSettingsView.swift).
- [x] **3-Step Pairing Onboarding Wizard (`P1`):** Added [`PairingOnboardingSheet.swift`](../Sources/OpenRingUI/Views/PairingOnboardingSheet.swift) (Welcome/Bluetooth → Scan & Connect → Factory-Reset `0x24` vs Pre-Paired Hex Import & First Sync).
- [x] **Visual Polish, Accessibility & Safe Startup (`P1`):** Upgraded [`HypnogramChartView.swift`](../Sources/OpenRingUI/Components/HypnogramChartView.swift) to floating 5-minute `RectangleMark` stage bands, fixed duplicated Temperature/Efficiency card deltas and added driver-aware autonomic summaries, added empty-state "Go to Settings" deep links, replaced silent DB `catch` blocks with logged/surfaced errors, added VoiceOver accessibility across core views/components, and replaced `OpenRingApp.init()` `fatalError` with a graceful SQLite init recovery view ([`OpenRingApp.swift`](../Sources/OpenRingApp/OpenRingApp.swift)).

### 3. Test Consolidation, Keychain Isolation & CI (COMPLETED)
- [x] **Keychain Isolation & Deterministic Fixtures:** Added `AuthKeyStoring` + `InMemoryAuthKeyStore` ([`KeychainAuthKeyStore.swift`](../Sources/OpenRingCore/Crypto/KeychainAuthKeyStore.swift)) so unit tests and `TestRunner` never touch the host macOS Keychain, and added deterministic `referenceDate`/`calendar` parameters to [`MockDataGenerator.swift`](../Sources/OpenRingMock/MockDataGenerator.swift).
- [x] **Test Consolidation & Hardened `TestRunner`:** Ported all 7 unique `TestRunner` tests into SwiftPM (**113 Swift Testing tests across 9 suites**: `50/10/27/10/16`, incl. `testOpenRingVersionMetadata`) and replaced raw `assert()`/`fatalError()` in [`Tests/TestRunner/main.swift`](../Tests/TestRunner/main.swift) (**58 tests**) with throwing `expect()`/`fail()`.
- [x] **GitHub Actions CI:** Added [`.github/workflows/ci.yml`](../.github/workflows/ci.yml) (`macos-15`) running repo hygiene guards (rejecting committed `DEVELOPMENT_TEAM`, `*.gguf`, `*.pkg`), `Package.swift`/`pbxproj`/`xcscheme` lint, `swift test`, and iOS Simulator `xcodebuild` (`CODE_SIGNING_ALLOWED=NO`).

---

## Phase B.1 — `v0.3.1` Overnight Gen 3 Decoders, Heuristic Sleep & Streamlined Sync (COMPLETED — `36ab9d4`, `DEC-022`)
- [x] **Real Gen 3 `fw 2.10.4` Overnight Decoders ([`RingEvent.swift`](../Sources/OpenRingCore/Decoders/RingEvent.swift), [`EventPayloads.swift`](../Sources/OpenRingCore/Decoders/EventPayloads.swift)):**
  - Decoded `0x6A` (`sleep_period_info`), `0x72` (`sleep_acm_period`, 6× `UInt16 LE` nocturnal motion), and `0x60` (`ibi_and_amplitude`).
  - Fixed `0x75` (`sleep_temp`) 30-second inter-sample spacing and added `.raw` labels for observed Gen 3 overnight tags (`0x4A`, `0x50`, `0x5C`, `0x6C`, `0x6D`).
- [x] **Gen 3 Heuristic 4-Stage Sleep Synthesis & Lossless Reprocessing ([`SyncCoordinator.swift`](../Sources/OpenRingStorage/SyncCoordinator.swift), [`DatabaseService.swift`](../Sources/OpenRingStorage/DatabaseService.swift)):**
  - Synthesized `heuristic_sleep_...` episodes with nocturnal median HR calibration when firmware does not emit `0x4B`/`0x4E`/`0x5A`, while preserving hardware `0x4B`/`0x4E`/`0x5A` as first-priority override and showing an honest heuristic badge on Tab 2 (**Sleep**).
  - Implemented chunked lossless `reprocessStoredRawPackets()` (one-time auto-launch unlock for existing local DBs + manual button in **Settings → Advanced Options**).
- [x] **Streamlined Sync, Battery UX, Auto-Sync on Connect & Inspector Export ([`BLEEngine.swift`](../Sources/OpenRingCore/Engine/BLEEngine.swift), [`SettingsView.swift`](../Sources/OpenRingUI/Views/SettingsView.swift), [`AdvancedSettingsView.swift`](../Sources/OpenRingUI/Views/AdvancedSettingsView.swift), [`ReadinessDashboardView.swift`](../Sources/OpenRingUI/Views/ReadinessDashboardView.swift)):**
  - Unified `syncDataAndTelemetry()` (Sync refreshes both ring history + battery), removed separate Battery/Firmware button from Settings (info rows stay auto-populated), moved battery badge next to `Oura Ring Connected` in Readiness status bar, rendered `%` completed sync progress (`Syncing XX%`), and added `autoSyncOnConnect` (auto-syncs battery + firmware + incremental data on connect from disconnected state).
  - Added Copy & Share (`.txt`) export in **Raw Event Tag Inspector**.
- [x] **Expanded Verification Gate:** **125 Swift Testing tests across 9 suites (`56/10/30/10/19`)** + **58 standalone `TestRunner` tests**, 0 errors/0 warnings on both Swift `6.1.2` and Swift `6.4.4`.

---

## Phase B.2 — `v0.3.1.1` Hardware `0x5A`/`0x76` Hypnograms, `0x80` Artifact Filter & `RingConnectionView` (COMPLETED — `88c3a95`, `DEC-023`)
- [x] **Gen 3 `fw 2.10.4` `0x5A` MSB-First 30s & `0x76` Bedtime-Anchored Hypnograms ([`EventPayloads.swift`](../Sources/OpenRingCore/Decoders/EventPayloads.swift), [`RingEvent.swift`](../Sources/OpenRingCore/Decoders/RingEvent.swift), [`SyncCoordinator.swift`](../Sources/OpenRingStorage/SyncCoordinator.swift)):**
  - Decoded `0x5A` (`sleep_phase_data`, 14B) with `b[0]` chunk index + `b[1...13]` 52× 30s MSB-first stages (stripping trailing `0xFF` only on final chunk) and `0x76` (`bedtime_period`, 8B `[startRingDeciseconds, endRingDeciseconds]`).
  - Anchored assembled `0x5A` chunks to `0x76` bedtime/wake windows and majority-downsampled 10× 30s → 5-minute epochs — eliminating the `88h 40m` noon-anchor explosion — and labeled `0x67`/`0x68` PPG `.raw` tags.
- [x] **`0x80` Daytime IBI Artifact Filter (`|diff| <= 300 ms`):** Added adjacent-beat jump rejection to `SyncCoordinator.makeBiometricSampleFromIBI`, eliminating the `589 ms` daytime HRV spike.
- [x] **Lossless `v2` Launch Auto-Heal Reprocess (`org.openring.rawReprocessVersion = 2`):** Automatically clears stale bogus episodes/evaluations on launch and rebuilds from `raw_ingestion_log` while preserving per-day `aiSynthesisMarkdown` & `aiModelTag` ([`OpenRingApp.swift`](../Sources/OpenRingApp/OpenRingApp.swift), [`DatabaseService.swift`](../Sources/OpenRingStorage/DatabaseService.swift)).
- [x] **Dedicated `RingConnectionView` Settings Sub-Page ([`RingConnectionView.swift`](../Sources/OpenRingUI/Views/RingConnectionView.swift), [`SettingsView.swift`](../Sources/OpenRingUI/Views/SettingsView.swift)):** Moved `Scan`, `Sync History`, `Disconnect`, and `Pairing & Setup Guide...` into a dedicated **Ring Connection** sub-screen.
- [x] **Expanded Verification Gate:** **131 Swift Testing tests across 9 suites (`59/10/33/10/19`)** + **58 standalone `TestRunner` tests**, 0 errors/0 warnings on both Swift `6.1.2` and Swift `6.4.4`.

---

## Phase B.3 — `v0.3.2`: `DEC-016` v2 Scoring Calibration (COMPLETED — `8e1ca28`, `DEC-024`)
*Upgrades OpenRing's transparent Sleep Score and Readiness Score models to align with Oura's published methodology ([`Math_Logic.md`](Math_Logic.md), [`Decisions Log.md`](Decisions%20Log.md) `DEC-024`) following Night 2 physical Gen 3 `fw 2.10.4` validation.*

- [x] **Night 2 Physical Hardware Capture & `0x58` Decoder (`P0`, [`EventPayloads.swift`](../Sources/OpenRingCore/Decoders/EventPayloads.swift), [`RingEvent.swift`](../Sources/OpenRingCore/Decoders/RingEvent.swift)):**
  - Verified Night 2 (`2026-12-20`) clean 181-page incremental sync (`11,555` new events, `51,199` total raw packets, battery `71%`, zero BLE errors) confirming immediate morning heuristic scoring (`readiness=82, sleep=84`) while Gen 3's post-wake `0x5A`/`0x76`/`0x58` summary burst arrives ~3–4h post-wake.
  - Added `SleepSummaryContributors` (`0x58` `sleep_summary_4` 7-byte decoder, verified on real `[73, 96, 99, 76, 86, 71, 71]`) and promoted `0x58` to **Recognized** in `RawTagSummary`.
- [x] **Sleep Score v2: 7 Contributors (`SleepContributors`, [`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift)):**
  - Total Sleep (`7–9 h`, `w=0.30`), Efficiency (`≥ 85%`, `w=0.15`), Deep Sleep (`60%` proportion `13–23%` + `40%` duration floor `60m`, `w=0.15`), REM Sleep (`20–25%`, `w=0.15`), **Latency** U-curve (`10–20 min`, penalizes `< 10m` & `> 20m`, `w=0.08`), **Timing** (`12:00 AM – 3:00 AM` midpoint, `w=0.07`), and **Restfulness** (`0x5A` wake transitions + `0x72`/`0x6A` motion bursts, `w=0.10`).
- [x] **Readiness Score v2: 3 Pillars, Dual-Window EMAs & `ScoreTier` ([`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift), [`DailyEvaluationEngine.swift`](../Sources/OpenRingStorage/DailyEvaluationEngine.swift), [`DatabaseService.swift`](../Sources/OpenRingStorage/DatabaseService.swift)):**
  - **Recovery Index ("6-Hour Rule"):** `computeRecoveryIndexHours` from timestamped `0x5D` nocturnal HR (`≥ 6.0 h` post-minimum → `100`, decaying to `40` at `≤ 0.5 h`).
  - **RHR Deadband & Outlier Guard:** `±2.5 bpm` deadband, `-12 pts/bpm` above `+2.5 bpm`, `-5 pts/bpm` below `-10.0 bpm`.
  - **Two-Sided Temperature Symmetry:** Penalizes **both** upward and downward deviations beyond `±0.50 °C` (`±0.9 °F`).
  - **Dual-Window Baselines:** Retained 14-day EMA (`α = 2/15`) and added 60-day slow EMA (`updateEMA60d`, `α = 2/61`) for HRV Balance & Sleep Balance across **Recovery (45%) + Sleep (35%) + Body Balance (20%)** (no step penalty) with `ScoreTier` (`85–100` Optimal, `70–84` Good, `60–69` Fair, `0–59` Pay Attention).
  - **Idempotent `v4_dec024_scoring_v2` Migration & AI Preservation:** Added 7 nullable columns on `daily_evaluations`, preserved all `v4` fields in `LLMInferenceService`, enriched `PromptBuilder` with Recovery Index & sleep latency/restfulness, and bumped `org.openring.rawReprocessVersion = 3` for automatic lossless recompute on launch.
- [x] **Readiness & Sleep Contributor UI & Expanded Verification Gate ([`ReadinessDashboardView.swift`](../Sources/OpenRingUI/Views/ReadinessDashboardView.swift), [`SleepArchitectureView.swift`](../Sources/OpenRingUI/Views/SleepArchitectureView.swift)):**
  - Surfaced `ScoreTier` labels and single-line **`Readiness Contributors`** & **`Sleep Contributors`** cards on Readiness & Sleep tabs (preserving the top 2×2 Readiness grid).
  - Verified **141 Swift Testing tests across 9 suites (`64/10/36/11/20`)** + **58 standalone `TestRunner` tests** (0 errors/0 warnings on both Swift `6.1.2` and Swift `6.4.4`).

---

## Phase B.4 — `v0.3.3`: Readiness & Sleep UI Polish, Trend Window Scaling & Overnight Source Pill (SHIPPED — Current Release `0.3.3`, build `8`)
- [x] **Gauge & Tier Breathing Room ([`ScoreGaugeView.swift`](../Sources/OpenRingUI/Components/ScoreGaugeView.swift), [`ReadinessDashboardView.swift`](../Sources/OpenRingUI/Views/ReadinessDashboardView.swift), [`SleepArchitectureView.swift`](../Sources/OpenRingUI/Views/SleepArchitectureView.swift)):** Contained circular stroke overhang (`lineWidth / 2`) and added vertical padding beneath score circles and tier pills on both Readiness and Sleep tabs.
- [x] **Interactive 7d / 14d / 30d Trend Window Scaling ([`TrendChartsView.swift`](../Sources/OpenRingUI/Components/TrendChartsView.swift), [`DashboardViewModel.swift`](../Sources/OpenRingUI/ViewModels/DashboardViewModel.swift)):** Added `TrendRange.dateDomain(endingAt:)` + `.chartXScale(domain:)` with per-range X-axis strides (`2` / `3` / `7` days), active-window filtering, dynamic `"Last X days · N recorded"` subtitles, and smooth range animations (visibly rescales even with 1–2 nights recorded).
- [x] **All-4-Stage Sleep Percentages ([`SleepArchitectureView.swift`](../Sources/OpenRingUI/Views/SleepArchitectureView.swift), [`SleepViewModel.swift`](../Sources/OpenRingUI/ViewModels/SleepViewModel.swift)):** Added a 4-chip percentage summary strip (`Deep`, `REM`, `Light`, `Awake`) below the hypnogram plus tinted `%` capsule pills on all 4 Stage Breakdown rows (`stagePercentage(for:)` against `totalTimeInBedSeconds`).
- [x] **Overnight Data-Source Pill ([`OvernightSourceBadge.swift`](../Sources/OpenRingUI/Views/OvernightSourceBadge.swift)):** Added shared capsule pill with SF Symbols on both Readiness and Sleep distinguishing **`Raw Sensors`** (`waveform.path.ecg`) vs. **`Ring Burst`** (`checkmark.seal.fill`).
- [x] **Expanded Verification Gate:** **144 Swift Testing tests across 9 suites (`64/10/36/11/23`)** + **58 standalone `TestRunner` tests**, 0 errors/0 warnings on both Swift `6.1.2` and Swift `6.4.4`.
- [ ] **Optional Remaining Firmware Tags (Deferred to `v1.0` / as observed):** Structural decoding of `0x49`/`0x4C`/`0x4F` sleep summaries (layouts documented in [`OpenRing App Engineering Docs.md`](OpenRing%20App%20Engineering%20Docs.md)), `0x44` IBI, and `0x6F`/`0x70` SpO2 if needed.

---

## Phase C — `v0.4` Phase 6B: Real On-Device Edge AI (`llama.cpp` + Metal GPU)
*Replaces `MockInferenceBackend` with genuine local inference (`~1–1.5 weeks`).*

- [ ] **Real `llama.cpp` + Metal Integration (`P0`):**
  - Integrate a prebuilt `llama.xcframework` (iOS arm64 + macOS arm64) behind `#if canImport(llama)` so offline SwiftPM tests stay fast and dependency-free.
  - Implement real `llama_model_load_from_file` (`use_mmap = true`, Metal `n_gpu_layers`), UTF-8-safe token streaming, EOS/`<|eot_id|>`/`maxTokens` stops, cooperative cancellation, and deterministic `llama_free`/`llama_model_free` in [`LlamaCppBackend.swift`](../Sources/OpenRingAI/Backend/LlamaCppBackend.swift) (`isSimulated = false`).
- [ ] **Mid-Stream Background Abort & Metal Crash Guard (`P0`):**
  - Track `activeStreamTask` in [`LLMInferenceService.swift`](../Sources/OpenRingAI/Service/LLMInferenceService.swift); when `setForeground(false)` fires, immediately cancel in-flight Metal decoding and unload model weights to avoid iOS background GPU termination and `30–60 MB` Jetsam `SIGKILL`.
- [ ] **Opt-In In-App Model Downloader, RAM Recommendation & SHA-256 Integrity (`P0`, Amended `DEC-006` / `DEC-021`):**
  - Explicit, user-triggered `URLSession` download of pinned, SHA-256-verified `.gguf` weights into `Application Support/openring/models/` (`isExcludedFromBackup = true`; strictly zero telemetry and zero biometric egress).
  - Detect RAM via `ProcessInfo.processInfo.physicalMemory` and recommend between two tiers in a Local AI Model Manager UI (`Model Not Installed` state, download progress, SHA-256 badge, load/unload controls):
    - **Standard (`~2.02 GB`):** `Llama-3.2-3B-Instruct-Q4_K_M.gguf` — recommended for **8 GB+ iPhones** (with `com.apple.developer.kernel.increased-memory-limit`).
    - **Compact (`~0.80 GB`):** `Llama-3.2-1B-Instruct-Q4_K_M.gguf` — recommended for **4–6 GB iPhones**.
  - Pin SHA-256 checksums in [`scripts/download_model.sh`](../scripts/download_model.sh) (`curl -fL` + `shasum -a 256`) and streaming `CryptoKit.SHA256` verification before `loadModel`.
  - Wire `LlamaCppBackend` in [`OpenRingApp.swift`](../Sources/OpenRingApp/OpenRingApp.swift) and profile peak RSS & latency (`< 5 s`) on physical hardware.
- [ ] **Prompt Baseline Accuracy (`P1`):** Pass the *pre-night* `priorEvaluation` EMA baseline in [`PromptBuilder.swift`](../Sources/OpenRingAI/Prompt/PromptBuilder.swift) / `LLMInferenceService` so prompt deltas match `computeReadinessScore`.

---

## Phase D — `v1.0` Production Hardening, Background Sync & Sideload Release
*Closes remaining Phase 8 NFR, security, and sideload release gates (`~1–1.5 weeks`).*

- [ ] **Full `willRestoreState` Background BLE Sync (`P1`, `FR-BLE-02`):**
  - Complete `centralManager(_:willRestoreState:)` handoff in [`BLEEngine.swift`](../Sources/OpenRingCore/Engine/BLEEngine.swift) to re-attach `activePeripheral`, rediscover characteristics, authenticate, run a bounded `< 30 s` incremental drain using our **non-destructive client-side incremental cursor**, flush SQLite, and stay within `30–60 MB` background RAM.
  - Measure 24h BLE battery drain (`<= 3%/24h` NFR) and harden [`PacketReassemblyEngine.swift`](../Sources/OpenRingCore/Engine/PacketReassemblyEngine.swift) with max buffer cap + desync recovery + `0x25`-gated `provisionAuthKey`.
- [ ] **Native Apple Encryption at Rest & Scale Verification (`P0`, `FR-DAT-01`, `DEC-021`):**
  - Enable hardware AES-256 encryption at rest via **`SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN`** (`sqlite3_open_v2`) + `FileProtectionType.completeUnlessOpen` on the `openring/` directory in [`DatabaseService.swift`](../Sources/OpenRingStorage/DatabaseService.swift) (zero external deps per `DEC-015`, writable during locked-screen background syncs).
  - Run the 100,000-sample on-disk WAL benchmark and verify `< 250 MB/yr` growth with raw-log pruning.
- [ ] **Sideload `v1.0` Packaging, App Icon & Zero-Telemetry Audit (`P0`, `DEC-021`):**
  - Add `Assets.xcassets` + 1024×1024 **`AppIcon`**, clean `UILaunchScreen`, `OpenRing.entitlements` (`com.apple.developer.kernel.increased-memory-limit`), `$(MARKETING_VERSION)` / `$(CURRENT_PROJECT_VERSION)` in [`Info.plist`](../Sources/OpenRingApp/Info.plist), untracked local `.xcconfig` for `DEVELOPMENT_TEAM`, and iOS Simulator `.xctestplan` / `XCUITest` smoke tests.
  - Complete biometric zero-egress audit (verifying `URLSession` is strictly confined to the opt-in `.gguf` downloader) and update `networkPostureDetail`.
  - Review real Llama-3.2 coaching outputs, non-diagnostic wellness disclaimers (`DEC-005`), and GPLv3 attribution (`DEC-014`). *(App Store submission gates — `PrivacyInfo.xcprivacy`, `ITSAppUsesNonExemptEncryption`, App Store 1.4.1 review — are deferred post-`v1.0`.)*

---

## Phase E — `v2.0` Post-1.0 Roadmap (`DEC-001`, `DEC-004`, `DEC-012`, `DEC-018`, `DEC-021`, `DEC-022`)
- [ ] **Opt-In Same-Tier Model Updater:** Enhance the in-app `.gguf` downloader to check for and update to a newer similarly-sized model (`~2 GB` Standard or `~0.8 GB` Compact tier) when available (opt-in user-triggered, pinned SHA-256, zero biometric egress).
- [ ] **Custom Model Import:** User-swappable custom GGUF models via iOS Files app (`Gemma-2-2B-IT`, future edge models).
- [ ] **Daily Steps Counter (`DEC-022`):** Decode daily step counts and activity totals from ring motion/activity packets into local SQLite and Readiness/Activity views.
- [ ] **5th Tab — Workout Tracking:** Live HR zone streaming via `0x22` feature mode + workout sessions.
- [ ] **Distribution & Platforms:** Optional Apple App Store submission (`PrivacyInfo.xcprivacy`, `ITSAppUsesNonExemptEncryption`, App Store 1.4.1 review), iPad adaptive `NavigationSplitView` / macOS companion build, and Android native port.

---

## Phase F — `v3.0` Apple Health Integration (`DEC-022`)
- [ ] **Write to Apple Health (HealthKit):** Opt-in local on-device write of sleep stages, resting heart rate (RHR), HRV (rMSSD), nocturnal skin temperature, and daily steps directly to iOS HealthKit with zero cloud egress.

---

## Locked-In Architectural & Product Decisions (`DEC-021` / `DEC-022` / `DEC-023` / `DEC-024` / Amended `DEC-006`)

| Area | Locked-In Decision |
|---|---|
| **Scoring Calibration (`v0.3.2`, `DEC-024`)** | **Implemented (`v0.3.2`):** Upgraded Sleep Score (7 contributors: Total Sleep, Efficiency, Deep, REM, Latency U-curve, Timing midpoint, Restfulness) and Readiness (3 pillars: Recovery Index 6-hour rule, `±2.5 bpm` RHR deadband, two-sided `±0.50 °C` temp symmetry, dual-window 14d/60d slow EMA baselines, `85/70/60` `ScoreTier`), `0x58` decoder, `v4_dec024_scoring_v2` migration, and contributor cards ([`Math_Logic.md`](Math_Logic.md)). |
| **Edge AI Model Delivery & RAM Tiers** | **Amended `DEC-006`:** Strict zero-telemetry biometric air-gap + explicit, user-triggered in-app `.gguf` download only (`Application Support/openring/models/`, `isExcludedFromBackup = true`, SHA-256 verified). Recommend **Standard (`~2.02 GB` `Llama-3.2-3B-Instruct-Q4_K_M`, 8 GB+ iPhones + `increased-memory-limit`)** or **Compact (`~0.80 GB` `Llama-3.2-1B-Instruct-Q4_K_M`, 4–6 GB iPhones)** via `ProcessInfo.physicalMemory`. |
| **`v2.0` Model Updater** | Enhance the in-app downloader in **`v2.0`** to discover and update to a newer similarly-sized model when available (opt-in, pinned SHA-256, zero biometric egress). |
| **SQLite Encryption at Rest** | Native Apple **`SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN`** + `FileProtectionType.completeUnlessOpen` (hardware AES-256, zero external deps per `DEC-015`, background-sync compatible). |
| **Ring Flash Sync Strategy** | Keep `v0.2`'s **non-destructive client-side incremental cursor** (`UserDefaults` per-page checkpoint + `0x13` reboot guard) in `v1.0`; do not mutate/clear ring flash pointers. |
| **`v1.0` Distribution & Branding** | Target **open-source Xcode sideload** for `v1.0` (App Store submission deferred post-`v1.0`), **with `Assets.xcassets` + 1024×1024 `AppIcon`**. |
| **Settings UX** | Decluttered **Tab 4: Settings** (`My Oura Ring → Ring Connection` dedicated `RingConnectionView`, `Edge AI Engine`, `Preferences` with `°F`/`°C`, `About OpenRing`, and `Advanced Options` sub-screen for AES-128 keys/`0x24`, Data Export, Full Re-Sync, Reprocess Stored Raw Packets, Diagnostics/Raw Inspector, and SQLite WAL stats/pruning) — **implemented in Phase B / `v0.3.1.1`**. |
