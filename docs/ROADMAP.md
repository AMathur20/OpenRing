# OpenRing Roadmap: `v1.0` → `v2.0` → `v3.0`

This roadmap synthesizes every requirement, bug, architectural gap, and release gate across `OpenRingCore`, `OpenRingStorage`, `OpenRingAI`, `OpenRingUI`/`OpenRingApp`, `OpenRing.xcodeproj`, and the project docs ([`Implementation Plan.md`](Implementation%20Plan.md), [`OpenRing App Engineering Docs.md`](OpenRing%20App%20Engineering%20Docs.md), [`Decisions Log.md`](Decisions%20Log.md), [`SECURITY_AND_PRIVACY_AUDIT.md`](SECURITY_AND_PRIVACY_AUDIT.md), [`RELEASE_v1.0.md`](releases/RELEASE_v1.0.md), [`RELEASE_v0.9.md`](releases/RELEASE_v0.9.md), [`RELEASE_v0.8.md`](releases/RELEASE_v0.8.md)).

> [!TIP]
> **Current Release (`v1.0` / `1.0.0`, build `18`) & Next Up (`v2.0` Model Updater & Platforms → `v3.0` Apple Health & Gen 4/5):**
> **[`v1.0`](releases/RELEASE_v1.0.md)** (`DEC-034`, built on shipped [`v0.9`](releases/RELEASE_v0.9.md) `1fb8db9`) is the **Production Sideload Release**: full CoreBluetooth `willRestoreState` background BLE sync (`OpenRingAppDelegate` + bounded 25 s drain + WAL checkpoint, keeping Metal GPU weights strictly foreground-only), native Apple hardware AES-256 SQLite Data Protection (`SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION` + `FileProtectionType` matching Keychain `AfterFirstUnlock`), automated 100,000-sample on-disk WAL scale benchmark (`< 250 MB/yr`, `< 50 ms` 30d range queries), automated Zero-Telemetry Biometric Air-Gap & `DEC-005`/`DEC-014` audit ([`SECURITY_AND_PRIVACY_AUDIT.md`](SECURITY_AND_PRIVACY_AUDIT.md)), custom `1024×1024` App Icon + `#0D1117` Launch Screen, and clean `Config/OpenRing.xcconfig` local signing — with **234 Swift Testing tests across 9 suites (`91/12/56/27/48`)** + **58 `TestRunner` tests** (0 errors, 0 warnings on Swift `6.1.2` & `6.4.4`) + clean `generic/platform=iOS` build. **Next up:** **`v2.0`** (Opt-in Model Updater, Custom GGUF & Platforms).

---

## Milestone Flow

```mermaid
flowchart LR
    V08["v0.8 5th Tab: Workout Tracking (9fef51d)"] --> V09["v0.9 Gen 3 Decoders, SpO2 & Stress (1fb8db9)"]
    V09 --> V10["v1.0 Production Sideload Release (Current)"]
    V10 --> V20["v2.0 Model Updater & Platforms (Next)"]
    V20 --> V30["v3.0 Apple Health & Gen 4/5 Support"]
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
- [x] **GitHub Actions CI *(historical; removed in `v0.4`)*:** Added `.github/workflows/ci.yml` (`macos-15`) running repo hygiene guards (rejecting committed `DEVELOPMENT_TEAM`, `*.gguf`, `*.pkg`), `Package.swift`/`pbxproj`/`xcscheme` lint, `swift test`, and iOS Simulator `xcodebuild` (`CODE_SIGNING_ALLOWED=NO`). Replaced by local dual-toolchain & Xcode verification in `v0.4` ([`TESTING.md`](TESTING.md#4-local-verification--project-hygiene)).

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

## Phase B.4 — `v0.3.3`: Readiness & Sleep UI Polish, Trend Window Scaling & Overnight Source Pill (COMPLETED — `1eaf8f8`)
- [x] **Gauge & Tier Breathing Room ([`ScoreGaugeView.swift`](../Sources/OpenRingUI/Components/ScoreGaugeView.swift), [`ReadinessDashboardView.swift`](../Sources/OpenRingUI/Views/ReadinessDashboardView.swift), [`SleepArchitectureView.swift`](../Sources/OpenRingUI/Views/SleepArchitectureView.swift)):** Contained circular stroke overhang (`lineWidth / 2`) and added vertical padding beneath score circles and tier pills on both Readiness and Sleep tabs.
- [x] **Interactive 7d / 14d / 30d Trend Window Scaling ([`TrendChartsView.swift`](../Sources/OpenRingUI/Components/TrendChartsView.swift), [`DashboardViewModel.swift`](../Sources/OpenRingUI/ViewModels/DashboardViewModel.swift)):** Added `TrendRange.dateDomain(endingAt:)` + `.chartXScale(domain:)` with per-range X-axis strides (`2` / `3` / `7` days), active-window filtering, dynamic `"Last X days · N recorded"` subtitles, and smooth range animations (visibly rescales even with 1–2 nights recorded).
- [x] **All-4-Stage Sleep Percentages ([`SleepArchitectureView.swift`](../Sources/OpenRingUI/Views/SleepArchitectureView.swift), [`SleepViewModel.swift`](../Sources/OpenRingUI/ViewModels/SleepViewModel.swift)):** Added a 4-chip percentage summary strip (`Deep`, `REM`, `Light`, `Awake`) below the hypnogram plus tinted `%` capsule pills on all 4 Stage Breakdown rows (`stagePercentage(for:)` against `totalTimeInBedSeconds`).
- [x] **Overnight Data-Source Pill ([`OvernightSourceBadge.swift`](../Sources/OpenRingUI/Views/OvernightSourceBadge.swift)):** Added shared capsule pill with SF Symbols on both Readiness and Sleep distinguishing **`Raw Sensors`** (`waveform.path.ecg`) vs. **`Ring Burst`** (`checkmark.seal.fill`).
- [x] **Expanded Verification Gate:** **144 Swift Testing tests across 9 suites (`64/10/36/11/23`)** + **58 standalone `TestRunner` tests**, 0 errors/0 warnings on both Swift `6.1.2` and Swift `6.4.4`.

---

## Phase C — `v0.4` Phase 6B: Real On-Device Edge AI (`llama.cpp` `b13556` + Metal GPU + Qwen3) (COMPLETED — `9edc38d`, `DEC-025`)
*Replaces simulated-only coaching with genuine local Metal GPU inference and automatic `MockInferenceBackend` fallback.*

- [x] **Real `llama.cpp` (`b13556`) + Metal GPU Integration (`P0`, [`Package.swift`](../Package.swift), [`LlamaCppBackend.swift`](../Sources/OpenRingAI/Backend/LlamaCppBackend.swift)):**
  - Linked official `ggml-org/llama.cpp` `b13556` `llama.xcframework` (`ios-arm64` + `macos-arm64_x86_64`, verified SHA-256) behind `#if canImport(llama)` so both SwiftPM/Xcode (`isSimulated == false`) and standalone `swiftc` `TestRunner` compile cleanly with 0 warnings.
  - Implemented real Metal GPU decoding (`LLAMA_LOAD_MODE_MMAP`, `n_gpu_layers = 99`, `n_ctx = 2048`, `n_batch = 512`, `llama_batch_ext_*` + `llama_process`, Qwen3 non-thinking sampler `temp=0.6`/`top_p=0.9`/`top_k=40`/`min_p=0.05`, UTF-8-safe `llama_token_to_piece`, streaming `ThinkingTagStreamFilter`, GGUF magic validation, cooperative cancellation, and deterministic `llama_free`/`llama_model_free`).
- [x] **Mid-Stream Background Abort, Dynamic Runtime Switching & Fallback (`P0`, [`LLMInferenceService.swift`](../Sources/OpenRingAI/Service/LLMInferenceService.swift), [`PromptBuilder.swift`](../Sources/OpenRingAI/Prompt/PromptBuilder.swift)):**
  - Implemented zero-restart `configureActiveModel(descriptor:fileURL:)` and `subscribeRuntimeSnapshots()` switching cleanly between downloaded Qwen3 (`LlamaCppBackend`, lazy-loaded on foreground synthesis, cancelled & unloaded on background/memory warnings) and automatic `MockInferenceBackend` fallback when no `.gguf` is installed.
  - Added default Qwen3 ChatML `/no_think` format (`.qwen3NoThink`) + `stripThinkingTags(_:)` (retaining `.llama3` legacy support) while preserving all 7 `v4` `DailyEvaluationRecord` columns on commit.
- [x] **Curated Apache 2.0 Qwen3 Catalog, RAM Recommendation & Streaming SHA-256 Downloader (`P0`, `DEC-006` / `DEC-021` / `DEC-025`, [`EdgeModelCatalog.swift`](../Sources/OpenRingAI/Model/EdgeModelCatalog.swift), [`ModelDownloadManager.swift`](../Sources/OpenRingAI/Model/ModelDownloadManager.swift), [`EdgeAIManagerView.swift`](../Sources/OpenRingUI/Views/EdgeAIManagerView.swift), [`RecoveryCoachView.swift`](../Sources/OpenRingUI/Views/RecoveryCoachView.swift)):**
  - Explicit, user-triggered `URLSessionDownloadDelegate` download into `Application Support/openring/models/` (`isExcludedFromBackup = true`) with streaming 1 MB-chunked `CryptoKit.SHA256` verification and zero biometric egress.
  - Recommends by physical RAM (`ProcessInfo.processInfo.physicalMemory >= 7.5 GB`):
    - **Standard (`~2.50 GB`):** `Qwen3-4B-Q4_K_M.gguf` (Apache 2.0, `/no_think`) — recommended for **8 GB+ iPhones**.
    - **Compact (`~1.11 GB`):** `Qwen3-1.7B-Q4_K_M.gguf` (Apache 2.0, `/no_think`) — recommended for **4–6 GB iPhones**.
  - Wired `EdgeAIManagerView` under **Settings → Edge AI Engine** (showing `SHA-256 Verified` status & copyable 64-char pinned digests on every model card), decluttered `RecoveryCoachView` (single compact fallback card when simulated; clean `Metal GPU · Offline` card header when Qwen3 active) + structured icon-headed sections in `TypewriterTextCard.parseCoachingSections(from:)` + horizontal 4-tab swipe navigation in `MainTabView`, updated [`scripts/download_model.sh`](../scripts/download_model.sh) with `--compact`/`--standard` + SHA-256 verification, and removed `.github/workflows/ci.yml` in favor of local dual-toolchain & `ios-arm64` Xcode verification.
- [x] **Expanded Verification Gate (`v0.4`):** **152 Swift Testing tests across 9 suites (`64/10/36/16/26`)** + **58 standalone `TestRunner` tests**, 0 errors/0 warnings on both Swift `6.1.2` and Swift `6.4.4`.

---

## Phase C.1 — `v0.5`: Edge AI Profiling, Respiratory Rate, Structural Decoders & BLE Hardening (COMPLETED — `2156f87`, `DEC-026`)
*Closes pre-`v1.0` profiling, physiological telemetry, decoder coverage, BLE framing/provisioning, and Settings UX items.*

- [x] **Live Edge AI Performance Profiling & Indicator ([`InferencePerformanceMetrics.swift`](../Sources/OpenRingAI/Model/InferencePerformanceMetrics.swift), [`LLMInferenceService.swift`](../Sources/OpenRingAI/Service/LLMInferenceService.swift), [`TypewriterTextCard.swift`](../Sources/OpenRingUI/Components/TypewriterTextCard.swift), [`EdgeAIManagerView.swift`](../Sources/OpenRingUI/Views/EdgeAIManagerView.swift)):**
  - Sampled Darwin `TASK_VM_INFO` `phys_footprint` (`MACH_TASK_BASIC_INFO` fallback), TTFT ms, total duration (`< 5.0 s` target badge), tok/s, and baseline/peak/post-unload memory logged via `[EdgeAI Perf]` and streamed live to Recovery & Settings → Edge AI Engine.
- [x] **Pre-Night `priorEvaluation` EMA Prompt Alignment ([`DatabaseService.swift`](../Sources/OpenRingStorage/DatabaseService.swift), [`PromptBuilder.swift`](../Sources/OpenRingAI/Prompt/PromptBuilder.swift), [`LLMInferenceService.swift`](../Sources/OpenRingAI/Service/LLMInferenceService.swift)):**
  - Added `fetchPreviousDailyEvaluation(before:)` and passed uncontaminated pre-night `priorEvaluation` into `PromptBuilder` so RHR, HRV, and respiratory deltas match `computeReadinessContributors`.
- [x] **Nocturnal Respiratory Rate (`0x6A`) in Readiness Body Balance (`v5_respiratory_rate`, [`SyncCoordinator.swift`](../Sources/OpenRingStorage/SyncCoordinator.swift), [`DailyEvaluationEngine.swift`](../Sources/OpenRingStorage/DailyEvaluationEngine.swift), [`OpenRingApp.swift`](../Sources/OpenRingApp/OpenRingApp.swift)):**
  - Added idempotent `v5_respiratory_rate` SQLite columns, aggregated valid `0x6A` `8.0...28.0 brpm` medians into 14-day EMAs wired into `SignalProcessor.computeReadinessContributors`, preserved on AI save, and bumped `org.openring.rawReprocessVersion = 4` for automatic launch backfill.
- [x] **Six Structural Firmware Decoders (`0x49`/`0x4C`/`0x4F`/`0x44`/`0x6F`/`0x70`, [`EventPayloads.swift`](../Sources/OpenRingCore/Decoders/EventPayloads.swift), [`RingEvent.swift`](../Sources/OpenRingCore/Decoders/RingEvent.swift), [`Models.swift`](../Sources/OpenRingStorage/Models.swift)):**
  - Implemented slice-safe `SleepSummary1`, `SleepSummary2`, `SleepSummary3`, `RawIBIEvent` (`300...2000 ms`), and `SpO2Event` (`70...100%`) decoders and promoted all 6 tags to **Recognized** in `RawTagSummary`.
- [x] **Persistent `0x42` Clock Anchor & BLE Framing / `0x25` Provisioning Hardening ([`PacketReassemblyEngine.swift`](../Sources/OpenRingCore/Engine/PacketReassemblyEngine.swift), [`BLEEngine.swift`](../Sources/OpenRingCore/Engine/BLEEngine.swift), [`SyncCoordinator.swift`](../Sources/OpenRingStorage/SyncCoordinator.swift)):**
  - Persisted `(org.openring.lastClockAnchorRingDs, org.openring.lastClockAnchorUnixSec)` across restarts (cleared via `clearPersistedClockAnchor()` on reboot / Full Re-Sync), enforced `maxBufferBytes = 4096` + desync recovery (`desyncDropCount`), and gated `provisionAuthKey(0x24)` on the ring's `0x25` ACK with a `5.0 s` timeout and leak-proof continuation.
- [x] **Dedicated `AboutOpenRingView` Settings Sub-Page ([`AboutOpenRingView.swift`](../Sources/OpenRingUI/Views/AboutOpenRingView.swift), [`SettingsView.swift`](../Sources/OpenRingUI/Views/SettingsView.swift)):**
  - Extracted multi-row About OpenRing content into `AboutOpenRingView`, leaving top-level Settings with 5 clean rows (`Ring Connection`, `Edge AI Engine`, `Temperature Units`, `About OpenRing`, `Advanced Options`).
- [x] **Expanded Verification Gate (`v0.5`):** **167 Swift Testing tests across 9 suites (`71/10/40/18/28`)** + **58 standalone `TestRunner` tests**, 0 errors/0 warnings on both Swift `6.1.2` and Swift `6.4.4`.

---

## Phase C.2 — `v0.5.5`: Sleep/Readiness Stability, Live Ring Charging & Edge AI Model Dropdown (COMPLETED — `6928b88`)
- [x] **Readiness & Sleep Data Accuracy ([`SyncCoordinator.swift`](../Sources/OpenRingStorage/SyncCoordinator.swift), [`DatabaseService.swift`](../Sources/OpenRingStorage/DatabaseService.swift), [`OpenRingApp.swift`](../Sources/OpenRingApp/OpenRingApp.swift)):**
  - Rejected `< 15 min` / all-awake daytime heuristic clusters, prioritized `≥ 3h` primary sleep and hardware **Ring Burst (`sleep_`)** over `heuristic_sleep_` in `fetchLatestSleepEpisode()` & `fetchSleepEpisode(forDate:)`, inherited `0x6A` `averageRespiratoryRate` across app restarts when Ring Burst supersedes heuristic, and bumped `org.openring.rawReprocessVersion = 5` to purge stale fragments losslessly.
- [x] **Sleep Page UI Stability & Polish ([`SleepViewModel.swift`](../Sources/OpenRingUI/ViewModels/SleepViewModel.swift), [`SleepArchitectureView.swift`](../Sources/OpenRingUI/Views/SleepArchitectureView.swift), [`HypnogramChartView.swift`](../Sources/OpenRingUI/Components/HypnogramChartView.swift), [`ScoreGaugeView.swift`](../Sources/OpenRingUI/Components/ScoreGaugeView.swift), [`MainTabView.swift`](../Sources/OpenRingUI/Views/MainTabView.swift)):**
  - Made `SleepViewModel` reloads atomic with `loadGeneration` guard & deterministic `HypnogramEpoch` IDs (eliminating 3-phase flicker and olive-green gauge crossfade), fixed `ScoreGaugeView`'s 12 o'clock seam, added scroll-safe horizontal hypnogram scrubbing (`isScrubbing` + `0.25s` cooldown + left-edge pop-back guard) with fixed `28pt` header, replaced 11 `GeometryReader` bars with zero-flash `SleepProgressBarShape` capsules, and removed `"Firmware 0x5A"` clutter from the `Ring Burst` pill.
- [x] **Live Ring Charging Indicators (`0x0D`, [`BLEEngine.swift`](../Sources/OpenRingCore/Engine/BLEEngine.swift), [`ReadinessDashboardView.swift`](../Sources/OpenRingUI/Views/ReadinessDashboardView.swift), [`SettingsView.swift`](../Sources/OpenRingUI/Views/SettingsView.swift), [`RingConnectionView.swift`](../Sources/OpenRingUI/Views/RingConnectionView.swift)):**
  - Exposed `BLEEngine.isRingCharging` + `chargingStates` (reset on disconnect) and surfaced emerald `battery.100.bolt` + `XX% · Charging` badges on Readiness, top-level Settings, and Ring Connection.
- [x] **Edge AI Active Model Dropdown ([`EdgeAIManagerView.swift`](../Sources/OpenRingUI/Views/EdgeAIManagerView.swift)):**
  - Replaced static `"On-Device Metal GPU"` text with a native menu `Picker` (`Active Model`) switching live across downloaded Qwen3 models and `Simulated AI (Fallback)`, and removed the redundant bottom fallback section.
- [x] **Expanded Verification Gate (`v0.5.5`):** **174 Swift Testing tests across 9 suites (`72/10/43/18/31`)** + **58 standalone `TestRunner` tests**, 0 errors/0 warnings on both Swift `6.1.2` and Swift `6.4.4`.

---

## Phase C.3 — `v0.6`: Morning-to-Burst Alignment, Edge AI Memory Protection & UI Polish (COMPLETED — `ebcab70`, `DEC-028`)

- [x] **Tighter Morning-vs-Afternoon Score Alignment (`open_oura` / `ecore` inspired, [`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift), [`SyncCoordinator.swift`](../Sources/OpenRingStorage/SyncCoordinator.swift), [`DailyEvaluationEngine.swift`](../Sources/OpenRingStorage/DailyEvaluationEngine.swift)):**
  - Replaced fixed `±5%` HR heuristic bands with `SignalProcessor.classifyNocturnalSleepStages(epochs:)` (within-night HR percentiles `p18/p25/p28/p50/p70/p78/p92`, circadian Deep/REM timing bias, optional HRV confirmation, and 3-epoch interior temporal smoothing).
  - Added stillness-gated nocturnal vital aggregation (`SignalProcessor.aggregateNocturnalVitals`, excluding `motionIntensity > 0.30` awake spikes when calm samples exist) and bumped `org.openring.rawReprocessVersion = 6`.
- [x] **Edge AI Memory-Warning Protection & `increased-memory-limit` Entitlement ([`OpenRing.entitlements`](../Sources/OpenRingApp/OpenRing.entitlements), [`OpenRingApp.swift`](../Sources/OpenRingApp/OpenRingApp.swift), [`LLMInferenceService.swift`](../Sources/OpenRingAI/Service/LLMInferenceService.swift), [`CoachViewModel.swift`](../Sources/OpenRingUI/ViewModels/CoachViewModel.swift)):**
  - Pulled `com.apple.developer.kernel.increased-memory-limit` (`true`) forward from `v1.0` for 8 GB+ iPhones running `Qwen3-4B`.
  - Wired `InferenceInterruptionReason.memoryWarning` on `UIApplication.didReceiveMemoryWarningNotification` → `LLMInferenceService.unloadModel(reason: .memoryWarning)` so interrupted runs surface a clear user-facing notice and restore previous coaching instead of leaving a broken 1-word partial.
- [x] **Stale-Coaching Detection After Afternoon Ring Burst (`v6_ai_synthesis_metadata`, [`DatabaseService.swift`](../Sources/OpenRingStorage/DatabaseService.swift), [`Models.swift`](../Sources/OpenRingStorage/Models.swift), [`CoachViewModel.swift`](../Sources/OpenRingUI/ViewModels/CoachViewModel.swift), [`RecoveryCoachView.swift`](../Sources/OpenRingUI/Views/RecoveryCoachView.swift)):**
  - Persisted `ai_synthesis_generated_at` and `ai_synthesis_source` (`"raw_sensors"` vs `"ring_burst"`) on `daily_evaluations`, surfacing an **"Updated Ring Burst Data Available"** banner on Recovery whenever afternoon Ring Burst supersedes morning Raw Sensors coaching.
- [x] **Morning/Afternoon Screen-Recording UI & Polish Fixes ([`MainTabView.swift`](../Sources/OpenRingUI/Views/MainTabView.swift), [`SleepViewModel.swift`](../Sources/OpenRingUI/ViewModels/SleepViewModel.swift), [`TypewriterTextCard.swift`](../Sources/OpenRingUI/Components/TypewriterTextCard.swift), [`SettingsView.swift`](../Sources/OpenRingUI/Views/SettingsView.swift), [`ReadinessDashboardView.swift`](../Sources/OpenRingUI/Views/ReadinessDashboardView.swift)):**
  - Passed `event.evaluationDate` into `sleepVM.refresh(for:)` and pinned older dates only when `hasExplicitDateSelection == true` so Sleep auto-advances to newly synced dates.
  - Added a clean `"Loading Qwen3 onto Metal GPU..."` warming state inside `TypewriterTextCard` when `sections.isEmpty && isStreaming`.
  - Removed the outer `withAnimation` around `navigationModel.selectedTab` in `tabSwipeGesture` so iOS 26 Liquid Glass tab bar highlights stay locked in sync during swipes.
  - Switched Settings' `About OpenRing` subtitle to `.caption2` + `.minimumScaleFactor(0.85)` so `"Zero-Telemetry Biometric Air-Gap"` never truncates, and added `.monospacedDigit()` on Readiness's `Syncing XX%` pill.

---

## Phase C.4 — `v0.7`: Daily Steps Counter (CURRENT BUILD — `0.7.0`, build `13`, Ready for Hardware Testing, `DEC-022`, `DEC-027`, `DEC-029`)
*Pulled forward from `v2.0` to bring daily step and activity visibility ahead of `v1.0` (verified against real physical Gen 3 `fw 2.10.4` captures & [`Th0rgal/open_oura`](https://github.com/Th0rgal/open_oura) `docs/native-decoder.md`).*

- [x] **Calibrated Activity & Motion Decoders + Activity DSP (`OpenRingCore`, [`EventPayloads.swift`](../Sources/OpenRingCore/Decoders/EventPayloads.swift), [`RingEvent.swift`](../Sources/OpenRingCore/Decoders/RingEvent.swift), [`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift)):**
  - Decoded `0x50` (`activity_info` → `ActivityInfoEvent` + `ActivitySample`, calibrated against 6-day physical Gen 3 `fw 2.10.4` wear: `b >= 50` 2-byte `(steps, met)` active pairs, `9...49` quiet MET / `0` steps, `< 9` mode header skip; `7,230` vs. `6,937` iPhone Fitness steps on Dec 23 and `1,088` steps / `7.9` peak MET on captured 25B walk), tightened `0x47` (`motion_event` → `MotionEvent` conservative 30s fallback), and `0x6B` (`motion_period` → `MotionPeriod`) with slice-safe parsing and `.motion` fallback preserved.
  - Added `ActivityIntensityZone` (`.inactive`/`.low`/`.medium`/`.high`), `decodeMetByte`, `classifyActivityZone`, `estimateStepsFromMet` (`0` below `1.5 MET`), `estimateDistanceMeters` (`0.762 m` stride), and `estimateActiveCalories` (ACSM active kcal above rest).
- [x] **Local SQLite `v7_activity_steps` Storage, Day-Level Precedence & Launch Auto-Heal (`OpenRingStorage`, `OpenRingApp`, [`Models.swift`](../Sources/OpenRingStorage/Models.swift), [`DatabaseService.swift`](../Sources/OpenRingStorage/DatabaseService.swift), [`SyncCoordinator.swift`](../Sources/OpenRingStorage/SyncCoordinator.swift), [`OpenRingApp.swift`](../Sources/OpenRingApp/OpenRingApp.swift)):**
  - Promoted `0x50` to **Recognized** in `RawTagSummary`, added `ActivityIntervalRecord`, `DailyActivitySummary` (24-bin `hourlySteps`, `goalProgress`, zone minutes, `usesActivityMetPackets`), `DatabaseStats.activityCount`, `RawReprocessSummary.activityIntervalsUpdated`, and `deleteAllActivityIntervals()`.
  - Added idempotent migration `v7_activity_steps` (`activity_intervals` + `idx_activity_ts`) with per-minute `ON CONFLICT` and **day-level `activity_0x50` precedence** over `motion_0x47` (eliminating overnight/gap motion noise on `0x50` days), 1-minute binning & 30s coalescing in `SyncCoordinator`, and full purge-and-rebuild auto-heal via `org.openring.rawReprocessVersion = 8` (preserving zero Readiness step penalty per `DEC-024`).
- [x] **Recovery AI Prompt Activity Load (`OpenRingAI`, [`PromptBuilder.swift`](../Sources/OpenRingAI/Prompt/PromptBuilder.swift), [`LLMInferenceService.swift`](../Sources/OpenRingAI/Service/LLMInferenceService.swift)):**
  - Injected optional **Yesterday's Steps & Distance** (`mi`/`km` synced with `°F`/`°C`), **Yesterday's Active Burn** (kcal + Med/High minutes), and non-trivial **Today's Activity So Far** (`>= 500` steps or `>= 50` kcal) into the coaching Biometric Status Table to enrich the *Actionable Recovery Protocol*.
- [x] **Readiness Steps UI, Clipped Multi-Day Steps Trend, Configurable Goal & Data Export (`OpenRingUI`, [`DailyStepsCard.swift`](../Sources/OpenRingUI/Components/DailyStepsCard.swift), [`DashboardViewModel.swift`](../Sources/OpenRingUI/ViewModels/DashboardViewModel.swift), [`ReadinessDashboardView.swift`](../Sources/OpenRingUI/Views/ReadinessDashboardView.swift), [`TrendChartsView.swift`](../Sources/OpenRingUI/Components/TrendChartsView.swift), [`SettingsView.swift`](../Sources/OpenRingUI/Views/SettingsView.swift), [`AdvancedSettingsView.swift`](../Sources/OpenRingUI/Views/AdvancedSettingsView.swift)):**
  - Built [`DailyStepsCard.swift`](../Sources/OpenRingUI/Components/DailyStepsCard.swift) (monospaced steps, zero-`GeometryReader` `StepsProgressBarShape`, `mi`/`km` distance synced with `°F`/`°C`, Active Minutes, Active Burn kcal, 24-hour `BarMark` distribution, `"Ring Activity"` vs. `"Motion Est."` badge, intensity footer, VoiceOver) rendered on Readiness in both evaluated and daytime-only states + **Daily Steps** bar chart inside [`TrendChartsView.swift`](../Sources/OpenRingUI/Components/TrendChartsView.swift) (`+1 day` `barWindowDomain`, `.clipped()` plot area, compact `k` Y-axis labels, and dashed goal `RuleMark`).
  - Added `DailyStepGoalPreference` (`4,000`–`20,000`, default `8,000`) under **Settings → Preferences**, **Activity Intervals** count and **Activity & Steps** CSV/JSON export under **Settings → Advanced Options**, and bumped app version to **`0.7.0` / `v0.7`** (build `13`).
- [ ] **Final Verification & Hardware Sign-Off:** Confirm full dual-toolchain `swift test` (**191/191** across 9 suites: `77/10/47/21/36`) + `58/58` `TestRunner` + physical iPhone Gen 3 sync re-validation before committing and tagging `v0.7`.

---

## Phase C.5 — `v0.8`: 5th Tab — Workout Tracking (COMPLETED — `0.8.0`, build `16`, `DEC-018`, `DEC-027`, `DEC-032`)
*Hardware-verified on physical Oura Ring Gen 3 (`fw 2.10.4` / `api 1.18.0`) via Gate 0 `0x22` diagnostic probe and live walking workouts.*

- [x] **Live Exercise HR Streaming (`0x22` / `0x73` / `0x74`, `OpenRingCore`, `OpenRingMock`):** Verified `2f 03 22 03 02` start / `2f 03 22 03 00` guaranteed LED-off stop, decoded paired `0x73` PPG+ACM FFT peaks & `0x74` motion intensity, added motion- & harmonic-canceling `EhrSpectralTracker`, 5-zone Tanaka HR & Karvonen kcal DSP, 6s cursor-isolated micro-polling with `0x10` mutual exclusion & reconnect re-arming, 4h LED safety cap, and `OuraRingMock` live `0x73` simulation.
- [x] **Workout Session Persistence & AI Context (`OpenRingStorage`, `OpenRingAI`):** Shipped additive SQLite WAL migration `v9_workout_sessions` (`workout_sessions` + `workout_hr_samples` `ON DELETE CASCADE`, non-cascading 15s checkpoints, relaunch recovery, reprocess isolation, `DatabaseStats.workoutCount`, `0x73`/`0x74` promoted to Recognized), compact 1-line `PromptBuilder` workout context preserving `DEC-031` KV cache, active-workout Metal preload suppression, and `openring-workouts.csv`/`.json` exports.
- [x] **Dedicated 5th Tab UI & Age / 5-Zone Preferences (`OpenRingUI`, `OpenRingApp`):** Shipped 5-tab bar (`Readiness | Sleep | Workouts | Recovery | Settings`), hoisted `WorkoutViewModel` with live return banner, swipe-safe dropdown activity selector (8 ring-safe types), opt-in Keep Screen Awake toggle, `WorkoutLiveCard`, `WorkoutDetailSheet`, reusable graphical mini-calendar `DateNavigationHeader`, and inline **Age** + **Heart Rate Zones** view (Tanaka Max HR + manual override + 5 standard zones) in **Settings → Preferences**.

---

## Phase C.6 — `v0.9`: Remaining Gen 3 `.raw` Decoders, Overnight SpO2 & Daytime Stress (COMPLETED — `0.9.0`, build `17`, `DEC-028`, `DEC-033`)
*Hardware-verified on physical Oura Ring Gen 3 (`fw 2.10.4` / `api 1.18.0`) — opt-in `0x04` Overnight SpO2 (`2f 03 22 04 01` → `Automatic`) & `0x0B` Real Steps (`0x7E`/`0x7F` 28-byte ML vectors identified).*

- [x] **Remaining Gen 3 `.raw` Tags & Feature Queries (`OpenRingCore`, `OpenRingMock`):** Upgraded multi-sample `0x6F`/`0x70` SpO2 decoder, added `0x77` (`SpO2DCEvent`), `0x6C` (`FeatureSessionEvent`), `0x43`/`0x45`/`0x61` (`RingDebugEvent` with ASCII), `0x4A` (`PPGAmplitudeEvent`), `0x5C` (`SleepSessionMetaEvent`), and `0x6D` (`SignedSensorBlockEvent`, 9B/13B); added `OuraFeatureId` (`0x02`/`0x03`/`0x04`/`0x0B`/`0x0D`) & auth-gated/workout-excluded `queryFeatureStatus` / `queryAllFeatureStatuses` / `setFeatureMode`; labeled `0x7E`/`0x7F` in `RawTagSummary` as `real_steps_features_1/2 (raw)`.
- [x] **Overnight SpO2 (`0x6F`/`0x70`) & Daytime Stress (`OpenRingStorage`, `OpenRingAI`, `OpenRingUI`):** Shipped SQLite WAL migration `v10_spo2_and_stress` (`spo2_samples`, nullable SpO2 columns, `rawReprocessVersion = 10`, zero `DEC-024` Readiness penalty), strictly non-diagnostic (`DEC-005`) `computeSpO2Summary` + `OvernightSpO2Card` on Sleep (with 2-line empty state & 1-tap Ring Features link), stillness-gated 15-min `computeDaytimeStress` + `DaytimeStressCard` & multi-day **Daytime Stress (`Restored` vs `Stressed`)** chart on Readiness, opt-in **Overnight SpO2 Sensing (`0x04`)** toggle in `RingConnectionView`, compact SpO2/Stress Recovery AI context preserving `DEC-031` KV cache, and SpO2/Stress CSV & JSON exports.

---

## Phase D — `v1.0` Production Hardening, Background Sync & Sideload Release (COMPLETED — `1.0.0`, build `18`, `DEC-034`)
*Closes all Phase 8 NFR, security, and open-source sideload release gates (App Store submission metadata deferred to `v2.0`).*

- [x] **Full `willRestoreState` Background BLE Sync (`P1`, `FR-BLE-02`):**
  - Completed `OpenRingAppDelegate` + `BLECentralBridge.willRestoreState` → `BLEEngine.handleWillRestoreState` handoff for `.connected`/`.connecting`/`.disconnected` peripherals with bounded 25 s incremental drain, `UIBackgroundTaskIdentifier` expiration handling, WAL checkpointing, foreground-only Metal gating (`30–60 MB` background RAM), and `BackgroundSyncTelemetry` diagnostics in **Advanced Options**.
- [x] **Native Apple Encryption at Rest & Scale Verification (`P0`, `FR-DAT-01`, `DEC-021`, `DEC-034`):**
  - Enabled native Apple hardware AES-256 encryption via **`SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION`** + `FileProtectionType.completeUntilFirstUserAuthentication` on `openring/`, `.sqlite`, `-wal`, and `-shm` ([`DatabaseService.swift`](../Sources/OpenRingStorage/DatabaseService.swift)) — matching Keychain `AfterFirstUnlockThisDeviceOnly` for locked-screen background BLE sync reliability.
  - Verified the automated **100,000-sample on-disk WAL scale benchmark** (`< 250 MB/yr` budget, `< 50 ms` 30-day range queries) in [`DatabaseServiceTests.swift`](../Tests/OpenRingStorageTests/DatabaseServiceTests.swift).
- [x] **Sideload `v1.0` Packaging, App Icon & Zero-Telemetry Audit (`P0`, `DEC-021`, `DEC-034`):**
  - Added `Sources/OpenRingApp/Assets.xcassets` (`1024×1024` custom brushed-titanium & emerald-cyan biometric pulse `AppIcon` + `#0D1117` `UILaunchScreen`), switched [`Info.plist`](../Sources/OpenRingApp/Info.plist) to `$(MARKETING_VERSION)` / `$(CURRENT_PROJECT_VERSION)` (`1.0.0` / `18`), and moved personal `DEVELOPMENT_TEAM` into gitignored `Config/LocalSigning.xcconfig` via `Config/OpenRing.xcconfig`.
  - Completed the biometric zero-egress, `DEC-005` wellness copy, and `DEC-014` GPLv3 audit with automated static verification in [`OpenRingUITests.swift`](../Tests/OpenRingUITests/OpenRingUITests.swift), published [`SECURITY_AND_PRIVACY_AUDIT.md`](SECURITY_AND_PRIVACY_AUDIT.md), and updated `SettingsViewModel.zeroNetworkVerified = true`.

---

## Phase E — `v2.0` Post-1.0 Roadmap (PLANNED — NEXT UP, `DEC-001`, `DEC-004`, `DEC-012`, `DEC-021`, `DEC-027`)
- [ ] **Opt-In Same-Tier Model Updater:** Enhance the in-app `.gguf` downloader to check for and update to a newer similarly-sized model (`~2.5 GB` Standard or `~1.1 GB` Compact tier) when available (opt-in user-triggered, pinned SHA-256, zero biometric egress).
- [ ] **Custom Model Import:** User-swappable custom GGUF models via iOS Files app (`Gemma-2-2B-IT`, future edge models).
- [ ] **Distribution & Platforms:** Optional Apple App Store submission (`PrivacyInfo.xcprivacy`, `ITSAppUsesNonExemptEncryption`, App Store 1.4.1 review), iPad adaptive `NavigationSplitView` / macOS companion build, and Android native port.

---

## Phase F — `v3.0` Ecosystem Integrations & Hardware Expansion (`DEC-022`, `DEC-027`)
- [ ] **Write to Apple Health (HealthKit):** Opt-in local on-device write of sleep stages, resting heart rate (RHR), HRV (rMSSD), nocturnal skin temperature, and daily steps directly to iOS HealthKit with zero cloud egress.
- [ ] **Oura Ring Gen 4 & Gen 5 Support (References: [`Th0rgal/open_oura`](https://github.com/Th0rgal/open_oura) & [`adhikary97/RingScope`](https://github.com/adhikary97/RingScope)):**
  - Extend OpenRing's BLE and decoder stack to support **Oura Ring Gen 4 and Gen 5** alongside Gen 3, referencing [`Th0rgal/open_oura`](https://github.com/Th0rgal/open_oura) (Gen 3/4/5 reverse-engineered BLE protocol, event decoders, and local analysis algorithms) and [`adhikary97/RingScope`](https://github.com/adhikary97/RingScope) (SwiftUI/CoreBluetooth iOS Gen 4 reference client).
  - **Implementation & Testing Plan (No Maintainer Gen 4/5 Hardware Yet):**
    1. **Hardware Generation Adapter (Unified Gen 3/4/5 Seam):** Modeled on [`Th0rgal/open_oura`](https://github.com/Th0rgal/open_oura)'s single-crate `oura-protocol` framing/event abstraction, isolate Gen 3 vs. Gen 4 vs. Gen 5 auth/command/packet differences behind a clean `RingProtocolProfile` / firmware-version detection layer so Gen 3 stability is never regressed.
    2. **Clean-Room & License Hygiene:** Implement Gen 4/5 protocol mappings clean-room and verify upstream license compatibility before any direct code reuse so OpenRing's **GPLv3 + Apple App Store & Google Play Exception** (`DEC-014`) remains strictly intact.
    3. **Mock & Community Verification Gate:** Validate with deterministic unit tests + dedicated Gen 4/5 `OuraRingMock` profiles, ship behind an explicit `"Experimental (Gen 4/5)"` badge initially, and graduate only after community physical Gen 4/5 hardware captures confirm end-to-end reliability.

---

## Locked-In Architectural & Product Decisions (`DEC-021` – `DEC-034` / Amended `DEC-006`)

| Area | Locked-In Decision |
|---|---|
| **Scoring Calibration (`v0.3.2`, `DEC-024`)** | **Implemented (`v0.3.2`):** Upgraded Sleep Score (7 contributors: Total Sleep, Efficiency, Deep, REM, Latency U-curve, Timing midpoint, Restfulness) and Readiness (3 pillars: Recovery Index 6-hour rule, `±2.5 bpm` RHR deadband, two-sided `±0.50 °C` temp symmetry, dual-window 14d/60d slow EMA baselines, `85/70/60` `ScoreTier`), `0x58` decoder, `v4_dec024_scoring_v2` migration, and contributor cards ([`Math_Logic.md`](Math_Logic.md)). |
| **Edge AI Model Delivery & RAM Tiers (`v0.4`, `DEC-025`)** | **Implemented (`v0.4`, amends `DEC-004`/`DEC-012`/`DEC-021`):** Official `ggml-org/llama.cpp` `b13556` `llama.xcframework` (Metal GPU) + explicit, user-triggered HTTPS `.gguf` download only (`Application Support/openring/models/`, `isExcludedFromBackup = true`, streaming 1 MB-chunked `CryptoKit.SHA256`, zero biometric egress). Recommends Apache 2.0 **Standard (`~2.50 GB` `Qwen3-4B-Q4_K_M`, 8 GB+ iPhones)** or **Compact (`~1.11 GB` `Qwen3-1.7B-Q4_K_M`, 4–6 GB iPhones)** in `/no_think` mode via `ProcessInfo.physicalMemory`, with automatic `MockInferenceBackend` fallback when no model is installed. |
| **Daily Steps Counter (`v0.7`, `DEC-029`)** | **Implemented (`v0.7` — Build 13, Ready for Hardware Testing):** Calibrated Gen 3 `fw 2.10.4` `0x50` active-pair (`b >= 50` steps+MET, `7,230` vs. `6,937` iPhone Fitness on Dec 23), tightened `0x47` motion fallback, and `0x6B` motion periods into SQLite `v7_activity_steps` (`activity_intervals`, day-level `0x50` > `0x47` precedence, `rawReprocessVersion = 8` purge-and-rebuild), Recovery AI prompt activity load, Readiness `DailyStepsCard` (24h chart + clipped multi-day trend), Daily Step Goal, and CSV/JSON export — with zero Readiness step penalty (`DEC-024`). |
| **Pre-`v1.0` Workouts & Gen 3 Expansion (`v0.8` – `v0.9`, `DEC-027` / `DEC-028` / `DEC-032` / `DEC-033`)** | **Completed (`v0.8` & `v0.9`):** **`v0.8`** 5th Tab — Workout Tracking (`0x22`/`0x73`/`0x74` live Exercise HR, `v9_workout_sessions`, Age + 5 HR Zones), and **`v0.9`** Remaining Gen 3 `.raw` Decoders (`0x43`/`0x45`/`0x4A`/`0x5C`/`0x61`/`0x6C`/`0x6D`/`0x77`, `0x7E`/`0x7F` labeled), Overnight SpO2 (`0x6F`/`0x70`, opt-in `0x04` toggle) & stillness-gated Daytime Stress + multi-day chart. |
| **`v2.0` Model Updater** | Enhance the in-app downloader in **`v2.0`** to discover and update to a newer similarly-sized model (`~2.5 GB` Standard or `~1.1 GB` Compact tier) when available (opt-in, pinned SHA-256, zero biometric egress). |
| **Gen 4 & Gen 5 Hardware Support (`v3.0`, `DEC-027`)** | **Planned (`v3.0`, ref. [`Th0rgal/open_oura`](https://github.com/Th0rgal/open_oura) & [`adhikary97/RingScope`](https://github.com/adhikary97/RingScope)):** Clean-room `RingProtocolProfile` adapter for Gen 4 & Gen 5 preserving GPLv3 + App Store Exception (`DEC-014`), verified via unit tests, Gen 4/5 `OuraRingMock` profiles, and community hardware testing before removing the experimental badge. |
| **SQLite Encryption at Rest (`v1.0`, `DEC-034`)** | **Implemented (`v1.0`):** Native Apple **`SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION`** + `FileProtectionType.completeUntilFirstUserAuthentication` (hardware AES-256, zero external deps per `DEC-015`, matches Keychain `AfterFirstUnlockThisDeviceOnly` for locked-screen `willRestoreState` background sync). |
| **Ring Flash Sync Strategy** | Keep `v0.2`'s **non-destructive client-side incremental cursor** (`UserDefaults` per-page checkpoint + `0x13` reboot guard) in `v1.0`; do not mutate/clear ring flash pointers. |
| **`v1.0` Distribution & Branding** | Target **open-source Xcode sideload** for `v1.0` (App Store submission deferred post-`v1.0`), **with `Assets.xcassets` + 1024×1024 `AppIcon`**. |
| **Settings UX** | Decluttered **Tab 4: Settings** (5 top-level rows: `Ring Connection` [`RingConnectionView`], `Edge AI Engine` [`EdgeAIManagerView`], `Temperature Units` [`°F`/`°C`], `About OpenRing` [`AboutOpenRingView`], and `Advanced Options` [`AdvancedSettingsView`]) — **implemented across Phase B – `v0.5.5`**. |
