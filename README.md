# OpenRing

> **An offline-first, zero-telemetry, local-first iOS client for Oura Ring hardware (primarily Gen 3).**

OpenRing restores device sovereignty by establishing an offline bridge directly between the Oura ring’s local flash memory and your Apple device. It circumvents mandatory cloud accounts and recurring subscription paywalls, running entirely on-device with zero network APIs in code, native digital signal processing (DSP), local SQLite WAL persistence, and a local-first Edge AI recovery coach architecture.

> [!NOTE]
> **Current Release ([`v0.3.1.1`](https://github.com/AMathur20/OpenRing/releases/tag/v0.3.1.1) / `0.3.1.1`, build `6`):** Cracks real **Oura Ring Gen 3** (`oura_A038F8A7331B`, fw `2.10.4` / api `1.18.0` / boot `1.0.1` / bt `5.0.12`) post-wake **`0x5A` (`sleep_phase_data`) MSB-first 30-second chunk hypnograms** anchored by **`0x76` (`bedtime_period`)** (fixing the `88h 40m` noon-anchor duration explosion), adds the `|diff| <= 300 ms` adjacent-beat artifact filter to `0x80` daytime IBI (fixing the `589 ms` HRV spike), runs a lossless `v2` launch auto-heal reprocess (`org.openring.rawReprocessVersion = 2`) preserving AI syntheses, and extracts hardware controls into a dedicated **`RingConnectionView`** sub-page in Settings — passing **131 Swift Testing tests (`59/10/33/10/19`) + 58 `TestRunner` tests** with **0 errors / 0 warnings on both Apple CLT Swift `6.1.2` (Xcode 16) and Xcode 27.3 Swift `6.4.4`**. See [`RELEASE_v0.3.1.1.md`](RELEASE_v0.3.1.1.md) and [`ROADMAP.md`](ROADMAP.md). **Next up (`v0.4`):** Phase 6B real `llama.cpp` + Metal GPU with opt-in RAM-recommended `.gguf` downloader, followed by **`v1.0`** (Production Sideload Release), **`v2.0`** (Model Updater, Daily Steps Counter, Workouts), and **`v3.0`** (Write to Apple Health / HealthKit). **No `.gguf` download is required to build or run in Xcode.**

---

## Architectural Invariants & Core Pillars

| Dimension | Architectural Decision | Core Rationale & Current `v0.3.1.1` Posture |
| :--- | :--- | :--- |
| **Data Sovereignty** | Zero-Telemetry Biometric Air-Gap | Zero analytics, cloud accounts, or biometric network egress ever (`DEC-006` amended by `DEC-021`). Phase 6B adds only an explicit, user-triggered, SHA-256-verified in-app `.gguf` model downloader; biometric zero-egress audit runs in Phase 8. |
| **Primary Platform** | Native iOS (Swift 6 & SwiftUI) | Direct access to CoreBluetooth, Keychain (`SecItem*`), Apple `Accelerate` (`vDSP`), native `libsqlite3`, and future Metal GPU inference (`DEC-001`, `DEC-018`). |
| **Concurrency Model** | Swift 6 Isolated Actors | Compiler-enforced data-race freedom (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`) across BLE ingestion, SQLite persistence, diagnostics, and AI inference (`DEC-003`). |
| **Local Persistence** | Native `libsqlite3` in WAL Mode | Zero third-party dependencies (`DEC-015`). Thread-safe WAL mode with `v1` + `v2` + `v3_storage_hardening` migrations (raw dedupe/pruning, composite index), 64-event micro-batched streaming commits, sub-millisecond (`0.72 ms`) 30-day range queries, and planned native `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` encryption (`DEC-021`). |
| **Biometric Decoding** | Lossless Raw + Hardware/Heuristic Staging | Persists every raw BLE frame in `raw_ingestion_log` (with chunked lossless `v2` `reprocessStoredRawPackets()`), anchors ring deciseconds via `0x42` & bedtimes via `0x76`, decodes Gen 3 `0x5A` MSB-first 30s hardware hypnograms + `0x6A`/`0x72`/`0x60`/`0x75` + `0x80` (`|diff| <= 300 ms`), and falls back to calibrated 4-stage heuristic staging when hardware stages are absent (`DEC-022`, `DEC-023`). |
| **Edge AI Engine** | Dual-Backend (`Mock` Now / `llama.cpp` Phase 6B) | **`v0.3.1.1`** runs `MockInferenceBackend` (`simulated-mock-v0.1`), explicitly labeled `"Simulated AI (Mock Backend — On-Device llama.cpp Deferred)"` in the UI (`DEC-017`, `DEC-019`). **`v0.4` (Phase 6B)** adds real `llama.cpp` + Metal GPU with an opt-in, SHA-256-verified in-app downloader recommending **Standard (`~2.02 GB` `Llama-3.2-3B`)** for 8 GB+ iPhones or **Compact (`~0.80 GB` `Llama-3.2-1B`)** for 4–6 GB iPhones (`DEC-021`). |
| **Regulatory Stance** | Functional Wellness / Recovery Framing | Strictly sports physiology and sleep hygiene (<140 words, 3 paragraphs, FDA SaMD disclaimer) to maintain non-diagnostic posture and App Store 1.4.1 compliance (`DEC-005`). |

---

## Current Status & Phased Roadmap

We execute development in structured, test-verified phases tracked in [`Implementation Plan.md`](Implementation%20Plan.md):

```
[Phase 1: Specs & Protocol Discovery]                         ──► [COMPLETED]
[v0.1-testable (T1–T4): Initial Testable Milestone]           ──► [COMPLETED (tag v0.1-testable @ c3b9226)]
[v0.2-testable (T5 Daytime): Gen 3 Odd Tags & Fast Sync]      ──► [COMPLETED (tag v0.2-testable @ e3f3a7a)]
[v0.3 (Phase A + B): Hardening, Core UX, Storage & CI]        ──► [COMPLETED (tag v0.3 @ 689b76c)]
[v0.3.1: Gen 3 Overnight Decoders, Heuristic Sleep & AutoSync]──► [COMPLETED (tag v0.3.1 @ 36ab9d4)]
[v0.3.1.1: 0x5A MSB-First 30s + 0x76 Anchor, 0x80 Fix & UX]   ──► [COMPLETED — CURRENT RELEASE (0.3.1.1, 131 + 58 tests)]
[v0.4 (Phase 6B): Real llama.cpp + Metal & Opt-In Downloader] ──► [NEXT UP]
[v1.0 (Phase 8): Background Sync, Encryption & Sideload]      ──► [DEFERRED POST-v0.4]
[v2.0: Model Updater, Daily Steps Counter, Workouts & Android]──► [FUTURE]
[v3.0: Write to Apple Health (HealthKit, Opt-In Local Only)]  ──► [FUTURE]
```

### ✅ Phase 1: Protocol Discovery & Clarifications (Completed)
* Reverse-engineered proprietary Oura BLE protocol from decompiled ring firmware (`libringeventparser.so` via `Th0rgal/open_oura`).
* Verified Nordic GATT UUIDs: Service `98ed0001`, Write `98ed0002`, Notify `98ed0003` (`DEC-009`).
* Confirmed App-Level Auth Handshake: **AES-128 / ECB mode with PKCS#7 padding** over a 15-byte challenge nonce and a 16-byte shared key, plus factory-reset key provisioning (`Packet 0x24` → ACK `0x25`).
* Verified on-device Gen 3 `fw 2.10.4` sleep staging (`0x5A` 14-byte MSB-first 30-second chunks anchored by `0x76` `bedtime_period`, alongside legacy `0x4B`/`0x4E`, `DEC-010`, `DEC-011`, `DEC-023`), complemented by calibrated overnight heuristic sleep synthesis (`0x6A`/`0x72`/`0x5D`/`0x75`, `DEC-022`).
* Recorded all **23 accepted Architecture Decision Records (`DEC-001`–`DEC-023`)** in [`Decisions Log.md`](Decisions%20Log.md).

### ✅ Immediate Track T1–T4 (`v0.1-testable`) & Phases 2–5, 6A, 7 (Completed)
* **T1 — Green Swift 6 Builds & Automated Tests:**
  * Resolved Swift 6 strict concurrency (`-swift-version 6`, `0 errors / 0 warnings`), fixed `Package.swift` dependencies and `Tests/OpenRingUITests`, updated `OpenRing.xcodeproj` to `SWIFT_VERSION = 6.0` with all 5 SwiftPM test targets in `OpenRing.xcscheme`, and removed the mandatory `.gguf` Copy Bundle Resources build dependency.
  * Expanded and verified **131 Swift Testing tests across 5 SwiftPM test targets (9 suites)** plus **58 standalone `TestRunner` tests** (`0` failures on **both** Apple CLT Swift `6.1.2` / Xcode 16 and Xcode 27.3 / Swift `6.4.4`).
* **T2 — End-to-End BLE, Dual Key Flows & Diagnostics:**
  * Hardened `BLEEngine` (`await bleEngine.start()` on launch, `NSLock`-guarded peripheral map, race-free characteristic readiness gating, local-timezone `0x12` clock sync, 15s scan timeout, `0x0C`→`0x0D` / `0x08`→`0x09` + GATT `0x180F`/`0x180A` telemetry, paginated `0x10`→`0x11` history sync).
  * Added `KeychainAuthKeyStore` (`SecItem*`) for persistent 16-byte AES-128 keys supporting both **pre-paired hex key import** and **factory-reset `0x24` provisioning**.
  * Added `DiagnosticLogger` (offline ring-buffered actor) and the in-app **"View Local Diagnostic Logs & Raw Packets"** inspector (`RawTagSummary` recognizing decoded vs. `.raw` tags, including Gen 3 debug/BLE tags `0x43`, `0x45`, `0x5B`, `0x61`).
  * Upgraded `OuraRingMock` with MTU-safe FIFO notification chunking (`peripheralManagerIsReady`), authenticated `0x10` gating, real Gen 3 odd response opcodes (`0x0D`/`0x09` 18B/`0x11` `bytesLeft`/`0x13`/`0x25`), and a **190-event** today-anchored night stream (`1` `0x42`, `84` `0x5D`, `84` `0x46`, `21` four-stage-per-byte `0x4B` = 84 realistic epochs).
* **T3 — Accurate Sync, Evaluation & UI Bindings:**
  * Anchored `0x42` ring decisecond timestamps (`anchoredTimestampMs` + host wall-clock fallback) so synced records map to current dates (never 1970/1975).
  * Added `v2_testable_columns` SQLite migration (`temperatureBaseline` on `daily_evaluations`, `sleepStagesEncoded` on `sleep_episodes`), savepoint-safe transactional `saveSyncBatch`, SQLite error propagation, and **`0.72 ms`** 30-day range query latency (8,640 samples; target `< 10 ms`).
  * Fixed `DailyEvaluationEngine` AI synthesis isolation (never copying yesterday's coaching onto today), added rolling 14-day thermal EMA baseline and daytime nap guard, wired `SyncCoordinator.syncCompletions` to auto-refresh all 4 tabs, bound real `SleepEpisodeRecord` vitals on Tab 1, and plotted persisted hardware sleep stages on Tab 2.
* **T4 — Honest Simulated Edge AI & Safe Service Lifecycle (Phase 6A):**
  * Explicitly wired `MockInferenceBackend` (`simulated-mock-v0.1`) in `OpenRingApp` and displayed **`"Simulated AI (Mock Backend — On-Device llama.cpp Deferred)"`** in Tab 3 and Tab 4 (`LlamaCppBackend` remains a scaffold stub pending Phase 6B).
  * Added foreground Jetsam defense gating to `loadModel(at:)` and generation, fixed `isBusy` throw/cancel deadlocks, wired `@Environment(\.scenePhase)` and iOS memory warnings, committed SQLite rows before stream `finish()`, and added `Sleep Efficiency` + `episode == nil` safety to `PromptBuilder`.

### ✅ Current Release `v0.3.1.1` (`0.3.1.1`, build `6`) — Hardware `0x5A`/`0x76` Hypnograms, `0x80` Filter & `RingConnectionView` (Completed)
* **Completed in `v0.2-testable` (Physical Oura Ring Gen 3 Daytime Validation on `oura_A038F8A7331B`, fw `2.10.4` / api `1.18.0` / boot `1.0.1` / bt `5.0.12`, `DEC-020`):**
  * Decoded real Gen 3 odd response tags (`0x0C→0x0D` battery + charging byte, `0x08→0x09` 18-byte `[api, fw, boot, bt, mac]` layout, `0x10→0x11` `bytesLeft` summary, `0x12→0x13` uptime ACK, `0x24→0x25` provisioning ACK with auto-reauth `0x2F/0x2B`), plus `< 0x41` catch-all logging, `didWriteValueFor:error:`, and 150ms write spacing.
  * Hardened fast incremental `0x10`/`0x11` pagination (`64` events/page × `512` pages driven by `bytesLeft`, in-flight sync guard, persistent per-page `UserDefaults` cursor with `0x13` ring-reboot reset, live `HistorySyncStatus` progress UI + **`Full Re-Sync from Start (0x10)`**).
  * Added clean idle disconnect handling (`CBError.connectionTimeout`/`.peripheralDisconnected` → `.disconnected`), persisted ring UUID & automatic foreground `reconnectLastRing()`, 64-event micro-batched SQLite WAL streaming (`streamBatchSize = 64`), live `0x80` daytime IBI ingestion (`300...2000 ms`, outlier-safe adjacent-pair rMSSD) into `biometric_samples`, `DatabaseStats.temperatureCount` (**`Temperature Samples Stored`**), and labeled `.raw` tags (`0x43`, `0x45`, `0x5B`, `0x61`).
* **Completed in `v0.3` (`0.3.0` — Phase A `dc50f8a` + Phase B Core UX, Storage & CI, see [`RELEASE_v0.3.md`](RELEASE_v0.3.md)):**
  * **BLE, Decoder & DSP Hardening:** Strict FIFO BLE notification pump + GATT error forwarding, `0x41` slice safety + odd-byte pair decoding, `SignalProcessor.computeRmssd` outlier-adjacent diff fix, 3-hour `minimumPrimarySleepSeconds` nap guard + missing-biometric EMA protection, and Swift `6.1.2` strict-concurrency fixes.
  * **Storage & Sync (`v3_storage_hardening`):** `raw_ingestion_log` dedupe + pruning + composite `idx_raw_tag_id` index, dropped redundant PK indexes, monotonic `sequenceId`, multi-night `SleepSessionAccumulator` seeding, `DailyEvaluationEngine.recomputeEvaluations(from:)` EMA cascade, `DaytimeBiometricsSummary`, and unbounded date-range queries.
  * **Core UX & Settings Declutter (`DEC-021`):** Historical date steppers + 7d/14d/30d Swift Charts (`TrendChartsView`), Live Daytime Vitals card on Readiness (Latest HR, Avg HR + range, Skin Temp), 1-tap Sync bar, floating 5-minute `RectangleMark` hypnogram bands, Markdown rendering in `TypewriterTextCard`, VoiceOver accessibility, graceful SQLite init recovery view, decluttered Settings (`Preferences` with default US `°F`/`°C`, `About OpenRing`, and `Advanced Options` housing AES-128 keys/`0x24`, file-based `.csv`/`.json` Data Export, Full Re-Sync, Diagnostics/Raw Inspector, and SQLite WAL stats/pruning), and 3-step `PairingOnboardingSheet`.
  * **Tests & CI:** `AuthKeyStoring` + `InMemoryAuthKeyStore`, deterministic `MockDataGenerator`, throwing `expect()`/`fail()` in `Tests/TestRunner/main.swift`, and GitHub Actions CI ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)).
* **Completed in `v0.3.1` (`0.3.1`, build `5`, `DEC-022`, see [`RELEASE_v0.3.1.md`](RELEASE_v0.3.1.md)):**
  * Decoded Gen 3 `fw 2.10.4` overnight packets (`0x6A` `sleep_period_info`, `0x72` `sleep_acm_period` 6× `UInt16 LE`, `0x60` `ibi_and_amplitude`), fixed `0x75` 30-second spacing, labeled overnight `.raw` tags (`0x4A`, `0x50`, `0x5C`, `0x6C`, `0x6D`), added Gen 3 heuristic 4-stage sleep synthesis + chunked lossless `reprocessStoredRawPackets()`, unified `syncDataAndTelemetry()`, `autoSyncOnConnect`, Readiness battery badge + `%` sync progress (`Syncing XX%`), and Raw Event Tag Inspector `.txt` Copy/Share export.
* **Completed in `v0.3.1.1` (`0.3.1.1`, build `6`, `DEC-023`, see [`RELEASE_v0.3.1.1.md`](RELEASE_v0.3.1.1.md) & [`ROADMAP.md`](ROADMAP.md)):**
  * Decoded Gen 3 `fw 2.10.4` `0x5A` (`sleep_phase_data`) 14-byte MSB-first 30-second chunks (`b[0]` chunk index, `b[1...13]` = 52× 30s epochs, final-chunk `0xFF` stripping) anchored to `0x76` (`bedtime_period` 8B) with 10×30s→5m majority downsampling — fixing the `88h 40m` noon-anchor duration explosion — and labeled `0x67`/`0x68` PPG `.raw` tags.
  * Added `|diff| <= 300 ms` adjacent-beat artifact rejection to `0x80` (`green_ibi_quality`) daytime IBI ingestion (fixing the `589 ms` HRV spike).
  * Added lossless `v2` launch auto-heal reprocess (`org.openring.rawReprocessVersion = 2`) clearing stale bogus episodes/evaluations while preserving AI syntheses, and extracted ring controls into a dedicated **`RingConnectionView`** sub-page in Settings (**131/131 Swift Testing + 58/58 `TestRunner`**).

### 🔜 Upcoming Milestones (`v0.4` → `v1.0` → `v2.0` → `v3.0`, `DEC-021`, `DEC-022`)
* **`v0.4` (Phase 6B — Next Up: Real `llama.cpp` + Metal GPU & Opt-In Downloader):** Replace the `LlamaCppBackend` stub with real `llama.cpp` XCFramework/Metal execution and an explicit, user-triggered, SHA-256-verified in-app `.gguf` downloader (`Application Support/openring/models/`, `isExcludedFromBackup = true`; zero biometric egress) recommending **Standard (`~2.02 GB` `Llama-3.2-3B-Instruct-Q4_K_M`, 8 GB+ iPhones + `increased-memory-limit`)** or **Compact (`~0.80 GB` `Llama-3.2-1B-Instruct-Q4_K_M`, 4–6 GB iPhones)** based on `ProcessInfo.physicalMemory`.
* **`v1.0` (Phase 8 — Production Sideload Release):** `CBCentralManager` `willRestoreState` background sync (`<30 s`, `30–60 MB` RAM; retaining `v0.2`'s non-destructive client-side incremental cursor), native Apple encryption at rest (`SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` + `FileProtectionType.completeUnlessOpen`), biometric zero-egress audit, and `Assets.xcassets` + 1024×1024 `AppIcon` targeting open-source Xcode sideload (App Store submission deferred post-`v1.0`).
* **`v2.0` (Future):** Opt-in similar-size in-app model updater (`~2 GB` or `~0.8 GB` tier, pinned SHA-256, zero biometric egress), custom GGUF import via iOS Files, **Daily Steps Counter**, 5th **Workout Tracking** tab, and iPad/macOS & Android (`DEC-001`, `DEC-012`, `DEC-018`, `DEC-021`, `DEC-022`).
* **`v3.0` (Apple Health):** Opt-in **Write to Apple Health (HealthKit)** — local on-device write of sleep stages, RHR, HRV, skin temperature, and steps with zero cloud egress (`DEC-022`).

---

## Deterministic Physiological Formulations

OpenRing computes all wellness scores locally and deterministically using sports science principles and Apple Accelerate (`vDSP`):

### 1. HRV (rMSSD) Calculation
Given artifact-filtered inter-beat intervals $IBI = [x_1, x_2, \dots, x_N]$ in milliseconds:
$$\text{rMSSD} = \sqrt{\frac{1}{N-1}\sum_{i=1}^{N-1}(x_{i+1} - x_i)^2}$$
* **Physiological Rejection:** Beats $x_i < 350\text{ ms}$ (~171 bpm) or $x_i > 1800\text{ ms}$ (~33 bpm), as well as inter-beat jumps $|x_{i+1} - x_i| > 300\text{ ms}$, are filtered out as motion artifacts or ectopic beats.

### 2. 14-Day Rolling Exponential Moving Average (EMA)
$$\text{Baseline}_t = \alpha \cdot \text{DailyValue}_t + (1 - \alpha) \cdot \text{Baseline}_{t-1}, \quad \text{where } \alpha = \frac{2}{N + 1} = \frac{2}{15} \approx 0.1333$$
Applied across Resting Heart Rate (RHR), HRV (rMSSD), and nocturnal skin temperature (`temperatureBaseline`).

### 3. Deterministic Sleep Score ($S_{\text{sleep}} \in [0, 100]$, `DEC-016`)
Based on polysomnography and sleep hygiene standards:
$$S_{\text{sleep}} = P_{\text{duration}} + P_{\text{efficiency}} + P_{\text{deep}} + P_{\text{rem}}$$
* **Total Duration ($P_{\text{duration}} \in [0, 35]$):** Scales linearly up to 7–9 hours (420–540 minutes). Full 35 points at $\ge 7\text{ hours}$; scales proportionally below.
* **Sleep Efficiency ($P_{\text{efficiency}} \in [0, 30]$):** Ratio of total sleep time to time in bed. Full 30 points at $\ge 85\%$; scales down linearly below $85\%$.
* **Deep Sleep ($P_{\text{deep}} \in [0, 20]$):** Target $\ge 1.5\text{ hours}$ (or $\ge 15–20\%$ of total sleep). Full 20 points at $\ge 90\text{ minutes}$.
* **REM Sleep ($P_{\text{rem}} \in [0, 15]$):** Target $\ge 1.5\text{ hours}$ (or $\ge 20–25\%$ of total sleep). Full 15 points at $\ge 90\text{ minutes}$.

### 4. Deterministic Readiness Score ($S_{\text{readiness}} \in [0, 100]$, `DEC-016`)
$$S_{\text{readiness}} = 100 - \left(0.35 \cdot \Delta RHR + 0.35 \cdot \Delta HRV + 0.15 \cdot \Delta Temp + 0.15 \cdot (100 - E_{\text{sleep}})\right)$$
* $\Delta RHR = \max\left(0, \frac{RHR_{\text{night}} - RHR_{\text{baseline}}}{RHR_{\text{baseline}}}\right) \times 100$
* $\Delta HRV = \max\left(0, \frac{HRV_{\text{baseline}} - HRV_{\text{night}}}{HRV_{\text{baseline}}}\right) \times 100$
* $\Delta Temp = \max\left(0, \frac{T_{\text{deviation}} - 0.50^\circ\text{C}}{0.10^\circ\text{C}}\right) \times 10$
* $E_{\text{sleep}} = \text{SleepEfficiencyPercentage } (0 - 100\%)$

### 5. Daily Evaluation Attribution
Primary sleep episodes concluding in the morning are assigned to the **wake-up date** (`YYYY-MM-DD`, `DEC-016`), with a daytime nap guard (`minimumPrimarySleepSeconds = 10_800`) protecting primary nocturnal evaluations from being overwritten by short naps.

---

## Repository Structure

```
openring/
├── README.md                             # Project overview, build commands & status
├── ROADMAP.md                            # Live v0.3.1.1 → v1.0, v2.0 & v3.0 milestone tracker
├── Decisions Log.md                      # Architecture Decision Records (DEC-001 – DEC-023)
├── Implementation Plan.md                # Phased implementation roadmap & T1–T5 track
├── Math_Logic.md                         # Grounded sports/sleep science vs custom scoring weights
├── OpenRing App Engineering Docs.md      # Unified PRD & Technical Design Document
├── TEST_VALIDATION_GUIDE.md              # Structured T5 macOS, mock & physical ring test suite
├── TESTING_WITH_RING.md                  # Step-by-step iPhone deployment & physical ring runbook
├── RELEASE_v0.1.md                       # v0.1-testable baseline release notes (tag @ c3b9226)
├── RELEASE_v0.2.md                       # v0.2-testable hardware-triage release notes (tag @ e3f3a7a)
├── RELEASE_v0.3.md                       # v0.3 (0.3.0) release notes (tag @ 689b76c)
├── RELEASE_v0.3.1.md                     # v0.3.1 (0.3.1) release notes (tag @ 36ab9d4)
├── RELEASE_v0.3.1.1.md                   # v0.3.1.1 (0.3.1.1) current release notes (0x5A/0x76, 0x80 fix, RingConnectionView)
├── .github/workflows/ci.yml              # GitHub Actions macOS CI (hygiene, swift test, xcodebuild)
├── Package.swift                         # Swift 6 package manifest (zero external dependencies)
├── OpenRing.xcodeproj/                   # Native iOS 17+ Xcode project (Swift 6.0, no .gguf required)
├── scripts/
│   └── download_model.sh                 # Optional Phase 6B downloader for Llama-3.2-3B GGUF (~2.02 GB)
├── Sources/
│   ├── OpenRingCore/                     # Protocol, crypto, Keychain, BLE, diagnostics, decoders & DSP
│   │   ├── Crypto/
│   │   │   ├── KeychainAuthKeyStore.swift# SecItem* Keychain persistence for 16-byte AES-128 keys
│   │   │   └── OuraAuthCrypto.swift      # AES-128-ECB PKCS#7 challenge encryption & hex helpers
│   │   ├── Decoders/
│   │   │   ├── EventPayloads.swift       # Typed models (HRV, temp, sleep hypnograms, IBI)
│   │   │   └── RingEvent.swift           # Decisecond parser, tag router & anchoredTimestampMs
│   │   ├── Diagnostics/
│   │   │   └── DiagnosticLogger.swift    # Offline ring-buffered Swift 6 actor diagnostic logger
│   │   ├── DSP/
│   │   │   └── SignalProcessor.swift     # Accelerate vDSP rMSSD, 14-day EMA, sleep/readiness math
│   │   ├── Engine/
│   │   │   ├── BLEEngine.swift           # CoreBluetooth central actor, auth, 0x24, telemetry & sync
│   │   │   └── PacketReassemblyEngine.swift # Swift 6 isolated actor for BLE stream reassembly
│   │   └── Protocol/
│   │       ├── GATTConstants.swift       # Nordic 0x98ED & standard GATT UUIDs (Swift 6 clean)
│   │       └── Packet.swift              # Tag/Length/Payload framing & request builders
│   ├── OpenRingStorage/                  # Native SQLite WAL persistence & evaluation pipeline
│   │   ├── DatabaseService.swift         # Thread-safe SQLite actor, v1/v2 migrations & raw tag queries
│   │   ├── Models.swift                  # Sendable SQLite records, RawTagSummary & SyncCompletionEvent
│   │   ├── SyncCoordinator.swift         # 0x42-anchored ingestion, 4-stage consolidation & batching
│   │   └── DailyEvaluationEngine.swift   # Post-sleep aggregator, rolling thermal EMA & nap guard
│   ├── OpenRingAI/                       # Edge AI inference engine & non-diagnostic prompt pipeline
│   │   ├── Backend/
│   │   │   ├── InferenceBackend.swift    # Backend protocol (isSimulated, backendDisplayName) & errors
│   │   │   ├── MockInferenceBackend.swift# Active v0.1-testable simulated token streaming actor
│   │   │   └── LlamaCppBackend.swift     # Phase 6A scaffold stub (real llama.cpp deferred to Phase 6B)
│   │   ├── Prompt/
│   │   │   └── PromptBuilder.swift       # Llama-3.2 instruct template & biometric table formatter
│   │   └── Service/
│   │       └── LLMInferenceService.swift # Foreground Jetsam gate, throw-safe locking & SQLite commit
│   ├── OpenRingUI/                       # Native SwiftUI Views, ViewModels, Theme & 60 FPS Charts
│   │   ├── Theme/
│   │   │   └── Theme.swift               # Semantic light/dark surfaces & physiological recovery palette
│   │   ├── Components/
│   │   │   ├── ScoreGaugeView.swift      # Animated circular score gauge (0-100)
│   │   │   ├── MetricDeltaCard.swift     # 14-day baseline biometric comparison cards
│   │   │   ├── HypnogramChartView.swift  # Floating 5-min RectangleMark hypnogram chart (SwiftUI Charts)
│   │   │   ├── TrendChartsView.swift     # 7d/14d/30d multi-day readiness, RHR/HRV & temp charts
│   │   │   └── TypewriterTextCard.swift  # Streaming Markdown token card with simulated badge & FDA footer
│   │   ├── ViewModels/
│   │   │   ├── DashboardViewModel.swift  # Tab 1 MainActor ViewModel (daytime vitals, trends & BLE telemetry)
│   │   │   ├── SleepViewModel.swift      # Tab 2 MainActor ViewModel (date stepper, hardware & heuristic stages)
│   │   │   ├── CoachViewModel.swift      # Tab 3 MainActor ViewModel (date stepper, simulated status & streaming)
│   │   │   └── SettingsViewModel.swift   # Tab 4 MainActor ViewModel (BLE, AuthKeyStoring, temp unit, file export)
│   │   └── Views/
│   │       ├── ReadinessDashboardView.swift # Tab 1 View (1-tap sync, daytime vitals & trends)
│   │       ├── SleepArchitectureView.swift  # Tab 2 View
│   │       ├── RecoveryCoachView.swift      # Tab 3 View
│   │       ├── SettingsView.swift           # Tab 4 View (streamlined Ring link, AI, Preferences & About)
│   │       ├── RingConnectionView.swift     # Dedicated Ring Connection sub-page (Scan, Sync, Disconnect, Pairing)
│   │       ├── AdvancedSettingsView.swift   # Advanced Options (AES keys, Data Export, Diagnostics, WAL stats)
│   │       ├── PairingOnboardingSheet.swift # 3-step first-run Bluetooth & Gen 3 pairing wizard
│   │       └── MainTabView.swift            # Root 4-tab container with BLE, sync & onboarding fan-out
│   ├── OpenRingApp/                      # Application entry point & iOS metadata
│   │   ├── Info.plist                    # Authoritative iOS metadata & CoreBluetooth usage strings
│   │   └── OpenRingApp.swift             # @main App wiring Keychain, BLE, Mock AI & scenePhase
│   ├── OpenRingMock/                     # Virtual peripheral & synthetic telemetry generator
│   │   ├── MockDataGenerator.swift       # 190-event today-anchored night stream & 4-stage packing
│   │   └── OuraRingMock.swift            # MTU-chunked CBPeripheralManager GATT simulator
│   └── MockRunner/
│       └── main.swift                    # CLI executable to run the virtual mock ring on macOS
└── Tests/
    ├── OpenRingCoreTests/                # 59 Swift Testing tests across 5 suites (0x5A/0x76, 0x6A/0x72/0x60, BLE FIFO, DSP)
    ├── OpenRingMockTests/                # 10 Swift Testing tests (MTU chunking, odd opcodes, 0x42, 4-stage)
    ├── OpenRingStorageTests/             # 33 Swift Testing tests (0x5A+0x76, 0x80 filter, reprocess v2, v3 WAL, 30d bench)
    ├── OpenRingAITests/                  # 10 Swift Testing tests (Jetsam gate, isBusy recovery, prompts)
    ├── OpenRingUITests/
    │   └── OpenRingUITests.swift         # 19 Swift Testing tests (sync+battery, % progress, .txt export, °F/°C)
    └── TestRunner/
        └── main.swift                    # Consolidated 58-test standalone Swift 6 runner (expect/fail + InMemoryAuthKeyStore)
```

---

## Quick Start & Verification

### Prerequisites
* macOS 14.0+
* Swift 6.0+ (**verified with 0 errors / 0 warnings on both Apple CLT Swift `6.1.2` / Xcode 16 and Xcode 27.3 / Swift `6.4.4`**)
* **No `.gguf` download required** to build, test, or deploy OpenRing on iPhone or macOS.

### Run Automated Tests
OpenRing provides **131 Swift Testing tests across 5 SwiftPM test targets (9 suites)** (`swift test` / Xcode `Cmd+U`, also enforced by [`.github/workflows/ci.yml`](.github/workflows/ci.yml)) and a **58-test consolidated `TestRunner`** that can also be compiled and executed directly via `swiftc`:

```bash
# Ensure output & module cache directories exist
mkdir -p .build/cache

# 1. Compile OpenRingCore dynamic library & Swift module
swiftc -swift-version 6 -module-cache-path .build/cache -parse-as-library \
  $(find Sources/OpenRingCore -name '*.swift') \
  -emit-library -emit-module -emit-module-path .build/OpenRingCore.swiftmodule \
  -module-name OpenRingCore -o .build/libOpenRingCore.dylib

# 2. Compile OpenRingMock library & Swift module
swiftc -swift-version 6 -module-cache-path .build/cache -I .build -L .build -lOpenRingCore \
  -parse-as-library $(find Sources/OpenRingMock -name '*.swift') \
  -emit-library -emit-module -emit-module-path .build/OpenRingMock.swiftmodule \
  -module-name OpenRingMock -o .build/libOpenRingMock.dylib

# 3. Compile OpenRingStorage library & Swift module
swiftc -swift-version 6 -module-cache-path .build/cache -I .build -L .build -lOpenRingCore -lsqlite3 \
  -parse-as-library $(find Sources/OpenRingStorage -name '*.swift') \
  -emit-library -emit-module -emit-module-path .build/OpenRingStorage.swiftmodule \
  -module-name OpenRingStorage -o .build/libOpenRingStorage.dylib

# 4. Compile OpenRingAI library & Swift module
swiftc -swift-version 6 -module-cache-path .build/cache -I .build -L .build -lOpenRingCore -lOpenRingStorage -lsqlite3 \
  -parse-as-library $(find Sources/OpenRingAI -name '*.swift') \
  -emit-library -emit-module -emit-module-path .build/OpenRingAI.swiftmodule \
  -module-name OpenRingAI -o .build/libOpenRingAI.dylib

# 5. Compile OpenRingUI library & Swift module
swiftc -swift-version 6 -module-cache-path .build/cache -I .build -L .build -lOpenRingCore -lOpenRingStorage -lOpenRingAI -lsqlite3 \
  -parse-as-library $(find Sources/OpenRingUI -name '*.swift') \
  -emit-library -emit-module -emit-module-path .build/OpenRingUI.swiftmodule \
  -module-name OpenRingUI -o .build/libOpenRingUI.dylib

# 6. (Optional) Compile OpenRingApp standalone binary
swiftc -swift-version 6 -module-cache-path .build/cache -parse-as-library \
  -I .build -L .build -lOpenRingCore -lOpenRingStorage -lOpenRingAI -lOpenRingUI -lsqlite3 \
  Sources/OpenRingApp/OpenRingApp.swift -o .build/OpenRingApp

# 7. Execute consolidated test suite
DYLD_LIBRARY_PATH=.build swift -swift-version 6 -module-cache-path .build/cache \
  -I .build -L .build -lOpenRingCore -lOpenRingMock -lOpenRingStorage -lOpenRingAI -lOpenRingUI -lsqlite3 \
  Tests/TestRunner/main.swift
```

Expected output (`58 Passed, 0 Failed`, 30-day query `< 1 ms`, measured `0.72 ms`):
```
==================================================
      OpenRing Swift 6 Core & Mock Test Suite     
==================================================

--- [1] Protocol & Packet Framing ---
  ✅ [PASS] Packet round-trip encode and decode
  ✅ [PASS] Parse multiple concatenated packets in one notification buffer
  ✅ [PASS] PacketReassemblyEngine handles fragmented chunks across BLE packets
  ✅ [PASS] Request builders emit valid protocol byte shapes

--- [2] Cryptographic Handshake (AES-128-ECB PKCS#7) ---
  ✅ [PASS] Random 16-byte key generation
  ✅ [PASS] AES-128-ECB PKCS#7 encryption and decryption round-trip
  ✅ [PASS] Validation of invalid key and nonce lengths
  ✅ [PASS] AuthResult status decoding

--- [3] History Event Decoders ---
  ✅ [PASS] Decode HRV Event (Tag 0x5D)
  ✅ [PASS] Decode Temperature Event (Tag 0x46)
  ✅ [PASS] Decode Sleep Phase Hypnogram (Tag 0x4B)

--- [4] Deterministic DSP & Readiness Algorithm ---
  ✅ [PASS] rMSSD computation on synthetic IBI series
  ✅ [PASS] Artifact filtering in rMSSD computation
  ✅ [PASS] Exponential Moving Average 14-day update
  ✅ [PASS] Readiness score bounds and penalty calculation
  ✅ [PASS] Sleep score mathematical bounds and component weights (DEC-016)
  ✅ [PASS] Open heuristic sleep stage fallback classifier (DEC-011)
  ✅ [PASS] 14-day EMA multi-day convergence progression

--- [5] Virtual BLE Mock & Synthetic Stream Generator ---
  ✅ [PASS] Synthetic challenge nonce is 15 bytes
  ✅ [PASS] Synthetic full night stream parses through reassembly engine (190 events, today-anchored 0x42, 4-stage packing)
  ✅ [PASS] Challenge-response simulation round-trip

--- [6] BLEEngine Central State Machine & Streams ---
  ✅ [PASS] BLEEngine initializes with valid 16-byte key
  ✅ [PASS] BLEEngine streams and state transition verification
  ✅ [PASS] BLEEngine history request & time sync builders
  ✅ [PASS] BLEEngine handles incoming challenge nonce notification
  ✅ [PASS] BLEEngine handles authentication success packet
  ✅ [PASS] BLEEngine handles authentication failure packet
  ✅ [PASS] BLEEngine routes incoming history packets to events stream

--- [7] Local Storage Engine (SQLite WAL) & Range Queries ---
  ✅ [PASS] DatabaseService in-memory initialization and schema migration
  ✅ [PASS] DatabaseService disk initialization with WAL mode pragmas
  ✅ [PASS] Raw packet ingestion audit logging
  ✅ [PASS] Batch save and range query biometric samples
  ✅ [PASS] Save and range query temperature telemetry
  ✅ [PASS] Save and query sleep episodes
  ✅ [PASS] Save and query daily evaluations
  ✅ [PASS] Idempotency and update verification (INSERT OR REPLACE)
     ⚡ 30-day range query (8,640 samples) completed in 0.72 ms (Target: < 10.0 ms)
  ✅ [PASS] Performance Benchmark: 30-day range query latency (<10ms target)
  ✅ [PASS] RawTagSummary inspector distinguishes recognized vs unrecognized tags

--- [8] SyncCoordinator Event Ingestion Pipeline ---
  ✅ [PASS] SyncCoordinator ingests single events and updates state
  ✅ [PASS] SyncCoordinator ingests full synthetic night (190 events, today-anchored 0x42)
  ✅ [PASS] SyncCoordinator stream subscription lifecycle

--- [9] DailyEvaluationEngine & End-to-End Evaluation Pipeline ---
  ✅ [PASS] DatabaseService targeted queries for evaluations and sleep sessions
  ✅ [PASS] DailyEvaluationEngine correlates biometrics, temperature, and computes scores
  ✅ [PASS] DailyEvaluationEngine multi-day baseline tracking and non-copied prior AI synthesis
  ✅ [PASS] End-to-End Pipeline: Synthetic night ingestion automatically evaluates scores and baselines in SQLite

--- [10] Edge AI Engine (LLMInferenceService & Prompt Pipeline) ---
  ✅ [PASS] PromptBuilder formats valid Llama-3.2 instruct template with biometric table
  ✅ [PASS] PromptBuilder system prompt enforces non-diagnostic constraints and 3-paragraph format
  ✅ [PASS] MockInferenceBackend lifecycle management and honest simulated metadata
  ✅ [PASS] LLMInferenceService foreground Jetsam safety gate and isBusy throw recovery
  ✅ [PASS] LLMInferenceService token streaming and output formatting (<140 words, 3 paragraphs)
  ✅ [PASS] End-to-End Edge AI Synthesis Pipeline with SQLite WAL
  ✅ [PASS] LlamaCppBackend weight file validation

--- [11] Native SwiftUI ViewModels & Presentation Logic ---
  ✅ [PASS] Theme physiological recovery palette and tier title mapping
  ✅ [PASS] DashboardViewModel empty state and live evaluation binding
  ✅ [PASS] DashboardViewModel loads real SleepEpisodeRecord vitals from SQLite
  ✅ [PASS] SleepViewModel hardware sleep stages and heuristic fallback staging
  ✅ [PASS] CoachViewModel synthesis state transitions, simulated AI labeling, and streaming consumption
  ✅ [PASS] SettingsViewModel key management, RawTagSummary inspector, honest offline posture, and export

==================================================
 Test Results: 58 Passed, 0 Failed
==================================================
```

### Run the Virtual BLE Ring Peripheral (`MockRunner`)
You can advertise your Mac as an Oura Ring Gen 3 (`Oura Ring Gen3 Mock`, default AES-128 key `0102030405060708090a0b0c0d0e0f10`) to test discovery, authentication, `0x24` provisioning, MTU-chunked `0x10` sync, and battery/firmware telemetry without physical hardware:

```bash
# Build CLI executable
swiftc -swift-version 6 -module-cache-path .build/cache -I .build -L .build \
  -lOpenRingCore -lOpenRingMock Sources/MockRunner/main.swift \
  -o .build/openring-mock

# Launch virtual peripheral
DYLD_LIBRARY_PATH=.build .build/openring-mock
```

### Optional (Future `v0.4` / Phase 6B): Download Quantized GGUF Model Weights
> **Not required for `v0.3.1.1`:** Xcode builds and tests do **not** require a `.gguf` file. `v0.3.1.1` runs `MockInferenceBackend` (`simulated-mock-v0.1`) while `LlamaCppBackend` awaits `v0.4` (Phase 6B) `llama.cpp` + Metal GPU integration.

To pre-download the target Phase 6B weights (`Llama-3.2-3B-Instruct-Q4_K_M.gguf`, **`~2.02 GB`**) into `Models/` via resumable `curl`:

```bash
chmod +x scripts/download_model.sh
./scripts/download_model.sh
```

---

## Documentation Index

* [**`RELEASE_v0.3.1.1.md`**](RELEASE_v0.3.1.1.md): Current **`v0.3.1.1` (`0.3.1.1`, build `6`)** release notes covering Gen 3 `0x5A` MSB-first 30s + `0x76` bedtime-anchored hardware hypnograms, `0x80` `|diff| <= 300 ms` artifact filter, lossless `v2` launch auto-heal reprocess, `RingConnectionView`, and verified `131 + 58` test counts.
* [**`ROADMAP.md`**](ROADMAP.md): Live `v0.3.1.1` → `v0.4` → `v1.0` → `v2.0` → `v3.0` milestone tracker and locked-in architectural decisions.
* [**`Math_Logic.md`**](Math_Logic.md): Summary of clinically grounded physiology formulas vs. OpenRing's custom Readiness/Sleep/Heuristic weights.
* [**`TEST_VALIDATION_GUIDE.md`**](TEST_VALIDATION_GUIDE.md): Structured T5 validation & test-case guide covering macOS Swift 6 tests, `MockRunner` virtual ring verification, and physical Oura Ring Gen 3 triage captures.
* [**`TESTING_WITH_RING.md`**](TESTING_WITH_RING.md): Step-by-step physical iPhone & Oura Ring Gen 3 deployment, pairing, tab verification, and diagnostic inspection runbook.
* [**`RELEASE_v0.3.1.md`**](RELEASE_v0.3.1.md): `v0.3.1` (`0.3.1`) release notes (git tag `v0.3.1` at `36ab9d4`).
* [**`RELEASE_v0.3.md`**](RELEASE_v0.3.md): `v0.3` (`0.3.0`) release notes (git tag `v0.3` at `689b76c`).
* [**`RELEASE_v0.2.md`**](RELEASE_v0.2.md): `v0.2-testable` release notes (git tag `v0.2-testable` at `e3f3a7a`).
* [**`RELEASE_v0.1.md`**](RELEASE_v0.1.md): `v0.1-testable` baseline release notes (git tag `v0.1-testable` at `c3b9226`).
* [**`.github/workflows/ci.yml`**](.github/workflows/ci.yml): GitHub Actions macOS CI workflow (repo hygiene, `swift test`, iOS Simulator `xcodebuild`).
* [**`Implementation Plan.md`**](Implementation%20Plan.md): Detailed 8-phase technical execution plan, completed T1–T5 milestone tracking, and `v0.4`–`v3.0` scope.
* [**`OpenRing App Engineering Docs.md`**](OpenRing%20App%20Engineering%20Docs.md): Reconciled Product Requirements Document (PRD) and Technical Design Document (TDD).
* [**`Decisions Log.md`**](Decisions%20Log.md): Architecture Decision Records (ADRs) tracking all **23 accepted decisions (`DEC-001`–`DEC-023`)**.
* [**`LICENSE`**](LICENSE): GNU General Public License v3.0 with Apple App Store & Google Play Store Exception.

---

## License

OpenRing is licensed under the **GNU General Public License Version 3 (GPLv3)** with an explicit **Section 7 Additional Permission (Apple App Store & Google Play Store Exception)**.

* **Anti-Paywall Protection:** Any modified or derivative works **must remain 100% free and open-source under GPLv3**. Third parties are legally barred from taking this source code and publishing a closed-source, paywalled app.
* **Reciprocal Upstream Contributions:** Any modifications made by contributors must be published openly under the same terms.
* **App Store & Google Play Compatibility:** Includes an explicit exception granting legal permission to distribute through the Apple App Store, TestFlight, and Google Play Store without violating GPLv3 terms.

See the full [**`LICENSE`**](LICENSE) for details.
