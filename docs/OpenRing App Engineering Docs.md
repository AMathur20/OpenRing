# OpenRing: Unified Product Requirements & Technical Design Document

---

## Executive Summary & Architectural Invariants

OpenRing is an offline, zero-telemetry, local-first mobile client for Oura Ring hardware (primarily Gen 3). It restores device utility by circumventing cloud dependencies and recurring paywalls. The system communicates directly with the ring over Bluetooth Low Energy (BLE), persists data to an on-device native SQLite database, executes deterministic digital signal processing (DSP) pipelines, and provides an edge Large Language Model (LLM) coaching architecture for daily recovery synthesis.

> **Current Implementation Status (`v0.3.3` / App Version `0.3.3`, build `8`, git tag `v0.3.3` — [`RELEASE_v0.3.3.md`](releases/RELEASE_v0.3.3.md) / [GitHub Release](https://github.com/AMathur20/OpenRing/releases/tag/v0.3.3)):**
> - **Implemented & Verified (`v0.3.3` — Tracks T1–T5 Physical Gen 3 Daytime, Night 1 & Night 2 Triage on `oura_A038F8A7331B` fw `2.10.4` + Phase A `v0.2.1` + Phase B `v0.3` + Overnight Decoders `v0.3.1` + Hardware `0x5A`/`0x76` Hypnograms `v0.3.1.1` + `DEC-024` Scoring Calibration `v0.3.2` + Readiness/Sleep UI Polish `v0.3.3`):** Native Swift 6 modular packages (`OpenRingCore`, `OpenRingMock`, `OpenRingStorage`, `OpenRingAI`, `OpenRingUI`, `OpenRingApp`), Nordic `0x98ED` GATT BLE engine (`AES-128-ECB PKCS#7` handshake, strict FIFO ordered RX notification pump & GATT error forwarding, real Gen 3 odd response tags `0x0C→0x0D` battery+charging, `0x08→0x09` 18-byte firmware block, `0x10→0x11` `bytesLeft`-driven pagination at `64` events/page × `512` pages with percentage `progressFraction`/`progressPercent`, in-flight guard & persistent per-page incremental cursor, unified `syncDataAndTelemetry()`, `autoSyncOnConnect`, `0x12→0x13` uptime ACK with reboot reset, `0x24→0x25` provisioning ACK with auto-reauth, 150ms write spacing, clean idle disconnect + foreground `reconnectLastRing()`), `AuthKeyStoring` + `KeychainAuthKeyStore` (`SecItem*`) + `InMemoryAuthKeyStore`, slice-safe/odd-byte-safe event decoders (**including Gen 3 `fw 2.10.4` `0x5A` 14B MSB-first 30s hypnograms anchored by `0x76` `bedtime_period` 8B, `0x58` `sleep_summary_4` 7B `SleepSummaryContributors`, overnight `0x6A`/`0x72`/`0x60`/`0x75` @ 30s, `0x80` daytime IBI with `|diff| <= 300 ms` filter, and labeled `.raw` tags**), **`DEC-024` scoring engine** (`ScoreTier` `85/70/60`, 7-contributor `SleepContributors`, 3-pillar dual-window `ReadinessContributors` with 6-Hour Recovery Index, `±2.5 bpm` RHR deadband, two-sided `±0.50 °C` temperature symmetry, `updateEMA60d`), offline `DiagnosticLogger` + Raw Event Tag Inspector with **Copy Report & Share (`.txt`)**, native `libsqlite3` WAL persistence (`v1_initial_schema` + `v2_testable_columns` + `v3_storage_hardening` + **`v4_dec024_scoring_v2`**), monotonic `sequenceId`, `0x42`-anchored timestamps, 64-event micro-batched WAL streaming, hardware-first `0x5A`+`0x76` / `0x4B`/`0x4E` sleep consolidation + Gen 3 heuristic 4-stage fallback, lossless **`v3` launch auto-recompute `SyncCoordinator.reprocessStoredRawPackets()` (`org.openring.rawReprocessVersion = 3`)** preserving AI markdown, enforced 3h nap guard + missing-biometric EMA protection + `recomputeEvaluations(from:)` cascade, interactive 4-tab SwiftUI app (stroke-contained `ScoreGaugeView` padding, `ScoreTier` & shared **`OvernightSourceBadge`** `Raw Sensors`/`Ring Burst` pills, crisp **`Readiness Contributors`** & **`Sleep Contributors`** cards, single-row Readiness status bar + `Syncing XX%` pill, historical date steppers, interactive 7d/14d/30d `TrendChartsView` with explicit `.chartXScale(domain:)`, Live Daytime Vitals, floating 5-min `RectangleMark` hypnogram with all-4-stage `%` breakdown, `°F`/`°C` default `°F`, Markdown `TypewriterTextCard`, streamlined Settings → **`RingConnectionView`** & `AdvancedSettingsView`, **About OpenRing** `0.3.3`/`v0.3.3`, `PairingOnboardingSheet`, file-based `.csv`/`.json` exports, graceful SQLite recovery view), `MockInferenceBackend` (explicitly labeled as simulated, with `PromptBuilder` enriched by Recovery Index/latency/restfulness and `LLMInferenceService` preserving all `v4` columns), and GitHub Actions CI (`.github/workflows/ci.yml`). Verified with **144 Swift Testing tests** across 9 suites (`OpenRingCoreTests`: 64, `OpenRingMockTests`: 10, `OpenRingStorageTests`: 36, `OpenRingAITests`: 11, `OpenRingUITests`: 23) + **58 standalone `TestRunner` tests**, building & passing with **0 errors and 0 warnings** on **both Apple CLT / Swift `6.1.2` (Xcode 16) and Xcode 27.3 / Swift `6.4.4`**.
> - **Roadmap Milestone Ladder (`v0.3.3` → `v0.4` → `v1.0` → `v2.0` → `v3.0`, aligned with `SettingsView` & [`ROADMAP.md`](ROADMAP.md)):**
>   - **`v0.4` (Phase 6B On-Device Edge AI):** Real on-device `llama.cpp` + Metal GPU inference with an **explicit, user-triggered in-app `.gguf` model downloader** (`DEC-006` amendment, `DEC-021`) recommending between **Standard (`~2.02 GB`, `Llama-3.2-3B-Instruct-Q4_K_M.gguf`, 8 GB+ RAM + `increased-memory-limit`)** and **Compact (`~0.80 GB`, `Llama-3.2-1B-Instruct-Q4_K_M.gguf`, 4–6 GB RAM)** based on `ProcessInfo.processInfo.physicalMemory`, SHA-256 verified and stored under `Application Support/openring/models/` with `isExcludedFromBackup = true` (`LlamaCppBackend` is currently a Phase 6A scaffold stub).
>   - **`v1.0` (Production Sideload Release — Phase 8; App Store submission post-`v1.0`):** CoreBluetooth background state restoration (`willRestoreState`) validation, native Apple SQLite encryption at rest (`SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` + `FileProtectionType.completeUnlessOpen`), biometric air-gap verification, and `Assets.xcassets`/`AppIcon` (`DEC-021`, [`RELEASE_v0.3.3.md`](releases/RELEASE_v0.3.3.md)). Ring sync retains the **non-destructive client-side incremental cursor** in `v1.0` (no ring-side flash pointer mutation).
>   - **`v2.0` (Future):** Opt-in newer model updater (same compact/standard RAM tiers, pinned SHA-256), custom GGUF swapping via Files, **Daily Steps Counter**, 5th Workout Tracking tab, and iPad/macOS & Android expansions.
>   - **`v3.0` (Ecosystem Integrations):** **Write to Apple Health (HealthKit)** — opt-in local on-device sync of sleep stages, RHR, HRV, skin temperature, and daily steps to Apple Health while preserving zero cloud egress.

| Dimension | Architectural Decision | Core Rationale |
| :--- | :--- | :--- |
| **Primary Platform** | Native iOS (Swift 6, SwiftUI, native `libsqlite3`) | Direct access to CoreBluetooth, Metal/Accelerate vectorization, unified memory management, and zero external SPM dependencies ([`Decisions Log.md`](Decisions%20Log.md) `DEC-001`, `DEC-015`). |
| **BLE Synchronization** | Isolated Swift Actor (`BLEEngine`) + `PacketReassemblyEngine` | Isolates Nordic `0x98ED` GATT state machines, AES-128-ECB handshakes, and `[Tag, Len, Payload]` deframing from UI lifecycles (`DEC-003`, `DEC-009`, `DEC-010`). |
| **Local Persistence** | Native `libsqlite3` C-API in WAL Mode (`DatabaseService`) | Zero external dependencies (replacing the early `GRDB.swift` draft, `DEC-015`), sub-millisecond 30-day range queries (`~0.72 ms` verified), savepoint-safe batch transactions, and predictable disk footprints. |
| **Security & Observability** | `KeychainAuthKeyStore` + `DiagnosticLogger` + Raw Event Tag Inspector | Persists the 16-byte AES-128 key locally via `SecItem*` (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) and enables 100% offline diagnostics and unknown-tag triage (`DEC-019`). |
| **Edge AI Engine** | Dual-Backend `InferenceBackend` (`MockInferenceBackend` active in `v0.3.3`; `v0.4` / Phase 6B `llama.cpp` + Metal via explicit user-triggered in-app `.gguf` downloader) | RAM-recommended tiers via `ProcessInfo.physicalMemory`: **Standard** `Llama-3.2-3B-Instruct-Q4_K_M` (`~2.02 GB`, 8 GB+ RAM + `increased-memory-limit`) or **Compact** `Llama-3.2-1B-Instruct-Q4_K_M` (`~0.80 GB`, 4–6 GB RAM), SHA-256 verified, `isExcludedFromBackup = true`, foreground-only (`DEC-004`, `DEC-006` amendment, `DEC-007`, `DEC-012`, `DEC-017`, `DEC-021`). **`v2.0`:** opt-in updater to newer similarly-sized models. |
| **Medical Domain Posture** | Functional Wellness / Recovery Framing | Explicitly rejects specialized clinical diagnostic models (e.g., MedGemma) to prevent regulatory reclassification as Software as a Medical Device (SaMD) and avoid Apple App Store Guideline 1.4.1 rejections (`DEC-005`). |

---

# PART 1: Product Requirement Document (PRD)

---

## 1. Problem Statement & User Personas

Hardware lock-in and post-purchase paywalls degrade consumer electronics into subscription-gated terminals. When web portals are shuttered and REST APIs require paid active subscriptions, users are stripped of access to their own biological telemetry. OpenRing restores data sovereignty by establishing an offline bridge directly between the ring's local flash memory and the mobile device.

| Persona | Archetype | Pain Points & Motivations | Core Functional Needs |
| :--- | :--- | :--- | :--- |
| **P-1: The Sovereign Quantified-Self Enthusiast** | Data Engineer / Biohacker | Refuses recurring subscription fees to access self-generated biological data. Demands access to raw sensor readings without lossy cloud aggregation. | Direct BLE raw packet dumps, Raw Event Tag Inspector, local SQLite access to biometric/temperature streams, CSV/JSON export, and zero cloud dependencies. |
| **P-2: The Air-Gapped Privacy Advocate** | Security Professional / Journalist | Requires physiological tracking (sleep stages, resting heart rate, nocturnal thermal deviations) but refuses to transmit health telemetry to remote infrastructure. | Strict zero-telemetry biometric air-gap (zero biometric/analytics/cloud network egress; only explicit user-triggered SHA-256 `.gguf` model download in `v0.4`), local Keychain credential storage, native Apple File Protection encryption at rest (`v1.0`), and local-only AI synthesis. |
| **P-3: The Disillusioned Ring Owner** | Everyday Consumer | Purchased premium hardware that was degraded after subscription lapse. Wants a stable "drop-in" dashboard that displays sleep, recovery, and readiness metrics. | Direct pairing & reliable syncing, clear visual dashboards, hardware hypnogram graphs, and plain-language guidance explaining recovery score variations. |

---

## 2. Functional Requirements

### 2.1 BLE Connectivity & Ingestion

| Requirement ID | Capability | Description | Acceptance Criteria & Milestone Status |
| :--- | :--- | :--- | :--- |
| **FR-BLE-01** | Direct Local Pairing & Auth | Initiates and establishes a local GATT connection (`98ed0001-...`) and AES-128-ECB session authentication with Oura Gen 3 hardware without external servers. | Discovers nearby rings with RSSI via `CBCentralManager`, supports pre-paired 16-byte hex key import, factory-reset `0x24→0x25` provisioning with automatic `0x2F/0x2B` re-auth persisted in Keychain, clean idle disconnect, and automatic foreground `reconnectLastRing()`. **Implemented & validated on physical Gen 3 (`v0.2-testable`).** |
| **FR-BLE-02** | Background State Restoration | Reconnects to the ring and initiates ingestion automatically upon proximity detection in the background. | Uses `centralManager(_:willRestoreState:)` (`restoreIdentifier: "OpenRingCentralRestoreID"`) to resume sessions and drain flash buffers within iOS background execution windows. **Scaffolded; foreground auto-reconnect landed in `v0.2-testable`, full background wake validation scheduled for `v1.0`.** |
| **FR-BLE-03** | Ring Buffer Ingestion | Drains the ring's onboard circular flash buffer via paginated `0x10` (`GetEvents`) → `0x11` (`bytesLeft`) commands to recover historical records accumulated during disconnected periods. | Extracts multi-day un-synced buffers at `64` events/page × `512` pages across MTU-fragmented notifications, checkpoints a **non-destructive client-side incremental `UserDefaults` cursor** per page (with `0x13` reboot reset and `Full Re-Sync from Start (0x10)`), decodes `0x42`-anchored timestamps, and micro-batches lossless raw + typed WAL writes. **Implemented (`v0.2-testable`); non-destructive cursor locked as `v1.0` design (`DEC-021` — no ring-side flash pointer mutation).** |

### 2.2 Local Storage & Biometric Processing

| Requirement ID | Capability | Description | Acceptance Criteria & Milestone Status |
| :--- | :--- | :--- | :--- |
| **FR-DAT-01** | Native SQLite3 WAL Storage Engine | Persists raw ingestion streams, decoded high-resolution metrics, hardware sleep stages, dual-window EMA baselines, and contributor-level daily scores locally with zero external dependencies. | Runs native `libsqlite3` in WAL mode (`v1_initial_schema` + `v2_testable_columns` + `v3_storage_hardening` + `v4_dec024_scoring_v2`); executes range queries across 30 days of 5-minute telemetry intervals (8,640 samples) in $< 10\text{ ms}$. **Implemented & verified (`< 1.0 ms`, `v0.3.2`).** |
| **FR-DSP-01** | Sleep Stage Classification & 7-Factor Sleep Score | Recovers hardware-classified 2-bit sleep stages from Gen 3 `fw 2.10.4` `0x5A` (`sleep_phase_data`, 14B MSB-first 30s chunks anchored by `0x76` `bedtime_period` and majority-downsampled 10×30s→5m) and legacy `0x4B`/`0x4E` (4 stages/byte @ 5m), decodes `0x58` (`sleep_summary_4` 7B contributors), and falls back to calibrated 4-stage heuristic synthesis (`heuristic_sleep_...` from `0x5D`/`0x6A`/`0x72`/`0x75`) when post-wake hardware hypnograms have not yet been emitted. | Hardware `0x5A`+`0x76` / `0x4B`/`0x4E` always takes precedence; persists ordered `[SleepStage]` arrays in `sleep_episodes.sleepStagesEncoded`, computes 7-contributor Sleep Scores (`SleepContributors`, `ScoreTier` `85/70/60`, `DEC-024`), and displays an honest hardware vs heuristic badge (`DEC-022`, `DEC-023`, `DEC-024`). **Implemented & validated on physical Gen 3 (`v0.3.2`).** |
| **FR-DSP-02** | HRV, RHR & Dual-Window Readiness Computation | Extracts 5-minute nocturnal HRV (`0x5D`) and live daytime `0x80` (`green_ibi_quality`) IBI bursts (`300...2000 ms`, `|diff| <= 300 ms` outlier-safe adjacent-pair rMSSD) aligned with `0x42`-anchored timestamps. | Populates `biometric_samples` from both nocturnal `0x5D` and daytime `0x80`, computes nightly lowest/average RHR, Recovery Index (`computeRecoveryIndexHours` 6-Hour Rule), average rMSSD, 14-day & 60-day rolling EMA baselines, and 3-pillar `ReadinessContributors` (`DEC-024`), guarding primary nocturnal evaluations against daytime naps. **Implemented & validated (`v0.3.2`).** |
| **FR-DSP-03** | Thermal Baseline Tracking | Computes two-sided relative nocturnal skin temperature deviations (`±0.50 °C` band) against a persisted 14-day rolling exponential moving average (`daily_evaluations.temperatureBaseline`). | Measures relative nocturnal deviation in Celsius to a resolution of $\pm 0.05\,^\circ\text{C}$ (centi-Celsius `i16` raw samples) and penalizes both upward and downward excursions beyond `±0.50 °C` (`DEC-024`). **Implemented (`v0.3.2`).** |

### 2.3 Edge AI Coaching & Native Visualization

| Requirement ID | Capability | Description | Acceptance Criteria & Milestone Status |
| :--- | :--- | :--- | :--- |
| **FR-AI-01** | On-Device Health Synthesis | Executes an open-weight quantized model locally in the foreground to summarize daily recovery and autonomic stress into 3 structured paragraphs ($< 140$ words). | **`v0.3.3`:** `LLMInferenceService` (preserving all `v4` columns) + `PromptBuilder` (enriched with Recovery Index & sleep latency/restfulness) + foreground Jetsam gate + SQLite persistence wired to `MockInferenceBackend` (`"Simulated AI"` explicitly labeled). **`v0.4` (Phase 6B):** Real `llama.cpp` + Metal GPU with explicit user-triggered in-app SHA-256 `.gguf` downloader recommending Standard (`~2.02 GB`, `Llama-3.2-3B-Instruct-Q4_K_M`, 8 GB+ RAM) or Compact (`~0.80 GB`, `Llama-3.2-1B-Instruct-Q4_K_M`, 4–6 GB RAM) (`DEC-021`), running 100% offline with zero biometric egress. |
| **FR-UI-01** | High-Performance Trend Charts & Diagnostics | Renders 4-tab SwiftUI interface (`Readiness`, `Sleep`, `Recovery`, `Settings`) with interactive 60 FPS hypnogram scrubbing, `ScoreTier` & contributor breakdowns, `Raw Sensors`/`Ring Burst` badges, interactive 7d/14d/30d trends, live `%` sync progress, automatic battery/firmware telemetry, and offline diagnostic inspection. | Responsive SwiftUI `Charts` hypnogram (floating 5-min `RectangleMark` bands, all-4-stage `%` breakdown, shared `OvernightSourceBadge` pill), stroke-contained `ScoreGaugeView` padding, `ScoreTier` (`85/70/60`) gauge badges & single-line `Readiness Contributors` / `Sleep Contributors` cards, single-row Readiness status bar (battery badge next to `Oura Ring Connected` + `Sync` / `Syncing XX%` pill), historical date steppers + interactive 7d/14d/30d `TrendChartsView` (`.chartXScale(domain:)`), Live Daytime Vitals, `°F`/`°C` toggle, streamlined Settings with dedicated **`RingConnectionView`** sub-page (`My Oura Ring → Ring Connection`, unified `syncDataAndTelemetry()` + `autoSyncOnConnect`) & `AdvancedSettingsView` (AES keys, 4 file-based CSV/JSON exports, Full Re-Sync, Reprocess Stored Raw Packets, Diagnostics + Raw Event Tag Inspector Copy/Share `.txt`, SQLite WAL stats & raw pruning), and **About OpenRing** (App Version `0.3.3`, clickable Release Tag `v0.3.3`, Roadmap `v1.0 – v3.0`). **Implemented (`v0.3.3`).** |

---

## 3. Non-Functional Requirements

| Dimension | Target Metric | Architectural Enforcement Mechanism & Current Status |
| :--- | :--- | :--- |
| **Network Isolation (Biometric Air-Gap)** | Zero biometric, analytics, or cloud network egress (`DEC-006` amendment, `DEC-021`). | **Current (`v0.3.3`):** Zero `URLSession`, `Network`, or telemetry SDK imports/APIs anywhere in `Sources/`. **`v0.4` (Phase 6B) / `v1.0`:** Sole permitted network call is an explicit, user-triggered, SHA-256-verified `.gguf` model download into `Application Support/openring/models/` (`isExcludedFromBackup = true`); zero background network activity and zero health-data egress verified in `v1.0`. |
| **BLE Power Profile** | $\le 3\%$ total system battery consumption per 24 hours. | Scanning filters specifically on Oura Service UUID `98ed0001-a541-11e4-b6a0-0002a5d5c51b` (`CBCentralManagerScanOptionAllowDuplicatesKey: false`) with an enforced 15-second active scan timeout (`BLEEngine.startScanning(timeoutSeconds: 15)`). |
| **Storage Growth** | $\le 250\text{ MB}$ database footprint per calendar year. | Compact SQLite WAL storage with indexed 5-minute biometric aggregates and bounded raw packet logging. |
| **Inference Footprint** | Peak active foreground RAM $\approx 1.85–2.2\text{ GB}$ (for `Llama-3.2-3B-Instruct-Q4_K_M.gguf`, `~2.02 GB` on disk); background sync $\le 30–60\text{ MB}$. | Strictly foreground-only (`LLMInferenceService.isForeground` wired to `@Environment(\.scenePhase)` blocking both `loadModel` and generation); `UIApplication.didReceiveMemoryWarningNotification` triggers `unloadModel()`. Real `llama.cpp` weights & Metal runtime deferred to **Phase 6B**. |
| **Code Concurrency** | Strict concurrency safety (`Swift 6`, `-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`). | `BLEEngine`, `PacketReassemblyEngine`, `DiagnosticLogger`, `DatabaseService`, `SyncCoordinator`, `DailyEvaluationEngine`, and `LLMInferenceService` run as isolated Swift 6 actors passing `Sendable` value types. |

---

## 4. Scope Boundaries

| Dimension | In-Scope (Version 1.0 Target) | Explicitly Out-of-Scope (V1.0) |
| :--- | :--- | :--- |
| **Cloud Infrastructure** | Fully decoupled local operation; zero cloud servers. | Remote backups, cross-device sync, cloud web dashboards. |
| **Social Features** | Individualized local-only usage. | Community leaderboards, profile sharing, social activity feeds. |
| **Firmware Maintenance** | Passive operation on existing ring firmware. | Over-The-Air (OTA) Device Firmware Updates (DFU). |
| **Sensor Modes** | Paginated flash buffer dumps (`0x10` → `0x11`) and scheduled/on-demand telemetry reads (`0x0C` → `0x0D`, `0x08` → `0x09`). | Continuous un-buffered daytime PPG streaming (due to ring battery drain). |
| **Regulatory Domain** | General wellness, sleep hygiene, and recovery tracking. | Disease diagnosis, clinical triage, medical condition monitoring. |

---

## 5. Model Selection Analysis & Strategic Trade-offs

A core capability of OpenRing is translating dense biometric vectors into actionable daily recovery summaries. Selecting an on-device model requires balancing parameter efficiency, target hardware constraints, operational domain alignment, and regulatory boundaries.

> **Milestone Alignment (`DEC-004`, `DEC-006` amendment, `DEC-012`, `DEC-021`):** **`v0.4` (Phase 6B)** adds an explicit, user-triggered, SHA-256-verified in-app `.gguf` downloader recommending between **Standard (`~2.02 GB`, `Llama-3.2-3B-Instruct-Q4_K_M.gguf`, 8 GB+ RAM + `increased-memory-limit`)** and **Compact (`~0.80 GB`, `Llama-3.2-1B-Instruct-Q4_K_M.gguf`, 4–6 GB RAM)** based on `ProcessInfo.processInfo.physicalMemory` (stored in `Application Support/openring/models/` with `isExcludedFromBackup = true`). **`v2.0` roadmap enhancement:** opt-in model updater to upgrade to a newer similarly-sized model (~2 GB or ~0.8 GB tier) when available (pinned SHA-256, zero biometric egress), custom GGUF swapping via Files, Daily Steps Counter, and Workout Tracking; **`v3.0`:** opt-in on-device Write to Apple Health (HealthKit). In **`v0.3.3` (`0.3.3`)**, `OpenRingApp` wires `MockInferenceBackend` (`DEC-017`, `DEC-019`) with clear simulated-AI labeling.

### 5.1 Comprehensive Model Comparison Matrix

| Model Evaluation Vector | Llama-3.2-3B-Instruct (`Q4_K_M` / 4-bit) | Gemma-2-2B-Instruct (INT4) | MedGemma-2B (INT4) | MedGemma-7B / 9B (INT4) | SmolLM2-1.7B (`Q4_K_M`) |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Quantized Disk Size** | **~2.02 GB** (`Llama-3.2-3B-Instruct-Q4_K_M.gguf`, per [`scripts/download_model.sh`](../scripts/download_model.sh)) | ~1.60 GB | ~1.60 GB | ~4.80 GB – 5.50 GB | ~1.05 GB |
| **Peak Active RAM (iOS)** | **~1.85 – 2.20 GB** | ~1.70 – 2.00 GB | ~1.70 – 2.00 GB | $> 5.80\text{ GB}$ (**Instant Jetsam**) | ~1.20 GB |
| **Inference Speed (A17 Pro / A18)** | 25–35 tokens/sec | 20–28 tokens/sec | 20–28 tokens/sec | Unviable on phone | 38–42 tokens/sec |
| **Primary Domain Tuning** | Logical reasoning, structured data, functional synthesis | Instruction following, structured knowledge | Clinical QA, USMLE benchmarks, EHR data | Differential pathology, diagnostic consultation | Basic instruction execution, lightweight summarization |
| **Recovery Alignment** | High (autonomic load, sleep hygiene, recovery) | Moderate (neutral summarization) | Poor (interprets signals as disease states) | Poor (focuses on clinical triage and liability) | Low (struggles with complex multi-signal correlations) |
| **Regulatory Risk (SaMD)** | **Negligible** (Wellness/Fitness framing) | **Negligible** (General framing) | **Critical Risk** (Triggers medical review) | **Critical Risk** (Classified as medical diagnostic) | **Negligible** (General framing) |
| **Production Decision** | **Primary Choice (Phase 6B)** | **Secondary Fallback (v2.0)** | **Rejected** | **Rejected** | **Rejected** |

### 5.2 Deep-Dive: Clinical vs. Functional Wellness Alignment

The integration of clinical-specialized models (such as MedGemma variants) introduces systemic friction when applied to consumer wearable telemetry:

| Analysis Dimension | Specialized Clinical Models (e.g., MedGemma) | General Instruction Models (Llama-3.2-3B / Gemma-2-2B) |
| :--- | :--- | :--- |
| **Interpretation Bias** | Trained on clinical literature, electronic health records (EHR), and diagnostic taxonomies. Tends to interpret acute biometric shifts (e.g., a $+7\text{ bpm}$ rise in RHR and $-35\%$ dip in HRV) as potential pathology, such as systemic infection, myocarditis, or clinical arrhythmia. | Interprets identical biometric shifts through sports physiology and sleep science lenses, attributing deviations to accumulated physical fatigue, late-night alcohol intake, sleep deprivation, or psychological strain. |
| **Output Calibration** | Generates defensive medical disclaimers, exhaustive lists of differential diagnoses, and repeated recommendations to consult clinical professionals. | Produces direct, actionable athletic coaching (e.g., recommending passive recovery, adjusting sleep schedules, or managing training strain). |
| **Contextual Payload Sensitivity** | Struggles with brief markdown tables containing raw biometric deltas, as its training focuses on natural-language medical histories and lab panels. | Accurately parses compact numeric markdown tables and outputs concise summaries that follow strict length constraints ($< 140$ words). |

### 5.3 iOS Memory Budgets & Jetsam Thresholds

iOS allocates system memory through a strict priority and threshold manager known as jetsam. Unlike desktop operating systems, iOS provides no swap space for consumer applications; exceeding hardware memory allocations results in immediate `SIGKILL` process termination.

| Device Generation | Hardware Unified RAM | Maximum Safe Foreground App Memory | Viability of Selected Models |
| :--- | :--- | :--- | :--- |
| **Base iPhone (13, 14, 15)** | 6 GB | $\approx 2.50\text{ GB} - 2.80\text{ GB}$ | **Llama-3.2-3B (`Q4_K_M`):** Safe (`~1.85–2.2 GB` peak with mmap/KV-cache cap). **Gemma-2-2B (INT4):** Safe (`~1.70–2.0 GB` peak). **MedGemma-7B/9B:** Immediate crash. |
| **iPhone 15 Pro, iPhone 16 / 16 Pro, M-Series** | 8 GB | $\approx 4.00\text{ GB} - 4.50\text{ GB}$ | **Llama-3.2-3B (`Q4_K_M`):** Optimal headroom (`~1.85–2.2 GB` peak). **Gemma-2-2B (INT4):** Optimal headroom. **MedGemma-7B/9B:** High failure risk under memory pressure. |
| **Background Sync Execution** | Shared | $\approx 30\text{ MB} - 60\text{ MB}$ | **All LLMs Unviable in Background.** Edge inference and model loading are strictly locked to foreground user sessions via `LLMInferenceService.isForeground`. |

### 5.4 App Store Review & FDA SaMD Regulatory Exposure

Deploying local AI within health tracking software introduces regulatory boundaries governed by Apple App Store Review Guidelines and statutory authorities (FDA, EU MDR):

| Regulatory Governance | Policy / Statutory Requirement | Direct Impact on OpenRing Architectural Strategy |
| :--- | :--- | :--- |
| **Apple Guideline 1.4.1 (Medical Apps)** | Medical applications that provide inaccurate data or diagnostic claims face heightened review and potential rejection. Diagnostic features must disclose regulatory clearance (510(k), CE mark). | Incorporating an explicitly branded medical model (e.g., MedGemma) can flag the binary for medical diagnostic review. A general-purpose model focused strictly on wellness, athletic recovery, and sleep hygiene avoids this classification. |
| **FDA SaMD Guidance** | Software providing clinical risk assessments, diagnostic inferences, or therapeutic guidance is classified as Software as a Medical Device (SaMD). | General wellness products remain exempt from SaMD enforcement if they limit claims to general sleep tracking, physical fitness, and stress management without diagnosing medical conditions. |
| **Architectural Decision** | **Maintain Strict Wellness Framing** | OpenRing standardizes on **Llama-3.2-3B-Instruct** (Phase 6B) and `PromptBuilder` templates that focus exclusively on physical recovery and sleep hygiene, eliminating diagnostic terminology from all prompts and outputs (`DEC-005`). |

---

# PART 2: Technical Design Document (TDD)

---

## 1. System Architecture Overview

OpenRing is organized into 5 modular Swift 6 library targets (`OpenRingCore`, `OpenRingMock`, `OpenRingStorage`, `OpenRingAI`, `OpenRingUI`) plus 2 executables (`OpenRingApp`, `MockRunner`) and 5 SwiftPM test targets (`OpenRingCoreTests`, `OpenRingMockTests`, `OpenRingStorageTests`, `OpenRingAITests`, `OpenRingUITests`), strictly decoupling Bluetooth communication, persistence, signal processing, AI orchestration, and SwiftUI presentation into isolated concurrency domains.

```text
+-----------------------------------------------------------------------------------+
|                        SwiftUI Interface (OpenRingUI / OpenRingApp)               |
|  +-----------------+ +------------------+ +------------------+ +---------------+  |
|  | Readiness Tab   | | Sleep Arch Tab   | | Recovery Coach   | | Settings Tab  |  |
|  | (DashboardVM)   | | (SleepVM)        | | (CoachVM)        | | (SettingsVM)  |  |
|  +-----------------+ +------------------+ +------------------+ +---------------+  |
|    MainTabView: single-consumer BLE (states/telemetry/rings/syncStatuses) &       |
|    syncCompletions fan-out; OpenRingApp persists cursor/ringUUID + auto-reconnect |
+-----------------------------------------------------------------------------------+
                                        ▲
                 AsyncStreams / @MainActor ViewModel refreshes / SQLite queries
                                        │
+-----------------------------------------------------------------------------------+
|                    Coordination, Evaluation & Edge AI Actors                      |
|  +-------------------------+ +------------------------+ +----------------------+  |
|  | SyncCoordinator (Actor) | | DailyEvaluationEngine  | | LLMInferenceService  |  |
|  | - 0x42 timestamp anchor | |   (Actor)              | |   (Actor)            |  |
|  | - 0x80 daytime IBI ing. | | - Sleep & Readiness    | | - InferenceBackend:  |  |
|  | - 4-stage sleep accum.  | | - 14-day RHR/HRV/Temp  | |   Mock (v0.2 active) |  |
|  | - 64-evt micro-batching | | - Daytime nap guard    | |   LlamaCpp (Ph. 6B)  |  |
|  | - syncCompletions stream| |                        | |                      |  |
|  +-------------------------+ +------------------------+ +----------------------+  |
+-----------------------------------------------------------------------------------+
                   ▲                       ▲                          ▲
                   │ RingEvent stream      │ Queries & atomic writes  │ Prompt/Save
+------------------▼-----------------------▼--------------------------▼-------------+
|                      Core Engine, Persistence & Observability                     |
|  +----------------------------------+  +---------------------------------------+  |
|  | BLEEngine (Actor)                |  | DatabaseService (Actor)               |  |
|  | - CoreBluetooth (0x98ED GATT)    |  | - Native libsqlite3 C-API (WAL Mode)  |  |
|  | - AES-128-ECB PKCS#7 Handshake   |  | - Zero external dependencies          |  |
|  | - Odd Gen 3 tags (0x0D/09/11/13/25)| - v1_initial_schema + v2_testable_col |  |
|  | - 64x512 bytesLeft + cursor/UUID |  | - Savepoint batching, temperatureCount|  |
|  | - PacketReassemblyEngine (Actor) |  |   & RawTagSummary (0x43/45/5B/61)     |  |
|  | - KeychainAuthKeyStore (SecItem) |  |                                       |  |
|  +----------------------------------+  +---------------------------------------+  |
|  +-----------------------------------------------------------------------------+  |
|  | DiagnosticLogger (Actor, 500-entry offline ring buffer) & SignalProcessor   |  |
|  +-----------------------------------------------------------------------------+  |
+-----------------------------------------------------------------------------------+
                                        │
                                        ▼
               Physical Hardware: Oura Ring Gen 3 (or OuraRingMock)
```

### Subsystem Operational Boundaries

| Subsystem Module | Technology / Framework | Concurrency Model | System Responsibility |
| :--- | :--- | :--- | :--- |
| **`BLEEngine` & `PacketReassemblyEngine`** (`OpenRingCore`) | `CoreBluetooth`, `CommonCrypto` | Swift 6 Isolated Actors | Manages Nordic `0x98ED` GATT lifecycle, strict FIFO ordered RX notification/reset pump (`IncomingBLEAction`), GATT discovery/notify error forwarding (`handleGATTError`), 15s scan timeouts, characteristic readiness guards, AES-128-ECB PKCS#7 handshake (`0x2F`), odd Gen 3 response tags (`0x0C→0x0D` battery+charging, `0x08→0x09` 18-byte firmware block, `0x10→0x11` `bytesLeft` pagination at `64`×`512` with `progressFraction`/`progressPercent`, in-flight guard & per-page persistent incremental cursor, `0x12→0x13` uptime ACK with reboot cursor reset, `0x24→0x25` provisioning with auto-reauth), unified `syncDataAndTelemetry()` (150ms-spaced battery + optional firmware + history sync), opt-in `autoSyncOnConnect` (auto-syncs on connect from disconnected status), `< 0x41` catch-all + `didWriteValueFor:error:` logging, clean idle disconnect + persisted `lastRingUUID` foreground `reconnectLastRing()`, `HistorySyncStatus`/`syncStatuses`, and `[Tag, Len, Payload]` deframing. |
| **`AuthKeyStoring` / `KeychainAuthKeyStore` / `InMemoryAuthKeyStore`** (`OpenRingCore`) | Apple `Security` (`SecItem*`) | `Sendable` Protocol / Struct / Class | `AuthKeyStoring` protocol abstracts local 16-byte AES-128 key storage: `KeychainAuthKeyStore` persists locally (`kSecClassGenericPassword`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, service `"org.openring.auth"`, account `"ring_aes128_key"`), while `InMemoryAuthKeyStore` isolates unit tests and `TestRunner` from the host Keychain. |
| **`DiagnosticLogger`** (`OpenRingCore`) | Swift Standard Library | Swift 6 Isolated Actor | Offline, bounded ring-buffered logger (capacity `500`) capturing structured `DiagnosticEntry` records across `BLEEngine`, `SyncCoordinator`, `DatabaseService`, `LLMInferenceService`, and `OpenRingApp` with subsystem filtering and text export. |
| **`SignalProcessor`** (`OpenRingCore`) | `Accelerate` (`vDSP`) / Pure Swift | Stateless `Sendable` Enum | Computes outlier-safe adjacent-pair rMSSD (`350...1800 ms`, `|diff| <= 300 ms`), 14-day & 60-day rolling EMAs (`updateEMA14d`, `updateEMA60d`), `DEC-024` 7-contributor `SleepContributors`, 3-pillar dual-window `ReadinessContributors` (6-Hour Recovery Index, `±2.5 bpm` RHR deadband, two-sided `±0.50 °C` temp), `ScoreTier` (`85/70/60`), legacy `DEC-016` fallbacks, and heuristic sleep stage fallback when firmware hypnogram tags are absent. |
| **`DatabaseService`** (`OpenRingStorage`) | Native `libsqlite3` (`import SQLite3`) | Swift 6 Isolated Actor | Manages SQLite in WAL mode with zero external dependencies (`DEC-015`), runs `v1_initial_schema`, `v2_testable_columns`, `v3_storage_hardening`, and **`v4_dec024_scoring_v2`** migrations (raw dedupe via `ringTimestampDecisec` + partial unique index `idx_raw_dedupe`, composite `idx_raw_tag_id`, dropped redundant PK indexes, 7 additive DEC-024 columns on `daily_evaluations`), serializes savepoint-safe atomic batch writes, reports `DatabaseStats` (`temperatureCount`, `rawPacketCount`), supports `fetchRawPacketsForReprocessing(tags:afterId:limit:)`, `deleteSleepEpisode(sessionId:)`, `deleteHeuristicSleepEpisodes()`, `deleteAllSleepEpisodes()`, `pruneRawPackets(olderThanDays:)`, `checkpointWAL()`, `fetchDaytimeBiometricsSummary(forDate:)`, and unbounded `fetchDailyEvaluations(from:to:)`, serving sub-millisecond range queries & Raw Event Tag Inspector queries (`0x5A`/`0x76`/`0x58`/`0x6A`/`0x60`/`0x72` recognized; `0x43`/`0x45`/`0x49`/`0x4A`/`0x4C`/`0x4F`/`0x50`/`0x5B`/`0x5C`/`0x61`/`0x67`/`0x68`/`0x6C`/`0x6D` labeled). |
| **`SyncCoordinator` & `DailyEvaluationEngine`** (`OpenRingStorage`) | `OpenRingCore`, `DatabaseService` | Swift 6 Isolated Actors | Buffers streaming events into 64-event micro-batched `saveSyncBatch` WAL transactions (`streamBatchSize = 64`, idle debounce, stream close, `async stopSync()`), restores monotonic `sequenceId` across restarts, deduplicates raw packets by `(packetType, ringTimestampDecisec, framePayload)`, resolves `0x42`-anchored Unix timestamps, steps `0x75` (`sleep_temp`) at `30_000 ms` (30s), ingests live daytime `0x80` with `|diff| <= 300 ms` artifact rejection into `biometric_samples` (keeping `0x60` raw-archived), assembles Gen 3 `0x5A` MSB-first 30s chunks anchored to `0x76` `bedtime_period` (10×30s→5m majority downsample) + `0x58` contributors + legacy `0x4B`/`0x4E` + Gen 3 heuristic 4-stage `heuristic_sleep_...` fallback, computes `DEC-024` contributors & 14d/60d EMAs, provides chunked lossless `v3` launch auto-recompute `reprocessStoredRawPackets()` (`RawReprocessSummary`, preserving AI markdown), enforces the 3h `minimumPrimarySleepSeconds` nap guard & missing-biometric EMA protection, supports `recomputeEvaluations(from:)` EMA cascades, and emits `SyncCompletionEvent`. |
| **`LLMInferenceService` & `PromptBuilder`** (`OpenRingAI`) | `InferenceBackend` (`MockInferenceBackend` active; `LlamaCppBackend` Phase 6B) | Swift 6 Isolated Actors | Enforces foreground-only Jetsam gating (`isForeground` on `loadModel` & synthesis), formats non-diagnostic Llama-3.2 prompts with Sleep Efficiency, optional `DEC-024` Recovery Index / Latency / Restfulness rows & missing-episode guards, streams tokens, and commits summaries to SQLite before stream completion while preserving all 7 `v4` columns. |
| **`OpenRingUI` & `OpenRingApp`** | SwiftUI, SwiftUI `Charts`, `UIKit` (iOS) | `@MainActor` ViewModels & Views | 4-tab native interface (`Readiness`, `Sleep`, `Recovery`, `Settings`) with single-consumer BLE/sync fan-out in `MainTabView`, stroke-contained `ScoreGaugeView` padding, `ScoreTier` (`85/70/60`) & shared **`OvernightSourceBadge`** (`Raw Sensors` vs. `Ring Burst`) pills, crisp single-line **`Readiness Contributors`** / **`Sleep Contributors`** cards, two-sided `±0.50 °C` temperature status, single-row Readiness status bar (battery badge right next to `Oura Ring Connected` + `Sync` / `Syncing XX%` pill), historical date steppers, interactive 7d/14d/30d `TrendChartsView` (`.chartXScale(domain:)` via `TrendRange.dateDomain(endingAt:)`), Live Daytime Vitals card (Latest HR, Avg HR + range, Skin Temp), floating 5-min `RectangleMark` hypnogram bands with all-4-stage `%` breakdown, Markdown `TypewriterTextCard`, VoiceOver labels, `°F`/`°C` `TemperatureUnit` (default `°F`), streamlined Settings → dedicated **`RingConnectionView`** sub-page (`Status`, `Scan`, `Sync History`, `Disconnect`, `Pairing & Setup Guide...`) & `AdvancedSettingsView` (AES-128 keys/`0x24`, 4 file-based `.csv`/`.json` exports, Full Re-Sync, **Reprocess Stored Raw Packets**, Diagnostics + Raw Event Tag Inspector Copy/Share `.txt`, SQLite WAL stats + Raw Pruning), **About OpenRing** (App Version `0.3.3` + clickable Release Tag `v0.3.3` + `v0.3.3 → v0.4 → v1.0 → v2.0 → v3.0` Roadmap), 3-step `PairingOnboardingSheet`, graceful SQLite init recovery view, `v3` automatic launch raw recompute (`org.openring.rawReprocessVersion = 3`), `autoSyncOnConnect: true`, Keychain + persistent `UserDefaults` cursor/`lastRingUUID`, and `scenePhase` foreground `reconnectLastRing()`. |

---

## 2. BLE Bluetooth Communication Protocol Design

The Oura Ring Gen 3 (and Gen 4/5) operates a proprietary GATT profile over a Nordic Semiconductor BLE stack using a unified command/response and telemetry streaming service (`98ed0001-...`).

> **Historical Note (Superseded Pre-Phase 1 Draft):** An earlier pre-Phase 1 draft of this document hypothesized separate control/stream services (`9E5D0E00`/`9E5D0E10`), opcodes `0x0C/0x0D/0x0E` for authentication, and `SOF 0xAA` + CRC-16-CCITT framing. Those drafts were **superseded by `DEC-009` and `DEC-010`** after adopting the hardware-verified `open_oura` Nordic GATT protocol implemented across `OpenRingCore` and `OpenRingMock`.

### 2.1 GATT Service & Characteristic Mapping (`GATTConstants.swift`)

| Service Designation | Service UUID | Characteristic Identifier | Characteristic UUID | Property Permissions | Functional Role |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Oura Nordic Primary Service** | `98ed0001-a541-11e4-b6a0-0002a5d5c51b` | **Command Write** | `98ed0002-a541-11e4-b6a0-0002a5d5c51b` | Write, Write Without Response | Sends even-tagged protocol requests: auth nonce (`0x2F/0x2B`), auth response (`0x2F/0x2D`), key provisioning (`0x24`), time sync (`0x12`), paginated history sync (`0x10`), battery (`0x0C`), firmware (`0x08`), feature mode (`0x22`). |
| | | **Event & Response Notify** | `98ed0003-a541-11e4-b6a0-0002a5d5c51b` | Read, Notify | Delivers auth challenge/status (`0x2F/0x2C`, `0x2F/0x2E`), odd-tagged opcode responses (`0x0D` battery, `0x09` 18-byte firmware block, `0x13` time-sync uptime ACK, `0x25` key provisioning ACK, `0x11` history sync `bytesLeft` summary), and asynchronous history telemetry events (`tag >= 0x41`). |
| **Standard Battery Service** *(optional fallback)* | `0x180F` | **Battery Level** | `0x2A19` | Read, Notify | Passive SIG fallback (`0–100%`). Physical Gen 3 firmware does not expose `0x180F`; live battery reads use `0x0C` → `0x0D`. |
| **Device Information Service** *(optional fallback)* | `0x180A` | **Firmware Revision** | `0x2A26` | Read | Passive SIG fallback (alongside Manufacturer `0x2A29` and Model `0x2A24`). Physical Gen 3 firmware does not expose `0x180A`; live firmware reads use `0x08` → `0x09`. |

### 2.2 Discovery, Cryptographic Handshake, Key Provisioning & Sync Lifecycle (`DEC-009`, `DEC-020`)

```mermaid
sequenceDiagram
    participant App as "OpenRing Engine (iOS Central)"
    participant Ring as "Oura Ring Gen 3 (Peripheral)"

    alt First Pairing / Manual Scan
        App->>Ring: scanForPeripherals(Service 98ed0001, 15s timeout)
        Ring-->>App: Advertisement Frame (Name + RSSI)
        App->>Ring: connect(peripheral)
    else Foreground Auto-Reconnect (reconnectLastRing)
        App->>Ring: retrievePeripherals(lastRingUUID) + connect()
    end

    Ring-->>App: didConnectPeripheral
    App->>Ring: discoverServices(98ed0001, 180F, 180A) + discoverCharacteristics
    App->>Ring: setNotifyValue(true, for 98ed0003)
    Ring-->>App: WriteReady && NotifyReady && NotifyOn

    opt Factory-Reset Ring Only (Packet 0x24 -> 0x25)
        App->>Ring: 98ed0002 [0x24, 0x10, 16B AES Key] (saved in Keychain)
        Ring-->>App: 98ed0003 [0x25, 0x01, 0x00 OK] (auto-retriggers 0x2F/0x2B)
    end

    Note over App,Ring: AES-128-ECB PKCS7 Challenge-Response Handshake
    App->>Ring: 98ed0002 [0x2F, 0x01, 0x2B Nonce Req]
    Ring-->>App: 98ed0003 [0x2F, 0x10, 0x2C, 15B Nonce]
    App->>Ring: 98ed0002 [0x2F, 0x11, 0x2D, 16B AES Ciphertext]
    Ring-->>App: 98ed0003 [0x2F, 0x02, 0x2E, 0x00 OK] (persist lastRingUUID)

    Note over App,Ring: Time Sync (0x12 -> 0x13) & Telemetry (0x0C -> 0x0D, 0x08 -> 0x09)
    App->>Ring: 98ed0002 [0x12, 0x09, u64 Unix, i8 TZ half-hours]
    Ring-->>App: 98ed0003 [0x13, 4B LE ringUptime deciseconds] (reboot cursor check)
    App->>Ring: 98ed0002 [0x0C, 0x00 Battery Req]
    Ring-->>App: 98ed0003 [0x0D, percent, chargingStatus]
    Note over App: 150ms UI write spacing
    App->>Ring: 98ed0002 [0x08, 0x03, 0x00, 0x00, 0x00 Firmware Req]
    Ring-->>App: 98ed0003 [0x09, 18B: api(3) fw(3) boot(3) bt(3) mac(6)]

    Note over App,Ring: Paginated Incremental History Sync (64 events/page, up to 512 pages)
    loop While bytesLeft > 0 and pagesRequested < 512
        App->>Ring: 98ed0002 [0x10, 0x09, u32 startTs, u8 maxEvents=64, i32 flags=-1]
        Ring-->>App: 98ed0003 MTU-chunked History Events (Tag >= 0x41)
        Ring-->>App: 98ed0003 [0x11, eventsReceived, sleepProgress, u32 bytesLeft, flags]
        Note over App: Checkpoint cursor per page to UserDefaults & emit HistorySyncStatus
    end
```

Key protocol behaviors implemented in `BLEEngine.swift` (and validated on physical Oura Ring Gen 3 hardware in `v0.2-testable`):

1. **Targeted Discovery, Clean Idle Disconnect & Foreground Auto-Reconnect:**
   - `BLEEngine.startScanning(timeoutSeconds: 15)` filters exclusively for `98ed0001-a541-11e4-b6a0-0002a5d5c51b` (`CBCentralManagerScanOptionAllowDuplicatesKey: false`), publishes discovered peripherals (`DiscoveredRing` with `id`, `name`, `rssi`) via `discoveredRings`, and automatically returns from `.scanning` to `.disconnected` after 15 seconds.
   - `handleDisconnected(error:)` is separated from `handleDidFailToConnect(error:)`: routine CoreBluetooth idle/supervision disconnects (`CBError.connectionTimeout` code 6 and `CBError.peripheralDisconnected` code 7) transition cleanly to `.disconnected` with an `.info` log rather than surfacing a fatal `.error` banner.
   - Upon auth success (`0x2F/0x2E` status `0x00`), `BLEEngine` persists `activePeripheral.identifier` under `lastRingUUIDDefaultsKey` (`"org.openring.ble.lastRingUUID"` in `OpenRingApp`). Calling `reconnectLastRing()` on cold launch and `scenePhase == .active` uses `CBCentralManager.retrievePeripherals(withIdentifiers:)` (queueing `pendingAutoReconnect` if Bluetooth is not yet `.poweredOn` and respecting explicit manual `disconnect()`).
2. **Characteristic Readiness Guard, Strict FIFO RX Pump & GATT Error Forwarding:** CoreBluetooth may report characteristic discovery and notification enablement in any order. `BLEEngine` tracks `isWriteReady && isNotifyReady && isNotifyEnabled && !didStartAuthForConnection` so `0x2F/0x2B` fires deterministically once per connection, logs `writeChar.properties` on `98ed0002` discovery, forwards `didDiscoverServices`/`didDiscoverCharacteristicsFor`/`didUpdateNotificationStateFor` errors to `handleGATTError(context:error:)` (exiting `.discoveringServices`/`.authenticating` into `.error` instead of stalling), logs `didWriteValueFor:error:`, and routes all `didUpdateValueFor` notification chunks + disconnect resets synchronously through a single strict-FIFO `AsyncStream<IncomingBLEAction>` pump so MTU chunks never reorder before `PacketReassemblyEngine`.
3. **Dual Key Management (`KeychainAuthKeyStore`) & `0x24` → `0x25` Auto-Reauth:**
   - **Pre-Paired Ring:** The user imports their existing 32-character (16-byte) hex key via `SettingsView`, updating both `KeychainAuthKeyStore` and `BLEEngine.updateAuthKey(_:)`.
   - **Factory-Reset Ring:** `BLEEngine.provisionAuthKey(_:)` writes Opcode `0x24` (`[0x24, 0x10, <16B key>]`) to `98ed0002`, updates the active in-memory key, resets the incremental sync cursor to `0`, and persists the key in Apple Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`). When the ring replies with **`0x25`** (`status == 0x00`), `BLEEngine` automatically re-triggers `0x2F/0x2B` so provisioning transitions seamlessly to `.connected(authenticated: true)` without requiring a manual reconnect.
4. **Timezone-Aware Clock Sync (`0x12` → `0x13`) & Ring-Reboot Safety:** Encodes `[u64 LE unixSeconds, i8 timezoneOffsetHalfHours]` (`TimeZone.secondsFromGMT(for:) / 1800`). The ring's **`0x13`** ACK carries 4-byte LE ring uptime deciseconds at `payload[0..<4]`; if `lastSyncedRingTimestamp > ringUptime`, `BLEEngine` detects a ring reboot and resets `lastSyncedRingTimestamp = 0`.
5. **Telemetry Aggregation (`RingTelemetry`, `0x0C` → `0x0D` & `0x08` → `0x09`):**
   - **`0x0D` (Battery Response):** Parses `payload[0]` (`0–100%`) and logs optional charging status `payload[1]`.
   - **`0x09` (Firmware Response):** Parses the 18-byte Gen 3 layout `[api(3), fw(3), boot(3), bt(3), mac(6)]`, extracting firmware version from **`bytes[3..<6]`** (while logging `api`, `boot`, and `bt` versions) and falling back cleanly to 3-byte binary or printable UTF-8 ASCII payloads.
   - **`syncDataAndTelemetry()` & `autoSyncOnConnect`:** `BLEEngine.syncDataAndTelemetry(startTimestamp:includeFirmware:)` spaces `0x0C` (battery), optional `0x08` (firmware), and `0x10` (history sync) by **`150 ms`** so back-to-back GATT writes never collide on Gen 3 Nordic firmware. When `autoSyncOnConnect: true` (enabled in `OpenRingApp`), authenticating from a disconnected state waits `250 ms` for the `0x13` TimeSync ACK / reboot check and then automatically runs `syncDataAndTelemetry(includeFirmware: true)`. Standard SIG `0x180F`/`0x2A19` and `0x180A`/`0x2A26` handlers remain passive fallbacks.
6. **Paginated Incremental History Sync (`0x10` → `0x11`) & Percentage `HistorySyncStatus`:**
   - `requestHistorySync(startTimestamp: UInt32? = nil, maxEventsPerPage: UInt8 = 64, maxPages: Int = 512)` guards against duplicate in-flight requests, resumes incrementally from `lastSyncedRingTimestamp &+ 1` when `startTimestamp == nil` (or drains from `0` via **Full Re-Sync from Start (0x10)** / `resetSyncCursor()`), and emits live progress on `BLEEngine.syncStatuses: AsyncStream<HistorySyncStatus>` (`isSyncing`, `pagesCompleted`, `eventsReceived`, `bytesRemaining`, `lastSyncedRingTimestamp`, `progressFraction`, `progressPercent`).
   - `HistoryPaginationState` captures `initialBytesRemaining` on the first `0x11` summary with `bytesLeft > 0` and computes `progressFraction` (`0.0...0.99` mid-sync, `1.0` when `bytesLeft == 0`, `nil` before first `0x11`), which Readiness and Settings display as **`"Syncing XX%"`** (or `"Syncing..."` before the first `0x11`).
   - Pagination is driven directly by the ring's **`0x11`** summary packet (`[eventsReceived, sleepProgress, bytesLeft(UInt32 LE), flags]`): `bytesLeft == 0` stops immediately (even on a full page), while `bytesLeft > 0` continues draining partial pages up to `maxPages = 512` (retaining full-page heuristics on short `0x11` or `1.5 s` idle timeout).
   - `lastSyncedRingTimestamp` is checkpointed and persisted (`UserDefaults` via `syncCursorDefaultsKey = "org.openring.ble.lastSyncedRingTimestamp"`) **after every completed page** and on `cancelPagination`, so mid-sync disconnects resume instead of restarting from `0`.
7. **Unhandled Control Packet Catch-All (`< 0x41`):** Any unrecognized control or error frame (`!packet.isHistoryEvent`, including `0x2F/0x2F` auth errors) is logged with tag hex and payload hex to `DiagnosticLogger` rather than silently dropped.
8. **Background State Restoration:** `BLEEngine.start(restoreIdentifier: "OpenRingCentralRestoreID")` initializes `CBCentralManager` with a restoration identifier; full background wake & buffer-drain lifecycle validation is scheduled for **`v1.0` (Phase 8)**.

### 2.3 Wire Framing, Packet Reassembly & Event Tag Catalog (`DEC-010`)

All Oura protocol commands, responses, and history events share a uniform Length-Prefixed TLV framing transmitted over BLE GATT notifications (relying on BLE link-layer CRC-24 for transport integrity rather than an application-layer `SOF 0xAA` or CRC-16 trailer):

```text
 0                   1                   2 ... (2 + Length - 1)
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
|   Tag (1B)    |  Length (1B)  |       Payload (Length B)      |
+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+-+
```

- **Control Request / Response Frames (`Tag < 0x41`):** Even request tags receive odd (`request + 1`) responses: `0x08`→`0x09` (firmware), `0x0C`→`0x0D` (battery), `0x10`→`0x11` (history sync / `bytesLeft` summary), `0x12`→`0x13` (time sync / ring uptime ACK), `0x24`→`0x25` (set auth key ACK), plus `0x22` (feature mode) and `0x2F` (extended auth sub-opcodes `0x2B`→`0x2C`, `0x2D`→`0x2E`). Any unhandled `< 0x41` control frame is logged via the catch-all handler in `BLEEngine.processPacket`.
- **History Telemetry Events (`Tag >= 0x41`):** The first 4 bytes of `Payload` are `timestampDeciseconds: UInt32` (little-endian, 1/10th-second ticks since ring epoch), followed by the event-specific body (`rawBody`). Multiple frames may be concatenated into one BLE notification or split arbitrarily across MTU boundaries (`20–512` bytes).

#### Swift 6 Packet Reassembly Actor (`Sources/OpenRingCore/Engine/PacketReassemblyEngine.swift`)

```swift
import Foundation

public actor PacketReassemblyEngine {
    private var buffer = Data()
    private var totalBytesIngested: Int = 0
    private var totalPacketsExtracted: Int = 0
    private var totalEventsExtracted: Int = 0

    public init() {}

    /// Ingests a raw chunk from a CoreBluetooth notification and extracts all complete `[Tag, Len, Payload]` frames.
    public func ingestChunk(_ chunk: Data) -> [Packet] {
        buffer.append(chunk)
        totalBytesIngested += chunk.count

        var extractedPackets: [Packet] = []
        var index = buffer.startIndex

        while index + 2 <= buffer.endIndex {
            let tag = buffer[index]
            let declaredLen = Int(buffer[index + 1])
            let payloadStart = index + 2
            let frameEnd = payloadStart + declaredLen

            guard frameEnd <= buffer.endIndex else {
                break // Incomplete frame; wait for subsequent MTU notifications
            }

            let payload = buffer.subdata(in: payloadStart..<frameEnd)
            extractedPackets.append(Packet(tag: tag, payload: payload))
            totalPacketsExtracted += 1
            index = frameEnd
        }

        if index > buffer.startIndex {
            buffer.removeSubrange(buffer.startIndex..<index)
        }
        return extractedPackets
    }

    public func ingestAndExtractEvents(_ chunk: Data) -> [RingEvent] {
        let packets = ingestChunk(chunk)
        let events = packets.compactMap { packet -> RingEvent? in
            guard packet.isHistoryEvent else { return nil }
            return RingEvent.from(packet: packet)
        }
        totalEventsExtracted += events.count
        return events
    }

    public func reset() {
        buffer.removeAll()
    }
}
```

#### Event Tag Decoder Catalog (`RingEvent.swift` & `RawTagSummary`)

| Tag (Hex) | Event Name | Decoding Status (`v0.3.2`) | Binary Payload Layout (after 4B LE `timestampDeciseconds`) |
| :--- | :--- | :--- | :--- |
| `0x41` | `ring_start` | **Decoded (`startIndex`-safe)** | `[u32 LE reason][u8 unknown][fw a.b.c][bootloader a.b.c][api a.b.c]` |
| `0x42` | `time_sync` | **Decoded** | `[u32 LE unixSeconds]` — anchors ring deciseconds to real Unix epoch ms |
| `0x46`, `0x69`, `0x75` | `temp_event`, `temp_period`, `sleep_temp` | **Decoded & Ingested (odd-byte safe; `0x75` @ 30s)** | Series of `i16` LE centi-degrees Celsius ($\text{val} / 100.0\,^\circ\text{C}$, filtered to $[-40, 85]\,^\circ\text{C}$; decodes all `count / 2` pairs); `0x75` steps every `30_000 ms` (7×30s = 3.5 min/packet), `0x46`/`0x69` step at 5 min; persisted to `temperature_telemetry` |
| `0x5D` | `hrv_event` | **Decoded & Ingested (odd-byte safe)** | Pairs of `[u8 avg_hr_bpm, u8 avg_rmssd_ms]` per 5-minute window (6 pairs = 30 min/packet; decodes all `count / 2` pairs); persisted to `biometric_samples` |
| `0x76` | `bedtime_period` | **Decoded & Anchored (`v0.3.1.1`)** | 8B `[u32 LE startRingDeciseconds][u32 LE endRingDeciseconds]` (`BedtimePeriod`, exact multiples of 300 ds = 30s); anchors assembled `0x5A` hardware sleep stages to the real bedtime-to-wake window |
| `0x5A` | `sleep_phase_data` | **Decoded & Ingested (`v0.3.1.1`, Hardware Priority)** | 14B Gen 3 post-wake chunk (`SleepPhaseDataChunk`): `b[0]` = 0-based chunk index (`0...N`), `b[1...13]` = 13B × 4 = `52` × **30-second** epochs packed **MSB-first** (`(b>>6)&3`, `(b>>4)&3`, `(b>>2)&3`, `b&3`; `0=Deep, 1=Light, 2=REM, 3=Awake`). Trailing `0xFF` padding stripped only on the final chunk (preserving mid-night `0xFF` Awake bursts); assembled against `0x76` and majority-downsampled 10×30s → 5-minute epochs |
| `0x4B`, `0x4E` | `sleep_phase_info`, `sleep_phase_details` | **Decoded & Ingested (Legacy Hardware Priority)** | Packed 2-bit hypnogram codes (**4 stages per byte** @ 5-minute epochs); emitted by legacy Gen 2 / `MockRunner` and always supersedes overlapping heuristic episodes |
| `0x6A` | `sleep_period_info` | **Decoded & Ingested (`v0.3.1`)** | 10B per 30s nocturnal window: `[b0: avg_hr*2][b1: i8 hr_trend][b2: mzci][b3: dzci][b4: breath*8][b5: breath_var*8][b6: motion_count][b7: sleep_state][b8..9: cv u16 LE]` (`SleepPeriodInfo`); drives Gen 3 heuristic sleep fallback & motion/HR calibration |
| `0x72` | `sleep_acm_period` | **Decoded & Ingested (`v0.3.1`)** | 12B per 30s nocturnal window: `6× u16 LE` `[madTmean, madMax, madIqr, angleTmean, angleMax, angleIqr]` (`SleepAcmPeriod`); `normalizedMotionIntensity = clamp(madTmean / 200.0, 0...1)` feeds 5-min `motionIntensity` & Gen 3 heuristic sleep staging (short `< 12B` falls back to `.motion`) |
| `0x60` | `ibi_and_amplitude` | **Decoded (`v0.3.1`, archived raw)** | 14B nocturnal PPG beats: `b[0..5]` 6× IBI upper 8 bits, `b[6..11]` 6× PPG amplitudes, `b[13] & 0x0F` amplitude shift, `extra12 = b[12] | ((b[13] >> 4) << 8)` 6× 2-bit IBI LSBs (`ibi_ms = ((b[i] << 2) | lsb2) * 2`); archived losslessly in `raw_ingestion_log` (`biometric_samples` stays clean on `0x5D`/`0x80`) |
| `0x80` | `green_ibi_quality` | **Decoded & Ingested (`v0.3.1.1` `|diff| <= 300 ms` filter)** | Byte pairs (`count / 2`): `ibi_ms = (b1 & 0x07) | (b0 << 3)`, `quality = (b1 >> 3) & 0x03`. `SyncCoordinator.makeBiometricSampleFromIBI` filters beats to `300...2000 ms`, rejects adjacent jumps `|next - current| > 300 ms` (preventing motion HRV spikes), computes mean HR and adjacent-pair rMSSD + normalized PPG quality, and persists to `biometric_samples` |
| `0x47`, `0x6B` | `motion_event`, `motion_period` | **Decoded** | Per-byte daytime/general accelerometer motion intensity values (raw archival + typed `.motion` decode) |
| `0x58` | `sleep_summary_4` | **Decoded & Recognized (`v0.3.2`, `DEC-024`)** | 7B: `7× u8` Sleep Score hardware contributor vector `0...100` (`SleepSummaryContributors`, e.g. `[73, 96, 99, 76, 86, 71, 71]`); decoded in `RingEvent` and marked recognized in `RawTagSummary` |
| `0x49`, `0x4C`, `0x4F` | `sleep_summary_1..3` | **Labeled `.raw` (Gen 3 `fw 2.10.4` layouts verified)** | Post-wake Gen 3 summaries: `0x49` (4B: `2× u16 LE` `[asleep30s, awake30s]`), `0x4C` (14B: `5× u16 LE` stage/bed totals + `4× u8` `[lowestHR, efficiency, ..., avgRMSSD]`), `0x4F` (11B: wakeups/latency/temp/breath flags); persisted losslessly in `raw_ingestion_log` |
| `0x67`, `0x68` | `raw_ppg_summary`, `raw_ppg_data` | **Labeled `.raw` (`v0.3.1.1`, Gen 3 `fw 2.10.4`)** | `0x67` (8B: nocturnal PPG summary with `u32 LE` ring timestamp inside `0x76` window), `0x68` (3B: nocturnal PPG/temp auxiliary stream); persisted losslessly in `raw_ingestion_log` |
| `0x4A`, `0x50`, `0x5C`, `0x6C`, `0x6D` | `ppg_amplitude`, `activity_info` (MET bins), `sleep_session_meta`, `meas_quality`, `spo2_ibi_and_amplitude` | **Labeled `.raw` (Observed on Gen 3 `fw 2.10.4`)** | Observed during overnight physical Gen 3 triage; persisted losslessly in `raw_ingestion_log` and labeled in `RawTagSummary.tagMetadata(for:)` (`0x50` MET bins inform `v2.0` Daily Steps) |
| `0x43`, `0x45`, `0x5B`, `0x61` | `debug_log`, `debug_state`, `ble_connection`, `debug_data` | **Labeled `.raw` (Observed on Gen 3)** | Observed during physical Gen 3 triage; persisted losslessly in `raw_ingestion_log` and labeled in `RawTagSummary.tagMetadata(for:)` |
| `0x44`, `0x6F`, `0x70` | Legacy `ibi_event`, `spo2_event*` | **`.raw` (Not emitted by Gen 3 `fw 2.10.4`)** | Persisted losslessly in `raw_ingestion_log` if emitted by older/newer firmware; surfaced in Raw Event Tag Inspector |
| Any other `>= 0x41` | `unknown_0xXX` | **`.raw` (Lossless)** | Never dropped; logged raw for future firmware reverse engineering |

### 2.4 `SyncCoordinator`: Timestamp Anchoring, Daytime `0x80` Ingestion, `0x5A`+`0x76` Hardware Hypnograms & Micro-Batched Streaming

`SyncCoordinator` (`Sources/OpenRingStorage/SyncCoordinator.swift`) bridges `BLEEngine.events` to `DatabaseService` and `DailyEvaluationEngine`:

1. **`0x42`-Anchored Timestamp Resolution:** Ring event headers carry 32-bit deciseconds since ring boot/epoch (which would decode to 1970/1975 if treated naively as Unix seconds). `SyncCoordinator` pre-scans incoming batches (and persists the latest anchor across micro-batches on the actor) for `.timeSync(unixSeconds:)` (`0x42`) anchor pairs and resolves every event via `RingEvent.anchoredTimestampMs(anchorRingDeciseconds:anchorUnixSeconds:)`:
   $$\text{timestampMs} = \text{anchorUnixSeconds} \times 1000 + (\text{timestampDeciseconds} - \text{anchorRingDeciseconds}) \times 100$$
   When no `0x42` anchor has arrived yet, `SyncCoordinator` establishes a host wall-clock fallback anchor so timestamps remain anchored to current local time (never 1970/1975) and logs anchor/drift telemetry to `DiagnosticLogger`.
2. **Live Daytime `0x80` (`green_ibi_quality`) Ingestion (`|diff| <= 300 ms`):** Both batch (`processEvents(_:)`) and micro-batched streaming modes convert `.interBeatIntervals(ibiMs:quality:)` frames via `makeBiometricSampleFromIBI(baseTimestampMs:ibiMs:quality:)`, filtering valid beats to `300...2000 ms`, computing `heartRateBpm = round((60_000 / meanIbi) * 10) / 10`, computing `rmssdMs` strictly across originally adjacent valid pairs whose jump satisfies **`|next - current| <= 300 ms`** (preventing motion/missed-beat spikes such as `589 ms`), mapping per-beat quality to `[0.0, 1.0]`, and persisting directly into `biometric_samples`.
3. **Hardware-First `0x5A`+`0x76` Consolidation & Gen 3 Heuristic Fallback (`DEC-022`, `DEC-023`):**
   - **Gen 3 `0x5A` + `0x76` Assembly:** On physical Oura Ring Gen 3 (`fw 2.10.4`), post-wake finalization emits `0x5A` (`sleep_phase_data` 14B MSB-first 30-second chunks) alongside `0x76` (`bedtime_period` 8B). `SyncCoordinator` orders chunks by `packetIndex`, strips trailing `0xFF` padding only on the final chunk, anchors the timeline to `0x76`'s `startRingDeciseconds`..`endRingDeciseconds` window (never `0x5A`'s noon generation timestamp), majority-downsamples every 10× 30-second slots into 5-minute epochs, persists `sleep_<startMs>` with exact stage durations and ordered `[SleepStage]` arrays, and supersedes any overlapping `heuristic_sleep_...` row.
   - **Legacy `0x4B`/`0x4E` & Gen 3 Heuristic Fallback:** Legacy 5-minute `0x4B`/`0x4E` packets (`MockRunner` / Gen 2) consolidate through `SleepSessionAccumulator`. Whenever post-wake `0x5A`/`0x76` packets have not yet arrived, `SyncCoordinator` buckets 30s `0x72` (`normalizedMotionIntensity`) and `0x6A` (`motionCount / 30.0` + HR fallback) onto 5-minute bins, writes real `motionIntensity` onto `0x5D` `biometric_samples`, clusters contiguous nocturnal windows (`<= 30m` gap), and classifies 4-stage `heuristic_sleep_<startMs>` hypnograms via `SignalProcessor.classifySleepStageHeuristic` calibrated on nocturnal **median (p50) HR**. `SleepViewModel` sets `usedHardwareHypnogram = !episode.sessionId.hasPrefix("heuristic_sleep_")` so `SleepArchitectureView` honestly labels hardware vs. Gen 3 heuristic stages.
4. **64-Event Micro-Batched Streaming, Lossless `v3` Auto-Recompute (`reprocessStoredRawPackets`) & `syncCompletions`:** Rather than issuing per-packet SQLite commits during live BLE streaming, `startSync(from:)` buffers incoming `RingEvent`s in `pendingStreamEvents` and flushes them atomically via `processEvents(_:)` → `database.saveSyncBatch(...)` whenever the buffer reaches `streamBatchSize` (default **`64`** events), when the idle debounce timer (`streamFlushDebounceNanoseconds = 500_000_000`, 500 ms) fires, when the stream closes, or when `await stopSync()` is invoked. `SyncCoordinator` restores `eventsProcessedCount` from `fetchMaxRawSequenceId() + 1` across app restarts, tags each `RawIngestionRecord` with `ringTimestampDecisec` for `v3_storage_hardening` deduplication, and exposes **`reprocessStoredRawPackets(resetDerivedData:recomputeEvaluations:)`** (paging through `[0x42, 0x46, 0x4B, 0x4E, 0x58, 0x5A, 0x5D, 0x60, 0x69, 0x6A, 0x72, 0x75, 0x76, 0x80]` in 2,000-row chunks without duplicating raw rows). At launch, `OpenRingApp` runs a one-time **`v3` auto-recompute** (`org.openring.rawReprocessVersion = 3`) that rebuilds stored episodes and recalculates `DEC-024` evaluations while preserving per-day `aiSynthesisMarkdown` & `aiModelTag`; users can also trigger reprocessing on demand in **Settings → Advanced Options**. Each flushed/reprocessed batch emits `SyncCompletionEvent` so `MainTabView` refreshes all 4 tabs and Settings counters automatically.

---

## 3. Data Architecture: Native SQLite3 WAL Schema Design (`DEC-015`)

OpenRing uses Apple's native `libsqlite3` C-API (`import SQLite3`) inside the isolated `DatabaseService` actor (`Sources/OpenRingStorage/DatabaseService.swift`), with **zero external package dependencies** (superseding the earlier `GRDB.swift` draft).

Connections are opened with `SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX` (or `:memory:` for unit tests) and configured with:

```sql
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;
PRAGMA foreign_keys = ON;
-- Plus sqlite3_busy_timeout(db, 5000)
```

### Schema Migrations (`v1_initial_schema`, `v2_testable_columns`, `v3_storage_hardening` & `v4_dec024_scoring_v2`)

Migrations are tracked in `schema_migrations` and executed transactionally with automatic rollback on failure. Migration `v2_testable_columns` adds `daily_evaluations.temperatureBaseline` and `sleep_episodes.sleepStagesEncoded` idempotently via `PRAGMA table_info(...)`. Migration **`v3_storage_hardening`** drops redundant `PRIMARY KEY` shadow indexes (`idx_samples_timestamp`, `idx_temp_timestamp`), adds composite `idx_raw_tag_id ON raw_ingestion_log(packetType, id DESC)`, adds nullable `ringTimestampDecisec INTEGER`, removes any pre-existing non-null raw duplicates, and creates partial unique index `idx_raw_dedupe ON raw_ingestion_log(packetType, ringTimestampDecisec, framePayload) WHERE ringTimestampDecisec IS NOT NULL` (used with `INSERT OR IGNORE`). Migration **`v4_dec024_scoring_v2`** (`v0.3.2`) adds 7 nullable columns to `daily_evaluations` guarded per-column by `PRAGMA table_info(daily_evaluations)` (`rhr_baseline_60d`, `hrv_baseline_60d`, `sleep_duration_baseline_14d`, `sleep_duration_baseline_60d`, `recovery_index_hours`, `sleep_contributors_json`, `readiness_contributors_json`) for lossless `v3 → v4` upgrades.

```sql
-- Migration Tracking Table
CREATE TABLE IF NOT EXISTS schema_migrations (
    version TEXT PRIMARY KEY,
    applied_at INTEGER NOT NULL
);

-- =========================================================================
-- Migration v1_initial_schema
-- =========================================================================

-- 1. Raw Ingestion Stream Log (Immutable lossless audit trail of BLE events)
CREATE TABLE IF NOT EXISTS raw_ingestion_log (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    receivedTimestamp INTEGER NOT NULL, -- Unix Epoch ms
    packetType INTEGER NOT NULL,        -- Oura tag byte (e.g. 0x5D, 0x46, 0x4B)
    sequenceId INTEGER NOT NULL,
    framePayload BLOB NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_raw_sequence
    ON raw_ingestion_log (sequenceId, receivedTimestamp);

-- 2. High-Frequency Parsed Biometrics (5-Minute Windows)
CREATE TABLE IF NOT EXISTS biometric_samples (
    timestamp INTEGER PRIMARY KEY,      -- Anchored Unix Epoch ms
    heartRateBpm REAL NOT NULL,
    rmssdMs REAL NOT NULL,
    motionIntensity REAL NOT NULL,
    ppgSignalQuality REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_samples_timestamp
    ON biometric_samples (timestamp);

-- 3. Nocturnal Skin Temperature Telemetry
CREATE TABLE IF NOT EXISTS temperature_telemetry (
    timestamp INTEGER PRIMARY KEY,      -- Anchored Unix Epoch ms
    rawCelsius REAL NOT NULL,
    baselineOffsetCelsius REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_temp_timestamp
    ON temperature_telemetry (timestamp);

-- 4. Consolidated Sleep Episodes (with v2 hardware stage column)
CREATE TABLE IF NOT EXISTS sleep_episodes (
    sessionId TEXT PRIMARY KEY,
    startTime INTEGER NOT NULL,         -- Anchored Unix Epoch ms
    endTime INTEGER NOT NULL,           -- Anchored Unix Epoch ms
    durationSeconds INTEGER NOT NULL,
    efficiencyRatio REAL NOT NULL,
    deepSleepSeconds INTEGER NOT NULL,
    remSleepSeconds INTEGER NOT NULL,
    lightSleepSeconds INTEGER NOT NULL,
    awakeSeconds INTEGER NOT NULL,
    lowestHeartRate INTEGER NOT NULL,
    averageHeartRate REAL NOT NULL,
    averageRmssd REAL NOT NULL,
    temperatureDeviation REAL NOT NULL,
    sleepStagesEncoded TEXT             -- Added by v2_testable_columns (encoded [SleepStage])
);
CREATE INDEX IF NOT EXISTS idx_sleep_start ON sleep_episodes (startTime);
CREATE INDEX IF NOT EXISTS idx_sleep_end   ON sleep_episodes (endTime);

-- 5. Daily Evaluated Scores, 14-Day EMA Baselines & AI Synthesis
CREATE TABLE IF NOT EXISTS daily_evaluations (
    evaluationDate TEXT PRIMARY KEY,    -- ISO 8601 local wake date: 'YYYY-MM-DD'
    readinessScore INTEGER NOT NULL,
    sleepScore INTEGER NOT NULL,
    rhrBaseline REAL NOT NULL,
    hrvBaseline REAL NOT NULL,
    temperatureBaseline REAL,           -- Added by v2_testable_columns (14-day rolling EMA °C)
    aiSynthesisMarkdown TEXT,
    aiModelTag TEXT,
    generatedAt INTEGER NOT NULL        -- Unix Epoch ms
);
```

### Key `DatabaseService` Queries & Transactional Guarantees

- **Savepoint-Safe Transactions:** `beginTransaction()`, `commitTransaction()`, `rollbackTransaction()`, and `performTransaction(_:)` track nesting depth (issuing `BEGIN TRANSACTION` / `COMMIT` / `ROLLBACK` at depth 0 and `SAVEPOINT sp_N` / `RELEASE SAVEPOINT` / `ROLLBACK TO` when nested). `saveSyncBatch(rawPackets:biometrics:temperatures:sleepEpisodes:)` persists an entire sync burst atomically.
- **Date-Matched Primary Sleep Lookup:** `fetchSleepEpisode(forDate:timeZone:)` matches episodes whose local wake-up date equals `"YYYY-MM-DD"` and selects the longest duration episode so daytime naps never displace primary nocturnal sleep on the dashboard or in AI prompts.
- **Storage Telemetry, Maintenance & Trend Queries:**
  - `fetchDatabaseStats()` returns `DatabaseStats(biometricCount:temperatureCount:sleepCount:evalCount:rawPacketCount:sizeKB:)` surfaced under **Settings → Advanced Options → Local Database (SQLite WAL)**.
  - `pruneRawPackets(olderThanDays:now:)` deletes old `raw_ingestion_log` rows and runs `PRAGMA wal_checkpoint(TRUNCATE)`.
  - `fetchDailyEvaluations(from:to:)` (ASC, unbounded) and unbounded `fetchAllDailyEvaluations()` power 7d/14d/30d `TrendChartsView` and exports; `fetchDaytimeBiometricsSummary(forDate:timeZone:)` aggregates awake HR/temperature samples for a local calendar day while excluding all overlapping sleep/nap windows.
- **Raw Event Tag Inspector Queries:**
  - `fetchRawTagSummaries() -> [RawTagSummary]`: Aggregates `raw_ingestion_log` by `packetType`, returning event counts, latest timestamp, latest 32-byte lowercase hex preview (`RawIngestionRecord.formatHexPreview`), human-readable tag name, and `isRecognized` classification (`RawTagSummary.tagMetadata(for:)`, including labeled Gen 3 `.raw` tags `0x43`, `0x45`, `0x5B`, `0x61`).
  - `fetchRecentRawEvents(limit: Int = 50) -> [RawIngestionRecord]`: Returns the most recent persisted packets with formatted `hexPayload` previews for live triage in `SettingsView`.
- **Verified Query Performance:** 30-day 5-minute range query (`8,640` samples) verified at **`~0.72 ms`** (well inside the `< 10 ms` NFR target).

---

## 4. Local Analytics Engine & Edge AI Architecture

The Analytics Engine processes telemetry in two stages: deterministic signal processing (DSP) in `SignalProcessor` and `DailyEvaluationEngine` to compute physiological baselines and scores, followed by foreground-gated LLM synthesis in `LLMInferenceService`.

### 4.1 Deterministic DSP & Scoring Formulations (`DEC-024`, Amending `DEC-016`)

1. **HRV (rMSSD) Calculation:** Given a series of inter-beat intervals $IBI = [x_1, x_2, \dots, x_N]$ in milliseconds, `SignalProcessor.computeRmssd(ibiSeries:)` computes successive differences strictly across **originally adjacent** valid beats where both $x_i, x_{i+1} \in [350, 1800]\text{ ms}$ and $|x_{i+1}-x_i| \le 300\text{ ms}$ (preventing dropped outliers from creating spurious beat-to-beat diffs):
   $$\text{rMSSD} = \sqrt{\frac{1}{M}\sum_{(i, i+1) \in \mathcal{V}}(x_{i+1}-x_i)^2}$$

2. **7-Contributor Sleep Score (`SleepContributors`, $S_{\text{sleep,v2}} \in [0, 100]$, `DEC-024`):**
   $$S_{\text{sleep,v2}} = \text{clamp}_{[0,100]}\!\left(\text{round}\!\left(\sum_{i=1}^{7} w_i \cdot c_i\right)\right)$$
   - **Total Sleep (`0.30`):** `100` for `7–9 h` (`420–540 min`), linear ramp below `7 h`, gentle taper above `10 h`.
   - **Efficiency (`0.15`):** `100` at `≥ 85%`, linear below.
   - **Deep Sleep (`0.15`):** `60%` proportion (`13–23%`) + `40%` duration floor (`60 min`).
   - **REM Sleep (`0.15`):** `20–25%` of total sleep.
   - **Latency (`0.08`):** U-curve — `100` for `10–20 min`; penalizes `< 10 min` and `> 20 min` (`85` neutral if `nil`).
   - **Timing (`0.07`):** `100` for local sleep midpoint `12:00 AM – 3:00 AM` (`-15 pts/hr` outside, `85` neutral if `nil`).
   - **Restfulness (`0.10`):** Penalizes nocturnal wake transitions (`> 0.5/hr`) and high-motion bursts. *(See [`Math_Logic.md`](Math_Logic.md) for full piecewise equations and legacy `DEC-016` reference.)*

3. **3-Pillar Dual-Window Readiness Score (`ReadinessContributors`, $S_{\text{readiness,v2}} \in [0, 100]$, `DEC-024`):**
   - **Recovery Pillar (`45%`):** HRV Balance (`60%` acute vs. 14d EMA + `40%` 14d vs. 60d slow EMA `updateEMA60d`, `α = 2/61`), RHR (`±2.5 bpm` deadband, `-12 pts/bpm` elevated above `+2.5 bpm`, `-5 pts/bpm` outlier guard below `-10.0 bpm`), and **Recovery Index ("6-Hour Rule")** (`computeRecoveryIndexHours` from timestamped nocturnal `0x5D` HR: `≥ 6.0 h` post-minimum → `100`, decaying to `40` at `≤ 0.5 h`).
   - **Sleep Pillar (`35%`):** `65%` previous night's `SleepContributors.compositeScore` + `35%` **Sleep Balance** (14d vs. 60d slow sleep duration baseline).
   - **Body Balance Pillar (`20%`):** **Two-sided** nocturnal skin temperature deviation (`|ΔT| <= 0.50 °C` → `100`, `-10 pts / 0.10 °C` beyond `±0.50 °C` in either direction) + optional nocturnal respiratory rate deviation (`±1.0 brpm` band).
   - **Qualitative Tiers (`ScoreTier`):** `85–100` **Optimal**, `70–84` **Good**, `60–69` **Fair**, `0–59` **Pay Attention**.

4. **Dual-Window EMAs, 3-Hour Nap Guard, Backfill Cascades & Evaluation Isolation (`DailyEvaluationEngine`):**
   - `rhrBaseline`/`rhrBaseline60d`, `hrvBaseline`/`hrvBaseline60d`, `sleepDurationBaseline14d`/`sleepDurationBaseline60d`, and `temperatureBaseline` update nightly via 14-day (`α = 2/15`) and 60-day (`α = 2/61`) EMAs and persist on `daily_evaluations` (`v4_dec024_scoring_v2`). When nocturnal biometrics or temperatures are absent for an episode, `DailyEvaluationEngine` carries forward `priorEvaluation`'s real baselines unchanged rather than pulling EMAs toward synthetic defaults.
   - **Enforced 3-Hour Daytime Nap Guard (`minimumPrimarySleepSeconds = 10_800`):** Episodes shorter than 3 hours still persist their own nocturnal vitals onto `sleep_episodes`, but **never** create/overwrite `daily_evaluations` or alter EMA baselines (`evaluateSleepSession` returns `evaluation: DailyEvaluationRecord?`).
   - **Historical Backfill Cascade (`recomputeEvaluations(from:timeZone:)`):** Replays each day's longest primary sleep episode chronologically to recompute cascading 14d/60d EMAs and `DEC-024` contributors while preserving each day's existing `aiSynthesisMarkdown` and `aiModelTag` (prior days' AI syntheses are never copied forward).

### 4.2 Edge LLM Prompting, Dual-Backend Service & `v0.3.3` vs `v0.4` (Phase 6B)

#### System Prompt & Biometric Table (`PromptBuilder.swift`)

`PromptBuilder.buildPrompt(evaluation:episode:)` formats Llama-3.2 special tokens, enforces non-diagnostic wellness boundaries (`DEC-005`), and appends optional `DEC-024` rows (`Recovery Index`, `Sleep Latency Score`, `Sleep Restfulness Score`) when present. When `episode == nil` (or RHR/HRV is missing), affected rows safely render `"N/A (No sleep episode synced)"` / `"Unavailable"` rather than fabricated zeros.

```text
<|begin_of_text|><|start_header_id|>system<|end_header_id|>
You are the OpenRing Local Engine, an offline physiological analysis system.
You specialize in sports science, autonomic nervous system balance, and sleep hygiene.
Synthesize the user's daily metrics objectively without diagnostic claims or clinical hedging.
Structure your analysis into three concise paragraphs:
1. Autonomic Load: Interpret resting heart rate and HRV relative to baseline.
2. Sleep Architecture: Assess deep, REM, and total duration against recovery needs.
3. Actionable Recovery Protocol: Provide recommendations for training pacing and rest.
Keep the total output under 140 words.<|eot_id|>
<|start_header_id|>user<|end_header_id|>
Computed Biometric Status:
| Metric | Last Night | 14-Day Baseline | Status Delta |
|---|---|---|---|
| Resting Heart Rate (RHR) | 61 bpm | 53 bpm | Elevated (+8 bpm) |
| HRV (rMSSD) | 32 ms | 54 ms | Suppressed (-40.7%) |
| Total Sleep Duration | 5h 50m | 7h 00m (Target) | Deficit (-70m) |
| Sleep Efficiency | 82.5% | 85% (Target) | Low (-2.5%) |
| Deep Sleep Duration | 38 min | 90 min (Target) | Low (-52 min) |
| REM Sleep Duration | 72 min | 90 min (Target) | Low (-18 min) |
| Thermal Deviation | +0.55 C | 0.00 C | Elevated (Strain) |
| Readiness Index | 54 / 100 | 85 / 100 | Critical Recovery |
| Sleep Score | 68 / 100 | 85 / 100 | Fragmented Rest |

Generate recovery synthesis.<|eot_id|>
<|start_header_id|>assistant<|end_header_id|>
```

#### Dual-Backend Inference Architecture (`OpenRingAI`)

`LLMInferenceService` (`Sources/OpenRingAI/Service/LLMInferenceService.swift`) wraps an abstract `InferenceBackend` actor protocol (`isLoaded`, `modelTag`, `isSimulated`, `backendDisplayName`, `loadModel(at:)`, `unloadModel()`, `generate(prompt:maxTokens:)`) and enforces:

- **Foreground-Only Jetsam Gate:** Both `loadModel(at:)` and `synthesizeDailyRecovery(for:maxTokens:)` / `streamCustomPrompt(_:maxTokens:)` throw `InferenceError.backgroundExecutionBlocked` whenever `isForeground == false`. `OpenRingApp` forwards `@Environment(\.scenePhase)` to `setForeground(_:)` and observes `UIApplication.didReceiveMemoryWarningNotification` to invoke `unloadModel()`.
- **Deadlock-Safe Concurrency:** Generation-scoped `beginGeneration()` / `finishGeneration(_:)` clears `isBusy` cleanly on throws, cancellations (`onTermination`), and normal completion.
- **Pre-`finish()` SQLite Persistence:** `synthesizeDailyRecovery(for:)` fetches the date-matched `SleepEpisodeRecord` (`database.fetchSleepEpisode(forDate:)`), streams tokens, commits the updated `DailyEvaluationRecord` (preserving `temperatureBaseline` and all 7 `v4` DEC-024 fields while refreshing `generatedAt`), and clears `isBusy` **before** calling `continuation.finish()`.
- **Honest Backend Metadata (`backendStatus()`):** Surfaces `(modelTag, displayName, isSimulated, isLoaded)` directly to `CoachViewModel` and `SettingsViewModel`.

| Component | Current Status (`v0.3.3` / `0.3.3`) | Target (`v0.4` / Phase 6B & `v1.0`) |
| :--- | :--- | :--- |
| **`MockInferenceBackend`** | **Active in `OpenRingApp` & Tests.** `modelTag = "simulated-mock-v0.1"`, `isSimulated = true`, `backendDisplayName = "Simulated AI (Mock Backend — On-Device llama.cpp Deferred)"`. Explicitly flagged with a simulated-AI banner in `RecoveryCoachView` and `SettingsView`. | Retained exclusively for sub-second hermetic unit/CI testing (`DEC-017`). |
| **`LlamaCppBackend`** | **Phase 6A Scaffold Stub (`isSimulated = true`).** Validates `.gguf` file paths and implements the `InferenceBackend` contract without linking native C++ `llama.cpp`. | Links `llama.cpp` + Metal GPU backend to load user-downloaded, SHA-256-verified `.gguf` weights (`Llama-3.2-3B-Instruct-Q4_K_M` `~2.02 GB` on 8 GB+ RAM + `increased-memory-limit`, or `Llama-3.2-1B-Instruct-Q4_K_M` `~0.80 GB` on 4–6 GB RAM via `ProcessInfo.physicalMemory`; `isSimulated = false`). **`v2.0`:** opt-in in-app updater for newer similarly-sized models (`DEC-021`). |
| **Model Delivery & `v1.0` Packaging** | Mandatory `.gguf` Copy Bundle Resources entry removed from `OpenRing.xcodeproj` so physical iPhone deployment succeeds out of the box with zero downloads (`DEC-019`). | **No bundled `.gguf` in git/app binary (`DEC-021`).** Explicit user-triggered in-app downloader stores verified `.gguf` in `Application Support/openring/models/` (`isExcludedFromBackup = true`); `v1.0` targets open-source **Xcode sideload** with `Assets.xcassets` + 1024×1024 `AppIcon` (App Store submission deferred post-`v1.0`). |

---

## 5. Security, Observability, Reliability & `v0.4` / `v1.0` / `v2.0` / `v3.0` Deferred Scope

### 5.1 Keychain Persistence & Offline Diagnostics (`DEC-019`)

- **`KeychainAuthKeyStore` (`Sources/OpenRingCore/Crypto/KeychainAuthKeyStore.swift`):** Stores and retrieves the 16-byte AES-128 Oura authentication key via Apple `SecItemCopyMatching` / `SecItemAdd` / `SecItemUpdate` / `SecItemDelete` under `kSecClassGenericPassword` with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (never synced to iCloud Keychain, preserving local device sovereignty). `OpenRingApp` calls `loadOrCreateKey()` at startup so both imported hex keys and `0x24`-provisioned keys persist across force-quit and relaunch.
- **`DiagnosticLogger` (`Sources/OpenRingCore/Diagnostics/DiagnosticLogger.swift`):** Isolated Swift 6 actor implementing a bounded 500-entry in-memory ring buffer across five subsystems (`BLEEngine`, `SyncCoordinator`, `DatabaseService`, `LLMInferenceService`, `OpenRingApp`) with ISO-8601 formatted text export (`exportText(subsystem:)`) and zero disk/network exfiltration.
- **In-App Inspection (`SettingsView` → `AdvancedSettingsView`) & CI (`.github/workflows/ci.yml`):** **Settings → Advanced Options** exposes **Local Diagnostic Logs & Raw Packets** (`DiagnosticsInspectorSheet`, with **Copy Report & Share `.txt`** on both Subsystem Logs and Raw Event Tag Inspector), AES-128 key/provisioning controls, 4 file-based `.csv`/`.json` exports, Full Re-Sync, **Reprocess Stored Raw Packets**, and SQLite WAL stats + Raw Packet pruning. GitHub Actions (`.github/workflows/ci.yml`) enforces repo hygiene (no committed `DEVELOPMENT_TEAM`, `*.gguf`, or `*.pkg`), manifest/project linting, `swift test`, and iOS Simulator `xcodebuild` on every push and PR.

### 5.2 Reliability, Security & Edge Case Matrix

| Operational Fault Vector | Underlying Cause | Mitigation Strategy | Implementation Status |
| :--- | :--- | :--- | :--- |
| **Out-of-Memory (Jetsam) Termination** | Edge AI allocates memory concurrently with background BLE tasks or under system memory pressure. | **Execution Gating & Memory Pressure Unload:** `LLMInferenceService` rejects `loadModel` and synthesis when `isForeground == false` (`@Environment(\.scenePhase)`); `didReceiveMemoryWarningNotification` calls `unloadModel()`. | **Implemented (`v0.1-testable`–`v0.3`)**; re-benchmark with real `~1.85–2.2 GB` weights in **`v0.4` (Phase 6B)**. |
| **Characteristic Discovery Race & Auth Loop** | CoreBluetooth delivers `writeUUID`/`notifyUUID` discovery and notify-enable callbacks out of order. | **Readiness Gate:** `BLEEngine` waits until `isWriteReady && isNotifyReady && isNotifyEnabled && !didStartAuthForConnection` before sending `[0x2F, 0x01, 0x2B]`. | **Implemented (`v0.1-testable`).** |
| **Routine Background / Idle BLE Disconnects** | Ring drops idle BLE links in background (`CBError.connectionTimeout` / `.peripheralDisconnected`), showing error banners and forcing manual rescans. | **Clean Idle Classification & Foreground Auto-Reconnect:** Map `CBError` codes 6 & 7 to `.disconnected`, persist `lastRingUUID`, and call `reconnectLastRing()` via `retrievePeripherals(withIdentifiers:)` on `.active` foreground return (respecting manual `disconnect()`). | **Implemented (`v0.2-testable`).** |
| **Unanchored Ring Epoch Timestamps** | Oura ring deciseconds reflect ring uptime/epoch rather than Unix wall clock. | **`0x42` Time-Sync Anchoring:** `SyncCoordinator` anchors via `.timeSync` (`0x42`) with batch pre-scan and host wall-clock fallback, preventing 1970/1975 records. | **Implemented (`v0.1-testable`).** |
| **Unknown Firmware Event Tags & Gen 3 Post-Wake `0x5A`/`0x76`/`0x58` Hypnograms** | Oura Gen 3 (`fw 2.10.4`) emits overnight sensor packets (`0x6A`, `0x72`, `0x60`) and post-wake (~3–4h) 14B MSB-first 30s `0x5A` chunks anchored by `0x76` `bedtime_period` + 7B `0x58` contributors (plus `.raw` summary/PPG tags `0x49`/`0x4C`/`0x4F`/`0x67`/`0x68`). | **Lossless Raw Archival, `0x5A`+`0x76` Assembly, `0x58` Decoder & `v3` Auto-Recompute (`DEC-022`, `DEC-023`, `DEC-024`):** Assemble `0x5A` MSB-first 30s chunks against `0x76` bedtime windows (10×30s→5m majority downsample), decode `0x58` contributors & `0x6A`/`0x72`/`0x60` + `0x75` 30s spacing, keep heuristic 4-stage fallback until post-wake `0x5A` arrives, filter `0x80` jumps `|diff| <= 300 ms`, label all `.raw` tags with Copy/Share `.txt`, and run lossless `v3` launch auto-recompute `reprocessStoredRawPackets()`. | **Implemented & validated (`v0.3.2`)**; future firmware tags continue archiving losslessly. |
| **Mid-Transfer Disconnections** | RF interference or ring moved out of BLE range during `0x10` → `0x11` paginated flash draining. | **Non-Destructive Per-Page Incremental Cursor (`DEC-021`):** Client-side per-page `UserDefaults` cursor checkpointing + `0x13` ring-reboot reset resumes cleanly without mutating or wiping ring flash pointers. | **Implemented (`v0.2-testable`–`v0.3.2`) & locked as `v1.0` design (`DEC-021`).** |
| **Background State Restoration** | iOS suspends or evicts the app between overnight proximity syncs. | **`centralManager(_:willRestoreState:)` Lifecycle:** Restore bonded peripherals, reconnect, and complete `< 30 s` background flushes within `30–60 MB` RAM. | **Scaffolded (`OpenRingCentralRestoreID`); foreground auto-reconnect + `autoSyncOnConnect` in `v0.3.1`+, full background wake validation scheduled for `v1.0` (Phase 8).** |
| **Local Storage & Biometric Air-Gap Hardening** | Physical device extraction or unintended biometric network egress. | **Native Apple File Protection & Air-Gap Audit (`DEC-006` amendment, `DEC-021`):** Open SQLite with `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` + `FileProtectionType.completeUnlessOpen` (hardware AES-256, zero external deps per `DEC-015`, writable during locked-screen `willRestoreState` syncs); verify zero biometric/telemetry egress (sole network call is explicit user-triggered SHA-256 `.gguf` model download in `v0.4`). | **Static zero-network code verified (`v0.3.3`)**; native File Protection & air-gap verification **scheduled for `v1.0` (Phase 8 Xcode sideload)**. |

---
