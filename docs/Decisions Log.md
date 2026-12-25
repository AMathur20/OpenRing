# OpenRing: Major Decisions Log

This document records all key architectural, technical, product, and regulatory decisions made during the design and development of the OpenRing application.

---

## Decision Summary Table

| ID | Title | Status | Date | Area |
| :--- | :--- | :--- | :--- | :--- |
| **DEC-001** | Native iOS Platform (Swift 6 & SwiftUI) | **Accepted** | 2026-09-16 | Platform & Architecture |
| **DEC-002** | Local Persistence via SQLite (GRDB.swift in WAL Mode) | **Superseded by DEC-015** | 2026-09-16 | Storage & Data Architecture |
| **DEC-003** | Isolated Swift Actor Concurrency Model | **Accepted** | 2026-09-16 | Concurrency & Safety |
| **DEC-004** | On-Device 4-Bit LLM Selection for Recovery Coaching *(Amended by DEC-025: Qwen3-1.7B/4B Apache 2.0)* | **Accepted (Amended)** | 2026-09-16 | Edge AI & Inference |
| **DEC-005** | Strict Functional Wellness Framing (Rejection of Clinical Models) | **Accepted** | 2026-09-16 | Regulatory & Compliance |
| **DEC-006** | Zero-Telemetry Biometric Air-Gap & Opt-In Model Download (`Amended by DEC-021`) | **Accepted (Amended)** | 2026-09-16 | Privacy & Security |
| **DEC-007** | Segregated Memory Footprints: Foreground-Only Inference | **Accepted** | 2026-09-16 | Performance & Systems |
| **DEC-008** | Phased Development Roadmap Starting with Phase 1 Clarifications | **Accepted** | 2026-09-16 | Process & Methodology |
| **DEC-009** | BLE Cryptographic Handshake (AES-128-ECB PKCS#7 & GATT 0x98ED) | **Accepted** | 2026-09-16 | BLE Protocol |
| **DEC-010** | Sensor Payload Framing & Event Decoders (0x41+ Tag System) | **Accepted** | 2026-09-16 | Data Decoding |
| **DEC-011** | On-Device Sleep Staging Recovery (Hardware Hypnogram + Fallback) | **Accepted** | 2026-09-16 | Biometric DSP |
| **DEC-012** | Edge LLM Runtime: `llama.cpp` with GGUF Weights *(Amended by DEC-021 & DEC-025)* | **Accepted (Amended)** | 2026-09-16 | Edge AI |
| **DEC-013** | Dual Testing Strategy (Mock Peripheral & iPhone 16 + Gen 3 Ring) | **Accepted** | 2026-09-16 | Testing & Tooling |
| **DEC-014** | License Selection: GNU GPLv3 with App Store & Google Play Exception | **Accepted** | 2026-09-17 | Legal & Licensing |
| **DEC-015** | Native SQLite3 WAL Engine Layer (Zero External Dependencies) | **Accepted** | 2026-09-17 | Storage & Concurrency |
| **DEC-016** | Deterministic Sleep Score Math & Morning Wake-Up Attribution *(Amended by DEC-024)* | **Accepted (Amended)** | 2026-09-17 | Biometric DSP & Scoring |
| **DEC-017** | Dual-Backend Edge AI Engine & Foreground Jetsam Defense | **Accepted** | 2026-09-18 | Edge AI & Testing |
| **DEC-018** | Native SwiftUI Modular Architecture, 4-Tab Navigation & Semantic Theming | **Accepted** | 2026-09-18 | UI & App Architecture |
| **DEC-019** | Testable-First Milestone (`v0.1-testable`), Keychain Auth Persistence & Diagnostic Observability | **Accepted** | 2026-12-15 | Scoping, Security & Observability |
| **DEC-020** | Gen 3 Hardware-Triage Protocol Fixes, Incremental Sync, Auto-Reconnect & Daytime `0x80` IBI (`v0.2-testable`) | **Accepted** | 2026-12-18 | BLE Protocol, Sync & Storage |
| **DEC-021** | `v1.0`/`v2.0` Roadmap Lock-In: Opt-In GGUF Downloader, `completeUnlessOpen` Encryption, Non-Destructive Cursor, Sideload & Settings UX | **Accepted** | 2026-12-18 | Edge AI, Security, UX & Release |
| **DEC-022** | Gen 3 `fw 2.10.4` Overnight Sleep Synthesis, Lossless Reprocessing, Auto-Sync UX & `v2.0`/`v3.0` Steps + Apple Health (`v0.3.1`) | **Accepted** | 2026-12-19 | Decoders, Sleep DSP, UX & Roadmap |
| **DEC-023** | Gen 3 `0x5A` MSB-First 30s + `0x76` Bedtime Hypnogram Assembly, `0x80` Artifact Filter, v2 Auto-Heal & `RingConnectionView` (`v0.3.1.1`) | **Accepted** | 2026-12-19 | Decoders, DSP, Storage & UI |
| **DEC-024** | Scoring Calibration v2: 7-Contributor Sleep Score & Multi-Window Readiness Model (`v0.3.2`, Amends `DEC-016`) | **Implemented (`v0.3.2`)** | 2026-12-20 | Biometric DSP & Scoring |
| **DEC-025** | Phase 6B On-Device Edge AI: `llama.cpp` `b13556` Metal GPU, Apache 2.0 Qwen3-1.7B/4B (`/no_think`) & Automatic Mock Fallback (`v0.4`) | **Accepted & Implemented (`v0.4`)** | 2026-12-20 | Edge AI, Privacy & UI |
| **DEC-026** | Edge AI Profiling, Pre-Night EMA Prompts, `0x6A` Respiratory Rate, Structural Decoders, BLE Hardening & `AboutOpenRingView` (`v0.5`) | **Accepted & Implemented (`v0.5`)** | 2026-12-20 | Telemetry, Decoders, BLE & UX |
| **DEC-027** | Roadmap Reprioritization: Daily Steps, 5th Tab Workout Tracking & Oura Ring Gen 4 / Gen 5 (`v3.0`) *(Shifted in DEC-028)* | **Accepted** | 2026-12-23 | Product Roadmap & Hardware |
| **DEC-028** | Morning-to-Burst Score Alignment, Qwen3 Memory Protection, Stale-Coaching Detection, UI Polish & Shifted `v0.7`–`v0.9` Milestones (`v0.6`) | **Accepted & Implemented (`v0.6`)** | 2026-12-23 | DSP, Edge AI, Storage & UI |
| **DEC-029** | Daily Steps Counter: Calibrated `0x50` Active-Pair & `0x47`/`0x6B` Decoders, `v7_activity_steps` SQLite, Day-Level Precedence & Readiness Activity UI (`v0.7`) | **Accepted & Implemented (`v0.7`)** | 2026-12-23 | Decoders, Activity DSP, Storage & UI |
| **DEC-030** | Sleep & Readiness Firmware Calibration: `0x58`/`0x4C` Exact Ring Burst Parity, Recalibrated Fallback Curves, Raw 30s Metrics, `0x80` Nocturnal HR Isolation & Firmware Audit Export | **Accepted & Implemented** | 2026-12-24 | Decoders, Biometric DSP, Storage & Diagnostics |

---

## Detailed Decision Records

### DEC-001: Native iOS Platform (Swift 6 & SwiftUI)
* **Status:** Accepted
* **Date:** 2026-09-16
* **Context:** We need direct, uninhibited access to low-level Bluetooth APIs (`CoreBluetooth`), background state restoration lifecycles (`centralManager(_:willRestoreState:)`), high-performance vector math (`Accelerate` / `vDSP`), and unified memory management for edge LLM execution.
* **Decision:** Build OpenRing as a native iOS application using Swift 6 and SwiftUI.
* **Rationale:** Cross-platform frameworks (React Native, Flutter) introduce non-deterministic bridge latency, lack direct control over background execution memory thresholds (30–60 MB jetsam limits), and do not offer first-class bindings to Metal, CoreML, or Accelerate.
* **Consequences:** Limits OpenRing v1.0 to Apple devices (iOS). Android is deferred to post-v1.0.

---

### DEC-002: Local Persistence via SQLite (GRDB.swift in WAL Mode)
* **Status:** **Superseded by DEC-015**
* **Date:** 2026-09-16
* **Context:** OpenRing ingests high-frequency telemetry frames, continuous 5-minute biometric intervals, nocturnal temperature series, and daily computed aggregates. We need fast concurrent reads while ingesting in the background, with zero cloud dependency.
* **Decision:** Use SQLite 3.39+ managed through GRDB.swift running in Write-Ahead Logging (WAL) mode.
* **Rationale:**
  * GRDB.swift provides compile-time type safety, zero-overhead Swift concurrency integration, and robust schema migrations.
  * WAL mode enables concurrent reader tasks (e.g. 60 FPS SwiftUI Chart range queries) without blocking single-writer ingestion streams.
  * Ensures a compact footprint ($\le 250\text{ MB}$ per year) and instant SQL queryability.
* **Consequences:** Eliminates CoreData overhead. Requires managing SQL table migrations explicitly.
* **Update (2026-09-17):** Refined in [DEC-015](#dec-015-native-sqlite3-wal-engine-layer-zero-external-dependencies) to utilize Apple's native `libsqlite3` (`import SQLite3`) in WAL mode. This eliminates external SPM package dependencies and sandbox build issues while preserving the identical WAL-mode SQLite schema and Swift actor concurrency model.

---

### DEC-003: Isolated Swift Actor Concurrency Model
* **Status:** Accepted
* **Date:** 2026-09-16
* **Context:** Multiple independent threads interact simultaneously: BLE packet reassembly, database insertion, DSP calculation, UI rendering, and AI token generation. Data races would lead to memory corruption or crashes.
* **Decision:** Enforce Swift 6 strict concurrency (`-strict-concurrency=complete`) using isolated actors for core systems:
  * `BLEEngine`: Manages GATT states, connections, and packet streams.
  * `PacketReassemblyEngine`: Manages byte-level sliding window framing and CRC checks.
  * `DatabaseService`: Serializes transactions to SQLite.
  * `LLMInferenceService`: Controls model lifecycle and token streaming.
* **Rationale:** Compiler-enforced data-race freedom eliminates race conditions between CoreBluetooth delegate callbacks and background processing tasks.
* **Consequences:** All cross-actor interactions must be asynchronous (`await`) and pass `Sendable` payloads.

---

### DEC-004: On-Device 4-Bit Llama-3.2-3B-Instruct for Recovery Coaching
* **Status:** Accepted
* **Date:** 2026-09-16
* **Context:** OpenRing synthesizes dense biometric summaries (RHR, rMSSD, sleep stages, thermal deviations) into natural language daily coaching. The model must run completely offline without server calls.
* **Decision:** Standardize on 4-bit quantized `Llama-3.2-3B-Instruct` as the primary LLM, with `Gemma-2-2B-Instruct` as a fallback.
* **Rationale:**
  * Quantized disk size for `Llama-3.2-3B-Instruct-Q4_K_M.gguf` is $\approx 2.02\text{ GB}$ (per [`scripts/download_model.sh`](../scripts/download_model.sh), updated from an earlier `~1.45 GB` estimate) and peak active foreground RAM is $\approx 1.85–2.2\text{ GB}$, fitting within the $2.50–2.80\text{ GB}$ ceiling of 6 GB base iPhones and well within the $4.00–4.50\text{ GB}$ headroom of 8 GB devices (iPhone 15 Pro / iPhone 16).
  * Achieves 25–32 tokens/sec on Apple Silicon (A18 / A17 Pro).
  * Outperforms smaller models (e.g., SmolLM2-1.7B) at synthesizing multi-variable physiological trends into structured 3-paragraph markdown output (<140 words).
* **Consequences:** Requires downloading or bundling $\approx 2.02\text{ GB}$ of quantized model weights. Must be strictly locked to foreground execution.
* **Implementation Status (`v0.4` — Amended by [DEC-025](#dec-025-phase-6b-on-device-edge-ai-llamacpp-b13556-metal-gpu-apache-20-qwen3-17b4b-no_think--automatic-mock-fallback-v04)):** Real `llama.cpp` (`b13556`) + Metal GPU execution shipped in **`v0.4`**. Per [DEC-025](#dec-025-phase-6b-on-device-edge-ai-llamacpp-b13556-metal-gpu-apache-20-qwen3-17b4b-no_think--automatic-mock-fallback-v04), the curated RAM-matched catalog adopts Apache 2.0 **Qwen3-1.7B-Q4_K_M (`~1.11 GB`, Compact)** and **Qwen3-4B-Q4_K_M (`~2.50 GB`, Standard)** in `/no_think` ChatML mode (superseding Llama-3.2's custom community license), with automatic `MockInferenceBackend` fallback when no `.gguf` is downloaded.

---

### DEC-005: Strict Functional Wellness Framing (Rejection of Clinical Models)
* **Status:** Accepted
* **Date:** 2026-09-16
* **Context:** Deploying health AI invites regulatory scrutiny from the FDA (Software as a Medical Device - SaMD) and Apple App Store Review (Guideline 1.4.1). Specialized clinical models (e.g., MedGemma) interpret acute biometric shifts as disease states and emit defensive medical disclaimers.
* **Decision:** Reject clinical/diagnostic models. Frame all prompt templates and UI terminology exclusively around athletic recovery, sleep hygiene, and autonomic strain.
* **Rationale:**
  * FDA SaMD guidance explicitly exempts general wellness and fitness software that does not diagnose or treat medical conditions.
  * Apple App Store Guideline 1.4.1 heavily penalizes or rejects apps making unsubstantiated clinical diagnoses.
  * Functional sports science coaching matches user expectations (e.g., advising rest or adjusting training load rather than suggesting clinical pathology).
* **Consequences:** All model system prompts, outputs, and UI displays must strictly avoid diagnostic terms (e.g., "infection", "arrhythmia", "fever diagnosis").

---

### DEC-006: Zero-Telemetry Biometric Air-Gap & Opt-In Model Download (Amended by DEC-021)
* **Status:** Accepted (Amended 2026-12-18 by [DEC-021](#dec-021-v10v20-roadmap-lock-in-opt-in-gguf-downloader-completeunlessopen-encryption-non-destructive-cursor-sideload--settings-ux))
* **Date:** 2026-09-16 (Amended 2026-12-18)
* **Context:** A core value proposition of OpenRing is absolute privacy and data sovereignty for quantified-self users and security-conscious individuals. Originally, OpenRing planned to strip all network capabilities and bundle a `~2.02 GB` `.gguf` directly inside the `.ipa`. However, bundling 2+ GB inside the Xcode project slows sideloading, bloats installs, and locks 4–6 GB iPhones into a model tier that risks foreground Jetsam termination.
* **Decision (Amended by DEC-021):** Maintain a **strict zero-telemetry biometric air-gap** — zero analytics, zero crash reporting, zero cloud accounts/sync, and **zero biometric egress ever** — while permitting an **explicit, user-triggered in-app `.gguf` model download only** (via SHA-256-verified `URLSession` into `Application Support/openring/models/` with `isExcludedFromBackup = true`). All BLE ingestion, SQLite persistence, DSP scoring, and AI inference run 100% offline.
* **Rationale:** Preserves absolute biometric data sovereignty (biological telemetry never touches a network stack) while keeping the app binary lean, allowing RAM-matched Standard (`~2.02 GB`) vs. Compact (`~0.80 GB`) model selection, and enabling opt-in model updates in `v2.0`.
* **Consequences:** No cloud backups, no remote diagnostics/crash reporting, no remote analytics, and no automatic background network calls. Network access in Phase 6B is strictly isolated to the user-initiated `.gguf` download flow with pinned SHA-256 integrity checks.
* **Implementation Status (`v0.4`, [DEC-025](#dec-025-phase-6b-on-device-edge-ai-llamacpp-b13556-metal-gpu-apache-20-qwen3-17b4b-no_think--automatic-mock-fallback-v04)):** The sole network call across all `Sources/` modules is the explicit, user-triggered `ModelDownloadManager` (`URLSessionDownloadDelegate`) fetching pinned, SHA-256-verified Qwen3 `.gguf` files into `Application Support/openring/models/` (`isExcludedFromBackup = true`) with zero background network activity and zero biometric egress. Formal runtime biometric zero-egress sandbox audit completes in **`v1.0` (Phase 8)**.

---

### DEC-007: Segregated Memory Footprints (Foreground-Only Inference)
* **Status:** Accepted
* **Date:** 2026-09-16
* **Context:** Background BLE synchronization on iOS operates under strict jetsam limits ($\approx 30–60\text{ MB}$). Launching an LLM ($\ge 1.5\text{ GB}$) during background execution causes an instant `SIGKILL`.
* **Decision:** Strict execution gating:
  * Background execution is strictly limited to BLE packet ingestion, CRC deframing, and SQLite storage ($\le 30\text{ MB}$).
  * The Edge LLM is instantiated and executed exclusively during active foreground user sessions.
* **Rationale:** Prevents jetsam process termination during background proximity syncs.
* **Consequences:** Daily AI recovery summaries are generated lazily upon the user opening the application.

---

### DEC-008: Phased Development Roadmap Starting with Phase 1 Clarifications
* **Status:** Accepted
* **Date:** 2026-09-16
* **Context:** Building an offline client for proprietary wearable hardware requires exact protocol specifications. Developing without complete schemas leads to rework and speculation.
* **Decision:** Follow an 8-phase implementation roadmap where Phase 1 is dedicated to gathering requirements, clarifying binary protocol schemas, and establishing testing boundaries.
* **Rationale:** Guarantees that code execution only commences with verified protocol contracts and test harnesses in place.
* **Consequences:** Implementation begins systematically once Phase 1 technical inquiries are resolved.

---

### DEC-009: BLE Cryptographic Handshake (AES-128-ECB PKCS#7 & GATT 0x98ED)
* **Status:** Accepted
* **Date:** 2026-09-16
* **Context:** Reverse engineering from `Th0rgal/open_oura` demonstrates that the Oura Ring (Gen 3/4/5) communicates via Nordic BLE service `98ed0001-a541-11e4-b6a0-0002a5d5c51b` (Write: `98ed0002`, Notify: `98ed0003`). The ring requires an application-layer cryptographic handshake to unlock battery status, live HR, and the history flash stream.
* **Decision:** Implement the verified `open_oura` handshake:
  1. Central sends Nonce Request: Packet `0x2f` ext `0x2b` (`[0x2f, 0x01, 0x2b]`) to Characteristic `98ed0002`.
  2. Ring responds on `98ed0003` with a 15-byte random challenge nonce.
  3. Central encrypts the 15-byte nonce using **AES-128 / ECB mode with PKCS#7 padding** under a shared 16-byte secret key, generating a 16-byte ciphertext block.
  4. Central writes authentication response: `[0x2f, 0x11, 0x2d, <16-byte ciphertext>]`.
  5. Ring responds with Status `0x00` (Success).
  6. **Key Provisioning:** For a factory-reset ring, OpenRing generates a random 16-byte key and writes it using Opcode `0x24` (`Packet(0x24, key)`). For pre-paired rings, OpenRing accepts an imported 16-byte hex key.
* **Rationale:** Validated live on physical Ring 3 and Ring 5 hardware. AES-128-ECB PKCS#7 is natively supported via Apple's `CryptoKit` and `CommonCrypto`.
* **Consequences:** Avoids guesswork; establishes guaranteed compatibility with Oura Gen 3 firmware.
* **Implementation Status (`v0.2-testable`):** Implemented in `BLEEngine` and `OuraAuthCrypto` (AES-128-ECB PKCS#7 via `CommonCrypto`, `0x2F/0x2B/0x2C/0x2D/0x2E` handshake, `0x24→0x25` factory key provisioning with auto-reauth, `0x12→0x13` timezone-aware clock sync with ring-uptime reboot detection, `0x10→0x11` `bytesLeft`-driven `64`-event × `512`-page incremental history draining with persistent `UserDefaults` cursor, `0x0C→0x0D` battery+charging & `0x08→0x09` 18-byte firmware parsing with 150ms write spacing + GATT `0x180F`/`0x180A` fallbacks, `< 0x41` catch-all + `didWriteValueFor:error:` logging, and clean idle disconnect + foreground `reconnectLastRing()`) with Keychain persistence via `KeychainAuthKeyStore` ([DEC-019](#dec-019-testable-first-milestone-v01-testable-keychain-auth-persistence--diagnostic-observability), [DEC-020](#dec-020-gen-3-hardware-triage-protocol-fixes-incremental-sync-auto-reconnect--daytime-0x80-ibi-v02-testable)). Verified against `OuraRingMock` and live physical Oura Ring Gen 3 (`oura_A038F8A7331B`, fw `2.10.4` / api `1.18.0` / boot `1.0.1` / bt `5.0.12`).

---

### DEC-010: Sensor Payload Framing & Event Decoders (0x41+ Tag System)
* **Status:** Accepted
* **Date:** 2026-09-16
* **Context:** Discovered from Oura's native `libringeventparser.so` in `open_oura`, all BLE history packets follow `[Tag (1B), Length (1B), Payload (Length B)]`. Tags $\ge 0x41$ represent history events, each beginning with a 4-byte little-endian timestamp (deciseconds since ring epoch).
* **Decision:** Structure the OpenRing decoder around the verified tag event catalog:
  * **Tag `0x5D` (`hrv_event`):** Consecutive pairs of `[avg_hr_bpm: u8, avg_rmssd_ms: u8]` per 5-minute window.
  * **Tags `0x46`, `0x69`, `0x75` (`temp_event`, `temp_period`, `sleep_temp`):** Series of `i16` Little-Endian centi-degrees Celsius ($\text{temp} = \text{val} / 100.0\,^\circ\text{C}$).
  * **Tags `0x44`, `0x60`, `0x80` (`ibi_event`, `ibi_and_amplitude`, `green_ibi_quality`):** Inter-beat interval (IBI) streams in milliseconds with quality flags.
  * **Tags `0x47`, `0x6B`, `0x72` (`motion_event`, `motion_period`, `sleep_acm_period`):** Accelerometer intensity, orientation, and MAD statistics.
  * **Lossless Storage Rule:** Every event body is persisted raw into SQLite (`raw_ingestion_log`) before typed decoding so that un-decoded/future tags are never lost.
* **Rationale:** Exact mapping directly from firmware decompilation eliminates protocol uncertainty.
* **Consequences:** Direct translation to Swift data structs with lossless fallback.
* **Implementation Status (`v0.5`):** `[Tag (1B), Length (1B), Payload]` reassembly (`PacketReassemblyEngine`, hardened with `maxBufferBytes = 4096` + desync recovery `desyncDropCount`) and structured decoders (`RingEvent`) are implemented for `0x41`, `0x42`, `0x44` (`RawIBIEvent`), `0x46`/`0x69`/`0x75` (`0x75` @ 30s), `0x49`/`0x4C`/`0x4F` (`SleepSummary1`/`2`/`3`), `0x58` (`SleepSummaryContributors`), `0x5D`, `0x4B`/`0x4E` (legacy 5-min), `0x5A` (Gen 3 14B MSB-first 30s chunks), `0x76` (`bedtime_period` 8B), `0x6A` (`sleep_period_info` incl. nocturnal respiratory rate), `0x72` (`sleep_acm_period`), `0x60` (`ibi_and_amplitude`), `0x6F`/`0x70` (`SpO2Event`), `0x80` (`|diff| <= 300 ms`), and `0x47`/`0x6B`. All frames persist losslessly to `raw_ingestion_log` via 64-event micro-batched SQLite WAL flushes before typed decoding; remaining `.raw` diagnostic/PPG tags (`0x43`, `0x45`, `0x4A`, `0x50`, `0x5B`, `0x5C`, `0x61`, `0x67`, `0x68`, `0x6C`, `0x6D`) and any unrecognized tags are surfaced in the **Raw Event Tag Inspector** ([DEC-020](#dec-020-gen-3-hardware-triage-protocol-fixes-incremental-sync-auto-reconnect--daytime-0x80-ibi-v02-testable), [DEC-022](#dec-022-gen-3-fw-2104-overnight-sleep-synthesis-lossless-reprocessing-auto-sync-ux--v20v30-steps--apple-health-v031), [DEC-023](#dec-023-gen-3-0x5a-msb-first-30s--0x76-bedtime-hypnogram-assembly-0x80-artifact-filter-v2-auto-heal--ringconnectionview-v0311), [DEC-024](#dec-024-scoring-calibration-v2-7-contributor-sleep-score--multi-window-readiness-model-v032-amends-dec-016), [DEC-026](#dec-026-edge-ai-profiling-pre-night-ema-prompts-0x6a-respiratory-rate-structural-decoders-ble-hardening--aboutopenringview-v05)).

---

### DEC-011: On-Device Sleep Staging Recovery (Hardware Hypnogram + Fallback)
* **Status:** Accepted
* **Date:** 2026-09-16
* **Context:** The Oura Ring Gen 3 firmware classifies sleep stages on-device and streams them in the history event stream.
* **Decision:**
  1. Extract on-device sleep stages directly from firmware event tags **`0x4B`**, **`0x4E`**, and **`0x5A`** (2-bit hypnogram codes: Deep, Light, REM, Awake) and summary tags **`0x49`**, **`0x4C`**, **`0x4F`**, **`0x58`** (bedtime, stage totals, lowest HR).
  2. Implement an open deterministic heuristic fallback (combining nocturnal 5-minute rMSSD dips, motionlessness from tag `0x47`, and temperature drops) for intervals where firmware hypnogram tags are incomplete.
* **Rationale:** Bypasses the need for proprietary encrypted `SleepNet` PyTorch model weights while delivering authentic Oura hardware sleep classifications directly from the ring.
* **Consequences:** Eliminates external model dependencies for sleep staging; yields instantaneous, zero-overhead hypnogram rendering.
* **Implementation Status (`v0.3.1.1`):** Gen 3 `fw 2.10.4` `0x5A` 14-byte MSB-first 30-second chunk decoding anchored by `0x76` (`bedtime_period`) with 10×30s→5-minute majority downsampling, legacy `0x4B`/`0x4E` 5-minute decoding, SQLite persistence (`sleep_episodes.sleepStagesEncoded`), and direct hypnogram rendering in `SleepArchitectureView` are complete ([DEC-023](#dec-023-gen-3-0x5a-msb-first-30s--0x76-bedtime-hypnogram-assembly-0x80-artifact-filter-v2-auto-heal--ringconnectionview-v0311)), with calibrated Gen 3 heuristic 4-stage fallback (`0x5D`/`0x6A`/`0x72`/`0x75`, [DEC-022](#dec-022-gen-3-fw-2104-overnight-sleep-synthesis-lossless-reprocessing-auto-sync-ux--v20v30-steps--apple-health-v031)) whenever firmware hypnogram packets have not yet been emitted. Summary tags (`0x49`/`0x4C`/`0x4F`/`0x58`) have verified binary layouts documented in `OpenRing App Engineering Docs.md` and remain `.raw` archival tags.

---

### DEC-012: Edge LLM Runtime: llama.cpp with Bundled GGUF Model
* **Status:** Accepted
* **Date:** 2026-09-16
* **Context:** We need to execute `Llama-3.2-3B-Instruct` (INT4) offline on iOS to generate 3-paragraph recovery coaching summaries without cloud dependence.
* **Decision:**
  1. Standardize on **`llama.cpp`** with Metal GPU acceleration via Swift Package Manager integration, replacing Apple CoreML.
  2. **Bundle the 4-bit quantized model (`Llama-3.2-3B-Instruct-Q4_K_M.gguf`, ~2.02 GB per [`scripts/download_model.sh`](../scripts/download_model.sh)) directly in the application bundle for v1.0.** This guarantees immediate, 100% offline out-of-the-box readiness without network downloads.
  3. **Future Extension (v2.0):** Add support for user model swapping (allowing users to import alternative GGUF models such as Gemma-2-2B or newer edge models via the iOS Files app).
* **Rationale:**
  * `llama.cpp` provides direct support for standard GGUF binaries, eliminating complex `coremltools` conversion steps.
  * Metal GPU backend delivers fast inference (25–35 tokens/sec on iPhone 16 A18).
  * Bundling in v1.0 preserves the zero-network air-gapped security model.
* **Consequences:** Full v1.0 app bundle size will be ~2.05 GB (model weights ~2.02 GB, updated from an earlier ~1.45–1.5 GB estimate). Inference occurs strictly in the foreground. User-facing model management is deferred to v2.0.
* **Implementation Status (`v0.4` — Shipped per [DEC-021](#dec-021-v10v20-roadmap-lock-in-opt-in-gguf-downloader-completeunlessopen-encryption-non-destructive-cursor-sideload--settings-ux) & [DEC-025](#dec-025-phase-6b-on-device-edge-ai-llamacpp-b13556-metal-gpu-apache-20-qwen3-17b4b-no_think--automatic-mock-fallback-v04)):** Shipped in **`v0.4`** via official `ggml-org/llama.cpp` **`b13556`** `llama.xcframework` (`ios-arm64` + `macos-arm64_x86_64`) behind `#if canImport(llama)` paired with `ModelDownloadManager` (explicit user-triggered HTTPS + streaming 1 MB-chunked `CryptoKit.SHA256` verification into `Application Support/openring/models/`, `isExcludedFromBackup = true`) offering Apache 2.0 **Compact (`~1.11 GB` `Qwen3-1.7B-Q4_K_M`, 4–6 GB RAM)** and **Standard (`~2.50 GB` `Qwen3-4B-Q4_K_M`, 8 GB+ RAM)** in `/no_think` mode, with automatic zero-restart `MockInferenceBackend` fallback. Opt-in same-tier model updates and custom GGUF import remain planned for `v2.0`.

---

### DEC-013: Dual Testing Strategy (Mock Peripheral & iPhone 16 + Gen 3 Ring)
* **Status:** Accepted
* **Date:** 2026-09-16
* **Context:** The user has confirmed possession of a physical Oura Ring Gen 3 and an iPhone 16 for live hardware verification.
* **Decision:** Implement a dual-track testing environment:
  1. **Virtual BLE Mock Peripheral (`OuraRingMock`):** Software simulator running on macOS / Simulator emitting synthetic frames matching `0x98ED...` UUIDs, AES-128 handshake, and event tags (`0x5D`, `0x46`, `0x4B`, etc.) for continuous automated integration tests.
  2. **Physical Hardware Validation Track:** Deploy test builds to the physical iPhone 16 to validate real-world BLE bonding, circular buffer draining, and live sensor streams from the physical Gen 3 ring.
* **Rationale:** Prevents reliance on constant manual wearing of the ring during development while ensuring physical hardware compatibility is verified at milestone gates.
* **Consequences:** Fast iterative testing loop on Mac, verified against real ring hardware.

---

### DEC-014: License Selection: GNU GPLv3 with App Store & Google Play Exception
* **Status:** Accepted
* **Date:** 2026-09-17
* **Context:** OpenRing's core ethos is data sovereignty, hardware user freedom, and preventing predatory subscription paywalls. We must prevent third parties from taking OpenRing's source code, creating proprietary closed-source apps, or locking features behind subscriptions, while ensuring any improvements or derivative works are contributed back open-source. Furthermore, the license must support official distribution through both the Apple App Store and Google Play Store.
* **Decision:** License OpenRing under the **GNU General Public License Version 3.0 (GPLv3)** with an explicit **Section 7 Additional Permission (Apple App Store & Google Play Store Exception)**.
* **Rationale:**
  * **Strong Copyleft Reciprocity:** Under GPLv3, any modified or derivative works *must* remain 100% open source under the same license terms, legally barring any company from creating a closed-source, paywalled commercial fork.
  * **Upstream Contribution Enforcement:** Anyone modifying the code must make their source code available under GPLv3, ensuring community improvements benefit the project.
  * **App Store & Play Store Compatibility:** Apple's App Store and Google Play impose digital distribution conditions (signing, terms of service). Standard GPLv3 has potential friction with App Store terms; adding the explicit Section 7 Mobile Distribution Exception (used by prominent open-source apps like *VLC for iOS* and *Signal*) grants legal permission to distribute via both stores while strictly requiring the underlying source code to remain public and free.
* **Consequences:** Closed-source commercial forks are legally prohibited. All derivative works must be GPLv3. The project can be submitted cleanly to both the Apple App Store and Google Play Store.
 
---

### DEC-015: Native SQLite3 WAL Engine Layer (Zero External Dependencies)
* **Status:** Accepted
* **Date:** 2026-09-17
* **Context:** In Phase 2, `OpenRingStorage` was configured with GRDB.swift as an external SPM package dependency. However, external SPM network downloads fail in sandboxed/offline environments, and SPM tool invocations suffer from sandbox restrictions on `/var/folders/`. In contrast, Apple's iOS and macOS SDKs bundle `libsqlite3` natively (`import SQLite3`), which requires zero external network dependencies and compiles instantly.
* **Decision:** Implement `DatabaseService` using native `SQLite3` bindings in an isolated Swift 6 actor:
  1. Use Apple's built-in `libsqlite3` C API.
  2. Configure SQLite with performance and safety pragmas: Write-Ahead Logging (`PRAGMA journal_mode = WAL;`), `synchronous = NORMAL;`, `foreign_keys = ON;`, and `busy_timeout = 5000;`.
  3. Manage migrations programmatically (`v1_initial_schema`) creating indexed tables for `raw_ingestion_log`, `biometric_samples`, `temperature_telemetry`, `sleep_episodes`, and `daily_evaluations`.
  4. Implement parameterized prepared statements for high-speed range queries ($<10\text{ ms}$ budget for 30-day lookups).
* **Rationale:**
  * **Zero External Dependencies:** Completely air-gapped, requiring no third-party package checkouts or network connections.
  * **Zero Overhead / Extreme Performance:** Direct C API prepared statements achieve query latencies under $2\text{ ms}$ for 30 days of data ($8,640$ 5-minute samples), significantly outperforming ORM layers.
  * **Swift 6 Strict Concurrency:** Wrapping SQLite connection pointers in a Swift 6 `actor` serializes database writes safely while WAL mode permits concurrent background reader tasks.
* **Consequences:** Eliminates external SPM dependency on GRDB. Storage models are clean, pure Swift 6 `Sendable` structs. Requires explicit SQL string management for migrations and queries.
* **Implementation Status (`v0.1-testable`):** Fully implemented in `DatabaseService` with two transactional migrations: `v1_initial_schema` and **`v2_testable_columns`** (adding `temperatureBaseline REAL` on `daily_evaluations` and `sleepStagesEncoded TEXT` on `sleep_episodes`, guarded by `PRAGMA table_info` for safe v1-to-v2 disk upgrades). Includes savepoint-safe transactional batching (`beginTransaction`/`commitTransaction`/`rollbackTransaction`/`performTransaction`, atomic `saveSyncBatch`, `saveRawPackets`, `saveSleepEpisodes`), date-matched sleep lookup (`fetchSleepEpisode(forDate:)` preferring primary nocturnal episodes over daytime naps), and Raw Event Tag Inspector queries (`fetchRawTagSummaries()`, `fetchRecentRawEvents(limit:)`). Verified 30-day range query (8,640 samples) at ~0.72 ms (`< 10 ms` target). Encryption at rest hardening is deferred to Phase 8.

---

### DEC-016: Deterministic Sleep Score Math & Morning Wake-Up Attribution
* **Status:** Accepted
* **Date:** 2026-09-17
* **Context:** While the daily Readiness Score formula was explicitly defined in the PRD, the companion nightly Sleep Score ($0–100$) and the session-to-day attribution rules required a clear deterministic specification.
* **Decision:**
  1. **Sleep Score Formulation ($S_{\text{sleep}} \in [0, 100]$):**
     $$S_{\text{sleep}} = P_{\text{duration}} + P_{\text{efficiency}} + P_{\text{deep}} + P_{\text{rem}}$$
     * **Duration (35 pts):** Scales linearly up to 7–9 hours (420–540 min). Full 35 pts at $\ge 7\text{ hours}$.
     * **Efficiency (30 pts):** Time asleep vs time in bed. Full 30 pts at $\ge 85\%$.
     * **Deep Sleep (20 pts):** Slow-wave restorative sleep. Full 20 pts at $\ge 90\text{ minutes}$ ($\ge 1.5\text{ hours}$).
     * **REM Sleep (15 pts):** Cognitive/dream restoration. Full 15 pts at $\ge 90\text{ minutes}$ ($\ge 1.5\text{ hours}$).
  2. **Wake-Up Date Attribution:**
     * Sleep sessions concluding in the morning (between 04:00 and 14:00) are assigned to the **wake-up date** (`YYYY-MM-DD`), matching the user's perception of their morning readiness evaluation.
* **Rationale:** Adheres to established sports physiology and clinical sleep hygiene metrics while remaining strictly non-diagnostic and offline.
* **Consequences:** Provides consistent, reproducible scores across all platforms without depending on opaque proprietary cloud algorithms.
* **Implementation Status & Amendment ([DEC-024](#dec-024-scoring-calibration-v2-7-contributor-sleep-score--multi-window-readiness-model-v032-amends-dec-016), Implemented in `v0.3.2`):** The original 4-contributor Sleep Score (`computeSleepScore`) and single-window Readiness Score (`computeReadinessScore`) remain compiled in [`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift) as legacy backwards-compatible fallbacks. In **`v0.3.2`**, [DEC-024](#dec-024-scoring-calibration-v2-7-contributor-sleep-score--multi-window-readiness-model-v032-amends-dec-016) supersedes them as the active scoring pipeline (7-contributor `SleepContributors` + 3-pillar dual-window `ReadinessContributors` + `ScoreTier`, full equations in [`Math_Logic.md`](Math_Logic.md)). Wake-up date attribution remains unchanged.

---

### DEC-017: Dual-Backend Edge AI Engine & Foreground Jetsam Defense
* **Status:** Accepted
* **Date:** 2026-09-18
* **Context:** Running `Llama-3.2-3B-Instruct` on iOS requires balancing two critical engineering constraints:
  1. **iOS Background Memory Ceiling (Jetsam):** Background BLE syncing operates under strict 30–60 MB memory limits. Allocating ~1.85–2.2 GB RAM for a model during background sync triggers an immediate `SIGKILL` by the iOS kernel.
  2. **Hermetic, Sub-Second CI Testing:** The test harness must run instantaneously in resource-constrained CI or offline developer environments without requiring a ~2.02 GB GGUF weight download or high-end GPU hardware.
* **Decision:** Implement a dual-backend edge AI architecture in `OpenRingAI`:
  1. **`InferenceBackend` Protocol:** Abstract backend interface (`isLoaded`, `modelTag`, `isSimulated`, `backendDisplayName`, `loadModel(at:)`, `unloadModel()`, `generate(prompt:maxTokens:) -> AsyncStream<String>`).
  2. **`MockInferenceBackend` (Swift 6 Actor):** Hermetic backend (`modelTag = "simulated-mock-v0.1"`, `isSimulated = true`) simulating deterministic token streams formatted strictly as 3 paragraphs (<140 words) adhering to non-diagnostic sports science boundaries. Enables sub-second unit and integration testing without downloading model weights.
  3. **`LlamaCppBackend` (Swift 6 Actor):** Target Metal GPU-accelerated edge inference backend wrapping `llama.cpp` for physical hardware execution with GGUF weight validation and memory safety checks (currently a Phase 6A scaffold stub with `isSimulated = true` pending Phase 6B).
  4. **Foreground Jetsam Defense Gate:** `LLMInferenceService` strictly checks application lifecycle state (`isForeground`) on both `loadModel(at:)` and synthesis/streaming APIs. If invoked when `isForeground == false`, it immediately throws `InferenceError.backgroundExecutionBlocked` before any memory allocation or model loading can occur.
  5. **Automated SQLite WAL Persistence:** Generated recovery syntheses are streamed live via `AsyncStream<String>` and automatically committed to `DailyEvaluationRecord.aiSynthesisMarkdown` in `DatabaseService` (with fresh `generatedAt` and preserved `temperatureBaseline`) before the stream finishes and `isBusy` clears.
* **Rationale:** Completely eliminates background Jetsam termination risks, guarantees fast offline CI test execution, and maintains strict separation between runtime inference and local data persistence.
* **Consequences:** Tests execute in <1s without network or large binaries. Physical deployment will use [`scripts/download_model.sh`](../scripts/download_model.sh) (~2.02 GB) once real `llama.cpp` + Metal integration lands in Phase 6B.
* **Implementation Status (`v0.4` — Shipped per [DEC-025](#dec-025-phase-6b-on-device-edge-ai-llamacpp-b13556-metal-gpu-apache-20-qwen3-17b4b-no_think--automatic-mock-fallback-v04)):** Real `LlamaCppBackend` Metal GPU execution (`llama.cpp` `b13556`, `#if canImport(llama)`), mid-stream background abort & Metal unload, zero-restart `LLMInferenceService.configureActiveModel(descriptor:fileURL:)` + `subscribeRuntimeSnapshots()`, automatic `MockInferenceBackend` fallback, and pre-`finish()` SQLite persistence (preserving all 7 `v4` columns) are complete and verified (`OpenRingAITests`: **16/16** passed on Swift `6.1.2` & `6.4.4`).

---

### DEC-018: Native SwiftUI Modular Architecture, 4-Tab Navigation & Semantic Theming
* **Status:** Accepted
* **Date:** 2026-09-18
* **Context:** In Phase 7, OpenRing's user interface is constructed. We must specify the packaging architecture (modular vs. unified app), navigation schema, visual theming, and hardware data binding behavior.
* **Decision:**
  1. **Modular Architecture:** Build the UI layer as an isolated Swift Package target **`OpenRingUI`** (views, ViewModels, charting components) dependent on `OpenRingCore`, `OpenRingStorage`, and `OpenRingAI`, wrapped by an executable entry-point **`OpenRingApp`**.
  2. **4-Tab Navigation Schema:**
     * **Tab 1: Readiness (`ReadinessDashboardView`):** Radial Readiness Score gauge ($0–100$), sub-score metrics (RHR delta, HRV rMSSD % delta, sleep efficiency, temperature deviation), 14-day rolling baseline comparisons, and live BLE status/battery header.
     * **Tab 2: Sleep (`SleepArchitectureView`):** 60 FPS interactive hypnogram chart (SwiftUI `Charts`) with stage scrubbing across Awake, REM, Light, and Deep stages, stage duration metrics, and Sleep Score ($0–100$).
     * **Tab 3: Recovery (`RecoveryCoachView`):** Typewriter token streaming card for on-device Llama-3.2-3B recovery synthesis, structured 3-paragraph display (*Autonomic Load*, *Sleep Architecture*, *Actionable Recovery Protocol*), and FDA SaMD non-diagnostic disclaimer.
     * **Tab 4: Settings (`SettingsView`):** Unified hub combining:
       * **Ring Hardware & Pairing:** BLE state, discovery/connection, RSSI, and battery telemetry.
       * **Security & Keys:** Active AES-128 key hex, 16-byte key import, and factory pairing reset.
       * **Data Sovereignty Audit:** Zero-telemetry validation badge, air-gapped sandbox verification (0 network sockets), and SQLite WAL database stats.
       * **Data Portability:** Raw SQL export of biometric samples, temperature series, and sleep sessions to CSV/JSON format.
       * **Community & Credits:** `open_oura` and `llama.cpp` acknowledgments, GNU GPLv3 terms, and Apple App Store / Google Play exception details.
       * **Feedback & Diagnostics:** Local offline log browser.
       * **v2 Extension Hook:** AI model selection placeholder for future GGUF swapping.
     * **v0.7 Tab Roadmap (Amended by [DEC-027](#dec-027-roadmap-reprioritization-daily-steps-v06-5th-tab-workout-tracking-v07--oura-ring-gen-4--gen-5-v30)):** A 5th tab dedicated to **Workout Tracking** (live `0x22` HR zone streaming + workout sessions) was originally planned for `v2.0` and pulled forward to **`v0.7`**.
  3. **System-Adaptive Semantic Theming:** Automatically adapt between Apple Light Mode and Dark Mode using system semantic colors (`Color(uiColor: .systemBackground)`, `Color(uiColor: .secondarySystemGroupedBackground)`, etc.), accented by physiological recovery color coding (Emerald for optimal recovery, Sky Blue for nominal, Amber for strain, Coral for critical recovery).
  4. **Direct Hardware Data Binding:** No synthetic demo toggle in the production UI; views bind directly to live `BLEEngine` streams and `DatabaseService` records with clean empty states when no ring has been paired yet.
* **Rationale:** Modular separation ensures `@MainActor` UI components remain decoupled from low-level C libraries and actors, while enabling code reuse for future iOS Widgets or watchOS companions. Combining Sovereignty with Settings maintains a focused 4-tab user experience for v1.0.
* **Consequences:** Clean architecture, rapid preview and test execution, zero external UI framework dependencies.
* **Implementation Status (`v0.5.5` / `0.5.5` Current Release):** All 4 tabs (with hypnogram-safe horizontal swipe navigation + left-edge pop-back guard in `MainTabView`), ViewModels, dedicated `RingConnectionView`, `EdgeAIManagerView`, `AboutOpenRingView`, and `AdvancedSettingsView` sub-pages, shared `OvernightSourceBadge` (`Raw Sensors` vs. clean `Ring Burst`), and first-run `PairingOnboardingSheet` are implemented and verified (`Tests/OpenRingUITests/OpenRingUITests.swift`, **31** `@Test` cases using `InMemoryAuthKeyStore`; **0 errors/0 warnings on both Swift `6.1.2` and Swift `6.4.4`**):
  * **Settings (`SettingsView` + 4 Dedicated Sub-Pages, `DEC-021`–`DEC-026`):** Top-level Settings stays calm with 5 crisp rows — **Ring Connection** (`RingConnectionView`, with live emerald `0x0D` Charging badges when connected & charging), **Edge AI Engine** (`EdgeAIManagerView` with native **Active Model** dropdown menu switching across downloaded Qwen3 models & `Simulated AI (Fallback)`, SHA-256 digests, and live **Performance & Memory** metrics), **Temperature Units** (`°F`/`°C`), **About OpenRing** (with `Zero-Telemetry Biometric Air-Gap` subtitle → `AboutOpenRingView`: `0.5.5`, clickable [`v0.5.5`](https://github.com/AMathur20/OpenRing/releases/tag/v0.5.5), GPLv3 credits, and v0.5.5–v3.0 Roadmap), and **Advanced Options** (`AdvancedSettingsView`).
  * **Readiness / Sleep / Recovery:** Historical date steppers across all 3 tabs, `ScoreTier` (`Optimal`/`Good`/`Fair`/`Pay Attention`) gauge badges with 12 o'clock seam alignment, live emerald **`XX% · Charging`** indicator on Readiness when connected & charging, shared **`OvernightSourceBadge`** pill (clean `Ring Burst` without firmware clutter), crisp **`Readiness Contributors`** (with live `0x6A` Respiratory Rate) & **`Sleep Contributors`** cards, interactive 7d/14d/30d `TrendChartsView`, **Live Daytime Vitals**, flicker-free atomic `SleepViewModel` + scroll-safe horizontal hypnogram scrubbing + zero-flash `SleepProgressBarShape` bars + all-4-stage percentages, and decluttered `RecoveryCoachView` + `TypewriterTextCard` (structured icon-headed sections + live latency/tok/s/memory performance indicator strip).

---

### DEC-019: Testable-First Milestone (`v0.1-testable`), Keychain Auth Persistence & Diagnostic Observability
* **Status:** Accepted
* **Date:** 2026-12-15
* **Context:** A comprehensive pre-hardware engineering audit revealed several blockers preventing reliable physical iPhone + Oura Ring Gen 3 testing: `OpenRing.xcodeproj` referenced a missing ~2.02 GB `.gguf` resource and compiled under Swift 5.0; `GATTConstants` failed Swift 6 strict concurrency checks; `BLEEngine` was never started at launch and had no interactive discovery/provisioning UI; AES-128 keys were ephemeral in memory; ring decisecond timestamps were unanchored (producing 1970/1975 dates); 4-stage sleep packets dropped 3 of 4 stages; `DailyEvaluationEngine` used a hardcoded `33.0°C` baseline and copied yesterday's AI summary; and the UI displayed misleading `"Llama-3.2-3B INT4"` / verified-sandbox badges while running `MockInferenceBackend`.
* **Decision:**
  1. **Testable-First Milestone Scoping (`v0.1-testable`):** Complete end-to-end build, BLE handshake/sync, SQLite WAL persistence, and UI observability fixes (Tracks T1–T4) to unlock live hardware triage (T5) first. Explicitly defer real `llama.cpp` + Metal GPU runtime integration and `.gguf` bundling to **Phase 6B**, and defer production hardening (CoreBluetooth background state restoration validation, pointer-safe flash ACK, SQLite encryption at rest, runtime network sandbox audit, and remaining binary decoders discovered during T5) to **Phase 8**.
  2. **Dual Auth Key Workflow & Keychain Persistence (`KeychainAuthKeyStore`):** Persist the active 16-byte AES-128 key in Apple Keychain (`SecItem*`, `kSecClassGenericPassword`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, service `"org.openring.auth"`, account `"ring_aes128_key"`). Support both **pre-paired 16-byte hex key import** and **factory-reset Packet `0x24` provisioning** so authentication survives force-quit and relaunch.
  3. **Offline Diagnostic Observability (`DiagnosticLogger` & Raw Event Tag Inspector):** Add an offline, bounded ring-buffered Swift 6 actor logger (`DiagnosticLogger`, capacity 500 across `BLEEngine`, `SyncCoordinator`, `DatabaseService`, `LLMInferenceService`, and `OpenRingApp`) alongside `DatabaseService.fetchRawTagSummaries()` and `fetchRecentRawEvents(limit:)`. Expose both in `SettingsView` so physical hardware testing and unknown-tag triage require zero cloud telemetry.
  4. **Unblocked Xcode Packaging & Honest Capability Labeling:** Remove the mandatory `.gguf` bundle resource from `OpenRing.xcodeproj` for `v0.1-testable`, align Xcode to `SWIFT_VERSION = 6.0` with `SWIFT_STRICT_CONCURRENCY = complete` and all 5 SwiftPM test targets in `OpenRing.xcscheme`, and display explicit simulated-AI and pending-audit labels in the UI so testers and users see accurate runtime capabilities.
* **Rationale:** Unblocks immediate physical iPhone + Oura Gen 3 testing without waiting for native C++ `llama.cpp` packaging, prevents data loss or key loss across launches, provides lossless visibility into real Gen 3 binary packet tags before writing Phase 8 decoders, and maintains strict honesty in the UI.
* **Consequences (`v0.1-testable` Baseline @ `c3b9226`):** `OpenRing.xcodeproj` builds and deploys cleanly to iOS devices with zero external downloads (`66` Swift Testing tests across 9 suites + `58` `TestRunner` tests passing under Swift 6 at tag `v0.1-testable`). Real on-device LLM inference remains visibly flagged as deferred until Phase 6B, and runtime hardening/unknown-tag decoders follow T5 hardware validation in Phase 8. Extended by [DEC-020](#dec-020-gen-3-hardware-triage-protocol-fixes-incremental-sync-auto-reconnect--daytime-0x80-ibi-v02-testable) for `v0.2-testable` (`88` Swift Testing tests + `58` `TestRunner` tests).

---

### DEC-020: Gen 3 Hardware-Triage Protocol Fixes, Incremental Sync, Auto-Reconnect & Daytime `0x80` IBI (`v0.2-testable`)
* **Status:** Accepted
* **Date:** 2026-12-18
* **Context:** Initial T5 physical hardware testing on a real Oura Ring Gen 3 (`oura_A038F8A7331B`, firmware `2.10.4` / API `1.18.0` / bootloader `1.0.1` / BT stack `5.0.12`) uncovered five real-world firmware and BLE reliability discrepancies not visible in the `v0.1-testable` mock harness: (1) Oura Gen 3 firmware replies on **odd** command response tags (`request + 1`) rather than echoing even request tags, returns an 18-byte firmware payload, and drops back-to-back GATT writes without spacing; (2) syncing multi-day flash history with `16`-event pages (`maxPages = 32`) was too small and always restarted from timestamp `0` without respecting `0x11` `bytesLeft`; (3) the ring intentionally drops idle BLE connections (`CBError.connectionTimeout` / `.peripheralDisconnected`), which previously surfaced as sticky errors and forced manual rescanning; (4) daytime ring wear emits `0x80` (`green_ibi_quality`), `0x46` temperature, and `0x43`/`0x45`/`0x5B`/`0x61` debug/BLE frames without nocturnal `0x5D` packets, leaving `biometric_samples` empty and temperature totals invisible in Settings; and (5) per-event SQLite streaming commits created write amplification during large sync dumps.
* **Decision:**
  1. **Odd Gen 3 Response Tags & GATT Write Discipline:** Update `BLEEngine` (and `OuraRingMock`) to decode real Gen 3 odd response tags: `0x0C→0x0D` (battery percentage + optional charging byte), `0x08→0x09` (18-byte `[api(3), fw(3), boot(3), bt(3), mac(6)]` with firmware extracted from `bytes[3..<6]`), `0x10→0x11` (`[eventsReceived, ..., bytesLeft(UInt32 LE)]`), `0x12→0x13` (4-byte LE ring uptime deciseconds), and `0x24→0x25` (key provisioning ACK that automatically retriggers `0x2F/0x2B` auth on `status=0x00`). Add catch-all logging for unhandled control packets `< 0x41`, log `didWriteValueFor:error:`, and space sequential `0x0C`/`0x08` GATT writes by `150 ms` in `SettingsViewModel`.
  2. **Fast `bytesLeft`-Driven Incremental Pagination & Persistent Cursor:** Raise default `requestHistorySync` pagination to `64` events/page × `512` pages driven by `0x11` `bytesLeft` (with full-page fallback), add a duplicate in-flight sync guard, persist the synced ring timestamp cursor per page in `UserDefaults` (`org.openring.ble.lastSyncedRingTimestamp`), reset the cursor to `0` automatically when `0x13` reports `ringUptime < lastSyncedRingTimestamp` (ring reboot), stream live `HistorySyncStatus` progress (`BLEEngine.syncStatuses`), and expose **`Full Re-Sync from Start (0x10)`** in `SettingsView`.
  3. **Clean Idle Disconnect & Foreground Auto-Reconnect:** Treat expected idle peripheral disconnects (`CBError.connectionTimeout`, `CBError.peripheralDisconnected`, or nil error) as clean `.disconnected` transitions instead of sticky errors; persist the last authenticated ring UUID (`org.openring.ble.lastRingUUID`) and invoke `BLEEngine.reconnectLastRing()` via `retrievePeripherals(withIdentifiers:)` on launch and foreground return (`scenePhase == .active`), respecting explicit user disconnects and queuing reconnect if Bluetooth is not yet `.poweredOn`.
  4. **Daytime `0x80` IBI Ingestion, Temperature Stats, `.raw` Labels & Micro-Batched WAL Streaming:** Wire `0x80` (`green_ibi_quality`) into `SyncCoordinator.makeBiometricSampleFromIBI` (filtering beats outside `300...2000 ms` and computing mean HR + outlier-safe adjacent-pair rMSSD + normalized PPG quality) into `biometric_samples`; expose `DatabaseStats.temperatureCount` as **`Temperature Samples Stored`** in `SettingsView`; label observed Gen 3 `.raw` tags `0x43` (`debug_log`), `0x45` (`debug_state`), `0x5B` (`ble_connection`), and `0x61` (`debug_data`) in `RawTagSummary`; and buffer streamed events into 64-event atomic `saveSyncBatch` micro-batches (`streamBatchSize = 64`, flushed on threshold, 500ms idle debounce, stream close, or `async stopSync()`).
* **Rationale:** Aligns OpenRing directly with observed physical Oura Ring Gen 3 firmware behavior, makes multi-day history drains fast and resumable without redundant re-syncing, eliminates noisy error banners on normal ring sleep/disconnect cycles, delivers immediate daytime biometric feedback before overnight sleep testing, and cuts SQLite WAL write overhead during large BLE bursts.
* **Consequences:** Tagged as **`v0.2-testable`** (`RELEASE_v0.2.md`), verified with **88 Swift Testing tests across 9 suites** (`41/10/18/10/9`) + **58 standalone `TestRunner` tests** (0 errors, 0 warnings on Swift `6.4.4` / Xcode 27.3; note older Swift `6.1.2` CommandLineTools fails strict concurrency on `OpenRingUI`). Remaining T5 validation focuses on overnight sleep capture (`0x5D` / `0x4B` / sleep summary tags) ahead of Phase 6B and Phase 8.

---

### DEC-021: `v1.0`/`v2.0` Roadmap Lock-In: Opt-In GGUF Downloader, `completeUnlessOpen` Encryption, Non-Destructive Cursor, Sideload & Settings UX
* **Status:** Accepted
* **Date:** 2026-12-18
* **Context:** Following `v0.2-testable` physical Oura Ring Gen 3 validation, six open architectural and product trade-offs required resolution before executing Phase 6B (`llama.cpp` + Metal) and Phase 8 (`v1.0` hardening): (1) how to deliver multi-gigabyte `.gguf` weights across both 4–6 GB and 8 GB+ iPhones without breaking the biometric air-gap or bloating the Xcode bundle; (2) how to encrypt SQLite at rest without breaking locked-screen background BLE sync (`FR-BLE-02`) or violating zero-external-dependency storage (`DEC-015`); (3) whether `v1.0` should mutate ring flash pointers via ring-side ACK or preserve the non-destructive client-side incremental cursor; (4) `v1.0` distribution scope and app branding; (5) keeping **Tab 4: Settings** approachable as diagnostic/power-user tools grow; and (6) keeping on-device LLM weights fresh in `v2.0`.
* **Decision:**
  1. **Strict Zero-Telemetry Biometric Air-Gap + Explicit User-Triggered In-App `.gguf` Downloader (Amends [DEC-006](#dec-006-zero-telemetry-biometric-air-gap--opt-in-model-download-amended-by-dec-021) & [DEC-012](#dec-012-edge-llm-runtime-llamacpp-with-bundled-gguf-model)):**
     * Maintain absolute zero-telemetry biometric isolation (zero analytics, zero cloud sync, zero biometric egress).
     * Replace `.ipa` model bundling with an **explicit, user-triggered in-app `.gguf` downloader** using SHA-256-verified `URLSession` writes into `Application Support/openring/models/` with `isExcludedFromBackup = true`.
     * Detect physical RAM via `ProcessInfo.processInfo.physicalMemory` and recommend between two tiers:
       * **Standard (`~2.02 GB`):** `Llama-3.2-3B-Instruct-Q4_K_M.gguf` — recommended for **8 GB+ iPhones** (paired with `com.apple.developer.kernel.increased-memory-limit` entitlement).
       * **Compact (`~0.80 GB`):** `Llama-3.2-1B-Instruct-Q4_K_M.gguf` — recommended for **4–6 GB iPhones** to stay safely beneath foreground Jetsam ceilings.
     * **`v2.0` Roadmap Enhancement:** Extend the in-app model downloader to check for and update to a newer similarly-sized model (`~2 GB` or `~0.8 GB` tier) when available — strictly opt-in and user-triggered, with pinned SHA-256 verification and zero biometric egress.
  2. **Native Hardware SQLite Encryption at Rest (`completeUnlessOpen`):**
     * Standardize on Apple's native **`SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN`** paired with `FileProtectionType.completeUnlessOpen` on the SQLite database/WAL files (hardware AES-256 via Apple Secure Enclave).
     * Rejects SQLCipher (preserves zero external dependencies per [DEC-015](#dec-015-native-sqlite3-wal-engine-layer-zero-external-dependencies)) and rejects `NSFileProtectionComplete` (which locks database access while the iPhone is locked and breaks overnight background `willRestoreState` BLE syncs).
  3. **Non-Destructive Ring Sync Strategy for `v1.0`:**
     * Keep `v0.2`'s **non-destructive client-side incremental cursor** (`UserDefaults` per-page checkpoint + `0x13` ring-reboot reset guard) as the `v1.0` architecture. OpenRing will **not** mutate or wipe the ring's internal flash read pointers, preserving hardware safety and side-by-side testing with the ring's onboard buffer.
  4. **`v1.0` Distribution Target & App Icon:**
     * Target **open-source Xcode sideload** for `v1.0` (deferring Apple App Store submission to post-`v1.0`) while shipping a polished **`Assets.xcassets` + 1024×1024 `AppIcon`** in `v1.0`.
  5. **Settings UX Cleanup (`Advanced` Sub-Screen):**
     * Declutter **Tab 4: Settings** by moving low-level technical controls — AES-128 hex key import/generation/`0x24` provisioning, **Full Re-Sync from Start (0x10)**, **Local Diagnostic Logs & Raw Event Tag Inspector**, and SQLite WAL stats/compaction — into a dedicated **Advanced** sub-screen so primary Settings stays clean and approachable.
* **Rationale:** Eliminates 2+ GB app bundle bloat while keeping biometric data 100% air-gapped, prevents Jetsam OOMs on 4–6 GB iPhones, delivers zero-dependency Secure Enclave encryption compatible with locked-screen background sync, guarantees non-destructive ring operation, keeps `v1.0` focused on shipping a polished sideloadable iOS build, and streamlines day-to-day UX without sacrificing power-user diagnostics.
* **Consequences:** Phase 6B implements the isolated, user-triggered SHA-256 `.gguf` downloader and two-tier RAM recommender; Phase 8 implements `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` and `Assets.xcassets`/`AppIcon` while removing ring-side flash pointer mutation and App Store submission from `v1.0` blockers. `v2.0` tracks opt-in same-tier model updates alongside user GGUF import and Workout Tracking.
* **Implementation Status (`v0.5.5` / `0.5.5` Current):** Item 1 (Opt-in SHA-256 Qwen3 `.gguf` downloader + `llama.cpp` Metal GPU, [DEC-025](#dec-025-phase-6b-on-device-edge-ai-llamacpp-b13556-metal-gpu-apache-20-qwen3-17b4b-no_think--automatic-mock-fallback-v04)) and Item 5 (Settings UX Cleanup → `RingConnectionView`, `EdgeAIManagerView` Active Model dropdown, `AboutOpenRingView` & `AdvancedSettingsView`, [DEC-026](#dec-026-edge-ai-profiling-pre-night-ema-prompts-0x6a-respiratory-rate-structural-decoders-ble-hardening--aboutopenringview-v05)) are **completed and verified** (`174/174` Swift Testing tests across 9 suites + `58/58` `TestRunner` tests on both Swift `6.1.2` and Swift `6.4.4`; tracked in [`RELEASE_v0.5.5.md`](releases/RELEASE_v0.5.5.md) and [`ROADMAP.md`](ROADMAP.md)). Items 2 (`completeUnlessOpen` SQLite encryption) and 4 (`Assets.xcassets`/`AppIcon` + formal zero-egress audit) proceed next in **`v1.0`** (Phase 8).

---

### DEC-022: Gen 3 `fw 2.10.4` Overnight Sleep Synthesis, Lossless Reprocessing, Auto-Sync UX & `v2.0`/`v3.0` Steps + Apple Health (`v0.3.1`)
* **Status:** Accepted
* **Date:** 2026-12-19
* **Context:** Live overnight capture on physical Oura Ring Gen 3 (`oura_A038F8A7331B`, firmware `2.10.4`) revealed that Gen 3 `fw 2.10.4` streams nocturnal biometric, sleep-period, and accelerometer telemetry (`0x6A` `sleep_period_info`, `0x72` `sleep_acm_period` 6× `UInt16 LE`, `0x60` `ibi_and_amplitude`, `0x5D` HRV, `0x75` 30-second sleep temperature) along with additional debug/meta tags (`0x4A`, `0x50`, `0x5C`, `0x6C`, `0x6D`) instead of emitting pre-classified `0x4B`/`0x4E`/`0x5A` hypnograms. Furthermore, users needed existing lossless `raw_ingestion_log` captures unlocked automatically without re-syncing, and day-to-day sync/battery interactions benefited from fewer manual buttons and clearer `%` sync progress.
* **Decision:**
  1. **Gen 3 `fw 2.10.4` Overnight Decoders & Calibrated Heuristic 4-Stage Sleep Synthesis:** Decode `0x6A` (`sleep_period_info`), `0x72` (`sleep_acm_period`, 6× `UInt16 LE`), and `0x60` (`ibi_and_amplitude`), fix `0x75` (`sleep_temp`) 30-second inter-sample spacing, and label observed `.raw` tags (`0x4A`, `0x50`, `0x5C`, `0x6C`, `0x6D`). When hardware `0x4B`/`0x4E`/`0x5A` hypnogram packets are absent, synthesize calibrated 4-stage `heuristic_sleep_...` episodes directly on-device from `0x6A`/`0x72`/`0x5D`/`0x75` using nocturnal median HR calibration, while retaining hardware `0x4B`/`0x4E`/`0x5A` as strict first-priority override and showing an honest heuristic staging badge on Tab 2 (**Sleep**).
  2. **Chunked Lossless Raw-Packet Reprocessing (`reprocessStoredRawPackets()`):** Leverage `DEC-010`'s lossless `raw_ingestion_log` archive to reprocess already-synced raw packets in bounded chunks — triggered automatically once on app launch to unlock existing user databases and exposed on demand in **Settings → Advanced Options** — alongside Copy & Share (`.txt`) export in the Raw Event Tag Inspector.
  3. **Unified Sync & Auto-Sync on Connect:** Combine history sync and battery refresh into `syncDataAndTelemetry()`, enable `autoSyncOnConnect` (automatically syncing battery, firmware, and incremental history upon transitioning from disconnected to authenticated), remove the redundant manual Battery/Firmware button from Settings, display the battery badge directly beside `Oura Ring Connected` on Readiness, and display `%` sync completion (`Syncing XX%`) from `0x11` `bytesLeft`.
  4. **Daily Steps Counter & `v3.0` Apple Health (HealthKit) Roadmap Additions *(Amended by [DEC-027](#dec-027-roadmap-reprioritization-daily-steps-v06-5th-tab-workout-tracking-v07--oura-ring-gen-4--gen-5-v30))*:** Originally scheduled **Daily Steps Counter** for `v2.0` (pulled forward to **`v0.6`** in `DEC-027`) and opt-in **Write to Apple Health (HealthKit)** (local on-device write of sleep stages, RHR, HRV, skin temperature, and steps with zero cloud egress) for **`v3.0`** (alongside Oura Ring Gen 4 & Gen 5 support).
* **Rationale:** Proves the value of lossless raw archival (`DEC-010`) by delivering immediate overnight sleep architecture and readiness scores on real Gen 3 `fw 2.10.4` hardware without proprietary cloud sleep staging, eliminates manual sync friction on reconnect, and clarifies long-term activity and Apple Health milestones while preserving OpenRing's zero-cloud-egress guarantee.
* **Consequences:** Shipped as **`v0.3.1`** (`0.3.1`, build `5`, [`RELEASE_v0.3.1.md`](releases/RELEASE_v0.3.1.md)), verified with **125 Swift Testing tests across 9 suites (`56/10/30/10/19`)** + **58 standalone `TestRunner` tests** (0 errors, 0 warnings on both Swift `6.1.2` and Swift `6.4.4`). Extended by [DEC-023](#dec-023-gen-3-0x5a-msb-first-30s--0x76-bedtime-hypnogram-assembly-0x80-artifact-filter-v2-auto-heal--ringconnectionview-v0311) for `v0.3.1.1`.

---

### DEC-023: Gen 3 `0x5A` MSB-First 30s + `0x76` Bedtime Hypnogram Assembly, `0x80` Artifact Filter, v2 Auto-Heal & `RingConnectionView` (`v0.3.1.1`)
* **Status:** Accepted
* **Date:** 2026-12-19
* **Context:** A subsequent post-wake capture (`2026-12-19T20:01:14Z`) from physical Oura Ring Gen 3 (`oura_A038F8A7331B`, `fw 2.10.4`) revealed that Gen 3 *does* emit on-device hardware hypnograms (`19×` 14-byte `0x5A` `sleep_phase_data` packets + 8-byte `0x76` `bedtime_period` + `0x49`/`0x4C`/`0x4F`/`0x58` sleep summaries + `0x67`/`0x68` PPG packets) after post-wake finalization. Treating `0x5A` naively like legacy 5-minute `0x4B` packets caused an **`88h 40m`** noon-anchored sleep duration explosion (`19 × 14 × 4 × 5m`). Separately, daytime `0x80` (`green_ibi_quality`) IBI bursts without an adjacent-beat jump guard produced a **`589 ms`** daytime HRV spike, and top-level Settings benefited from moving BLE connection controls into a dedicated sub-page.
* **Decision:**
  1. **`0x5A` MSB-First 30-Second Chunk Decoder & `0x76` Bedtime Anchoring:** Decode `0x5A` as `SleepPhaseDataChunk(packetIndex: b[0], stages30s: MSB-first 2-bit codes from b[1...13], trailingPaddingSlots: ...)` (stripping trailing `0xFF` only on the final chunk to preserve genuine mid-night `0xFF` Awake bursts) and `0x76` as `BedtimePeriod(startRingDeciseconds:endRingDeciseconds:)`. Anchor assembled `0x5A` chunks to `0x76`'s bedtime/wake window (never `0x5A`'s noon generation timestamp) and downsample 10× 30-second epochs to 5-minute hypnogram epochs via majority vote (leaving legacy `0x4B`/`0x4E` unchanged for `MockRunner`/Gen 2). Label `0x67` (`raw_ppg_summary (raw)`) and `0x68` (`raw_ppg_data (raw)`) in `RawTagSummary`.
  2. **`0x80` Adjacent-Beat Artifact Filter (`|diff| <= 300 ms`):** Enforce `abs(Int(next) - Int(current)) <= 300` in `SyncCoordinator.makeBiometricSampleFromIBI`, matching `SignalProcessor.computeRmssd` and eliminating unrealistic daytime HRV spikes.
  3. **Lossless `v2` Launch Auto-Heal Reprocess (`org.openring.rawReprocessVersion = 2`):** Bump launch reprocessing to `v2` (`resetDerivedData: true`), clearing stale bogus `sleep_episodes` and `daily_evaluations` while preserving per-day `aiSynthesisMarkdown` and `aiModelTag` and rebuilding cleanly from `raw_ingestion_log`.
  4. **Dedicated `RingConnectionView` Settings Sub-Page:** Extract Ring Status, Scan/Picker, Sync History, Pairing Guide, and Disconnect out of top-level `SettingsView` into `RingConnectionView` (`Settings → My Oura Ring → Ring Connection`).
* **Rationale:** Delivers genuine Oura Gen 3 `fw 2.10.4` hardware hypnograms with exact bedtime/wake alignment, protects HRV statistics from optical motion artifacts, heals existing user databases losslessly on upgrade, and further simplifies Settings navigation.
* **Consequences:** Shipped as **`v0.3.1.1`** (`0.3.1.1`, build `6`, commit `88c3a95`, [`RELEASE_v0.3.1.1.md`](releases/RELEASE_v0.3.1.1.md)), verified with **131 Swift Testing tests across 9 suites (`59/10/33/10/19`)** + **58 standalone `TestRunner` tests** (0 errors, 0 warnings on both Swift `6.1.2` and Swift `6.4.4`). **`v0.3.2` ([DEC-024](#dec-024-scoring-calibration-v2-7-contributor-sleep-score--multi-window-readiness-model-v032-amends-dec-016))** is planned next (after 1 additional overnight capture), followed by **`v0.4` (Phase 6B)**.

---

### DEC-024: Scoring Calibration v2: 7-Contributor Sleep Score & Multi-Window Readiness Model (`v0.3.2`, Amends `DEC-016`)
* **Status:** **Implemented (`v0.3.2`)**
* **Date:** 2026-12-19 *(Implemented 2026-12-20)*
* **Amends:** [DEC-016](#dec-016-deterministic-sleep-score-math--morning-wake-up-attribution)
* **Context:** With real Gen 3 (`fw 2.10.4`) hardware `0x5A` + `0x76` hypnograms and `0x5D` timestamped nocturnal HR validated across Night 1 & Night 2 (`2026-12-20`: 181-page incremental sync, `11,555` new events, `51,199` total raw packets, battery `71%`, zero BLE errors), OpenRing has the signals required to move beyond its initial 4-contributor Sleep Score and single-window Readiness heuristic ([`Math_Logic.md`](Math_Logic.md)). Comparing `DEC-016` against Oura's published Pulse Blog methodology highlighted concrete physiological gaps: (1) flat 90-minute Deep/REM targets ignored proportion of total sleep; (2) sleep onset latency (including `< 10 min` sleep-deprivation crashes), circadian midpoint timing, and nocturnal restfulness were unmeasured; (3) Readiness lacked the nocturnal HR minimum **Recovery Index** ("6-Hour Rule"), penalized normal `1–2 bpm` RHR jitter without a deadband, ignored downward skin temperature drops beyond `-0.50 °C`, and relied solely on a single 14-day EMA without a 60-day slow baseline for multi-week HRV/Sleep Balance trends.
* **Decision:** Implement a transparent open-source scoring calibration across `OpenRingCore`, `OpenRingStorage`, `OpenRingAI`, `OpenRingUI`, and `OpenRingApp` (**`v0.3.2`**, Phase B.3):
  1. **Sleep Score Calibration (4 → 7 Contributors — `SleepContributors`):**
     * **Total Sleep (`w=0.30`):** `7–9 h` (`420–540 min`) optimal; linear ramp below `7 h`, gentle taper above `10 h`.
     * **Efficiency (`w=0.15`):** `≥ 85%` optimal (aligned with `DEC-016`).
     * **Deep Sleep (`w=0.15`):** `60%` proportion (`13–23%` target) + `40%` duration floor (`60 min`), replacing flat `90 min`.
     * **REM Sleep (`w=0.15`):** `20–25%` of total sleep, replacing flat `90 min`.
     * **Latency (`w=0.08`, New):** U-curve — optimal `10–20 min`; penalizes **both** `< 10 min` (sleep deprivation crash) **and** `> 20 min` (sleep onset difficulty), computed via `computeSleepLatencyMinutes` (`85` neutral if `nil`).
     * **Timing (`w=0.07`, New):** Optimal local sleep midpoint **`12:00 AM – 3:00 AM`**, computed via `computeLocalMidpointHours` (`-15 pts/hr` outside window, `85` neutral if `nil`).
     * **Restfulness (`w=0.10`, New):** Penalizes nocturnal wake transitions (`computeWakeTransitionsPerHour` above `0.5/hr`) and high-motion bursts (`0x72`/`0x6A`).
     * **Hardware Decoder (`0x58` `sleep_summary_4`):** Decode 7-byte `0–100` hardware vectors as `SleepSummaryContributors` and promote `0x58` to **Recognized** in `RawTagSummary`.
  2. **Readiness Score Calibration (3 Pillars & Multi-Window EMAs — `ReadinessContributors`):**
     * **Recovery Pillar (`45%`):** **HRV Balance** (`60%` acute vs. 14d EMA + `40%` 14d vs. 60d slow EMA `updateEMA60d`, `α = 2/61`), **Resting HR** (`±2.5 bpm` deadband, `-12 pts/bpm` elevated above `+2.5 bpm`, `-5 pts/bpm` outlier guard below `-10.0 bpm`), and **Recovery Index ("6-Hour Rule")** (`computeRecoveryIndexHours` from timestamped nocturnal `0x5D` HR: `≥ 6.0 h` post-minimum → `100`, linear decay to `40` at `≤ 0.5 h`).
     * **Sleep Pillar (`35%`):** `65%` previous night's `SleepContributors.compositeScore` + `35%` **Sleep Balance** (`sleepDurationBaseline14d` vs. `max(sleepDurationBaseline60d, 420 min)`).
     * **Body Balance Pillar (`20%`):** **Two-sided** skin temperature deviation (`|ΔT| <= 0.50 °C` → `100`, `-10 pts / 0.10 °C` beyond `±0.50 °C` in either direction) blended with optional nocturnal respiratory rate deviation (`±1.0 brpm` band); no direct previous-day step penalty.
     * **Qualitative Score Tiers (`ScoreTier`):** **`85–100` Optimal**, **`70–84` Good**, **`60–69` Fair**, **`0–59` Pay Attention**.
  3. **Open-Source Weight Transparency:** Oura's Pulse Blog publishes contributor definitions, optimal ranges, and qualitative tiers, **not** proprietary internal regression weights. OpenRing therefore defines explicit, documented, open-source contributor weights and piecewise curves in [`Math_Logic.md`](Math_Logic.md).
* **Rationale:** Grounds OpenRing's Sleep and Readiness scoring in established sleep/autonomic physiology and Oura's published conceptual model while remaining 100% deterministic, auditable, offline, and non-diagnostic (`DEC-005`), keeping legacy `computeSleepScore`/`computeReadinessScore` intact for backwards compatibility.
* **Consequences & Shipped Status (`v0.3.2`, build `7`):**
  * **`OpenRingCore`:** Shipped `ScoreTier`, `SleepContributors`, `ReadinessContributors`, `updateEMA60d`, `computeSleepLatencyMinutes`, `computeWakeTransitionsPerHour`, `computeLocalMidpointHours`, `computeRecoveryIndexHours`, `computeSleepContributors`, `computeReadinessContributors` in [`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift), plus `SleepSummaryContributors` (`0x58`) in `EventPayloads.swift`/`RingEvent.swift`.
  * **`OpenRingStorage` & `OpenRingAI`:** Shipped idempotent `v4_dec024_scoring_v2` SQLite migration (`7` additive columns on `daily_evaluations`) in [`DatabaseService.swift`](../Sources/OpenRingStorage/DatabaseService.swift), wired [`DailyEvaluationEngine.swift`](../Sources/OpenRingStorage/DailyEvaluationEngine.swift), preserved all `v4` columns across AI commits in `LLMInferenceService`, enriched `PromptBuilder`, promoted `0x58` in `RawTagSummary`, and bumped `org.openring.rawReprocessVersion = 3` in `OpenRingApp.swift`.
  * **`OpenRingUI`:** Surfaced `ScoreTier` labels and crisp single-line `Readiness Contributors` & `Sleep Contributors` cards in `ReadinessDashboardView` & `SleepArchitectureView`, aligned `DashboardViewModel.tempStatus` to two-sided `±0.50 °C`, and updated `OpenRingVersion` to `0.3.2` / `v0.3.2`.
  * **Verified Gate:** **141 Swift Testing tests across 9 suites (`64/10/36/11/20`)** + **58 standalone `TestRunner` tests** (0 errors, 0 warnings on both Swift `6.1.2` and Swift `6.4.4`; see [`RELEASE_v0.3.2.md`](releases/RELEASE_v0.3.2.md)).

---

### DEC-025: Phase 6B On-Device Edge AI: `llama.cpp` `b13556` Metal GPU, Apache 2.0 Qwen3-1.7B/4B (`/no_think`) & Automatic Mock Fallback (`v0.4`)
* **Status:** **Accepted & Implemented (`v0.4`)**
* **Date:** 2026-12-20
* **Amends:** [DEC-004](#dec-004-on-device-4-bit-llama-32-3b-instruct-for-recovery-coaching), [DEC-012](#dec-012-edge-llm-runtime-llamacpp-with-bundled-gguf-model), [DEC-021](#dec-021-v10v20-roadmap-lock-in-opt-in-gguf-downloader-completeunlessopen-encryption-non-destructive-cursor-sideload--settings-ux)
* **Context:** Implementing Phase 6B real on-device Metal GPU inference required selecting (1) an official, reproducible `llama.cpp` Apple binary target compatible with SwiftPM & Xcode (`ios-arm64` + `macos-arm64_x86_64`), (2) an open-license, high-instruction-following model family that outperforms Llama-3.2 at structured 3-paragraph physiological synthesis without custom community-license redistribution restrictions, and (3) a seamless user experience for devices that have not yet downloaded a multi-gigabyte `.gguf` file.
* **Decision:**
  1. **Official `ggml-org/llama.cpp` `b13556` Prebuilt `llama.xcframework`:** Link `.binaryTarget(name: "llama", ...)` (`b13556`, SHA-256 `69cd0d4adffb062a25022afb906d685096f6025b3b28eecf74ec611d58970c63`, `ios-arm64` + `macos-arm64_x86_64`, linking `Metal`, `Accelerate`, `c++`, `Foundation`) behind `#if canImport(llama)` in [`LlamaCppBackend.swift`](../Sources/OpenRingAI/Backend/LlamaCppBackend.swift) (`LLAMA_LOAD_MODE_MMAP`, `n_gpu_layers = 99`, `n_ctx = 2048`, `n_batch = 512`, non-deprecated `llama_batch_ext_*` + `llama_process`, UTF-8-safe `llama_token_to_piece`, streaming `ThinkingTagStreamFilter`, background/memory-warning unload per `DEC-007`). Target local `ios-arm64` builds (`xcodebuild -destination 'generic/platform=iOS'`, removing `.github/workflows/ci.yml` in favor of local verification).
  2. **Apache 2.0 Qwen3 Curated Catalog (`/no_think` Mode):** Replace the earlier Llama-3.2-1B/3B draft tiers (`DEC-004`/`DEC-021`) with two immutable, SHA-256-pinned **Apache 2.0 Qwen3** GGUFs in [`EdgeModelCatalog.swift`](../Sources/OpenRingAI/Model/EdgeModelCatalog.swift) & [`scripts/download_model.sh`](../scripts/download_model.sh), prompted in low-latency Qwen3 ChatML `/no_think` mode (`PromptFormat.qwen3NoThink` default, `.llama3` preserved for legacy compatibility; sampling `temp = 0.6`, `top_p = 0.9`, `top_k = 40`, `min_p = 0.05`):
     * **Compact (`4–6 GB` RAM):** `Qwen3-1.7B-Q4_K_M.gguf` (`1,107,409,472` bytes / `~1.11 GB`, `unsloth/Qwen3-1.7B-GGUF` commit `d7f544ee...`, SHA-256 `b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897`).
     * **Standard (`8 GB+` RAM, `>= 7.5 GB`):** `Qwen3-4B-Q4_K_M.gguf` (`2,497,281,312` bytes / `~2.50 GB`, `unsloth/Qwen3-4B-GGUF` commit `22c9fc8a...`, SHA-256 `f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a`).
  3. **Explicit User-Triggered Downloader & Zero-Restart Mock Fallback:** Implement `ModelDownloadManager` (`URLSessionDownloadDelegate` → `Application Support/openring/models/`, `isExcludedFromBackup = true`, streaming 1 MB-chunked `CryptoKit.SHA256`, zero biometric egress) surfaced in dedicated [`EdgeAIManagerView.swift`](../Sources/OpenRingUI/Views/EdgeAIManagerView.swift). Wire `LLMInferenceService.configureActiveModel(descriptor:fileURL:)` + `subscribeRuntimeSnapshots()` so downloading, selecting, or deleting a `.gguf` switches live between real Metal GPU Qwen3 and automatic `MockInferenceBackend` fallback without restarting the app, updating `RecoveryCoachView` and `SettingsView` immediately.
* **Rationale:** Apache 2.0 Qwen3 eliminates Llama community-license restrictions while delivering stronger structured synthesis in compact 1.7B/4B footprints; `/no_think` avoids multi-second chain-of-thought latency on phones; official `b13556` `llama.xcframework` keeps builds reproducible without maintaining a custom C++ fork; and automatic `MockInferenceBackend` fallback keeps zero-download onboarding and offline testing effortless.
* **Consequences:** Shipped as **`v0.4`** (`0.4.0`, build `9`, commit `9edc38d`, [`RELEASE_v0.4.md`](releases/RELEASE_v0.4.md)), verified with **152 Swift Testing tests across 9 suites (`64/10/36/16/26`)** + **58 standalone `TestRunner` tests** (0 errors, 0 warnings on both Swift `6.1.2` and Swift `6.4.4`).

---

### DEC-026: Edge AI Profiling, Pre-Night EMA Prompts, `0x6A` Respiratory Rate, Structural Decoders, BLE Hardening & `AboutOpenRingView` (`v0.5`)
* **Status:** **Accepted & Implemented (`v0.5`)**
* **Date:** 2026-12-20
* **Context:** Following the `v0.4` live physical iPhone launch of Qwen3 on Metal GPU, seven pre-`v1.0` engineering gaps remained ready to close cleanly without requiring background-mode entitlement changes: (1) users and developers needed real-time on-device RSS (`phys_footprint`) and latency (`< 5.0 s`) visibility during Metal inference; (2) `PromptBuilder` compared nightly vitals against post-night updated EMAs instead of uncontaminated pre-night `priorEvaluation` baselines; (3) `DEC-024`'s Readiness Body Balance pillar lacked live nocturnal respiratory rate from `0x6A` (`sleep_period_info`); (4) six documented Gen 3/legacy tags (`0x49`, `0x4C`, `0x4F`, `0x44`, `0x6F`, `0x70`) still landed as `.raw`; (5) losing the in-memory `0x42` clock anchor across restarts caused host-fallback timestamp drift (`-57 s`) when `0x42` arrived late in a multi-page sync; (6) `PacketReassemblyEngine` lacked a hard buffer cap/desync recovery and `provisionAuthKey(0x24)` did not wait for the ring's `0x25` ACK before committing keys; and (7) top-level Settings still expanded About OpenRing across multiple rows.
* **Decision:**
  1. **Live Edge AI Profiling (`InferencePerformanceMetrics.swift`, `ProcessMemorySampler`, `TypewriterTextCard.swift`, `EdgeAIManagerView.swift`):** Sample Darwin `TASK_VM_INFO` `phys_footprint` (`MACH_TASK_BASIC_INFO` fallback), TTFT, total duration (`< 5.0 s` target), tok/s, and baseline/peak/post-unload memory inside `LLMInferenceService`, log `[EdgeAI Perf]`, stream via `EdgeAIRuntimeSnapshot.lastPerformanceMetrics`, and display compact live indicators on both Recovery and Settings → Edge AI Engine.
  2. **Pre-Night `priorEvaluation` EMA Prompt Alignment (`DatabaseService.fetchPreviousDailyEvaluation`, `PromptBuilder.swift`, `LLMInferenceService.swift`):** Fetch the prior date's evaluation before building prompts so RHR, HRV, and respiratory deltas match `computeReadinessContributors` without same-night EMA contamination.
  3. **Nocturnal Respiratory Rate (`0x6A`) → `v5_respiratory_rate` Migration & Body Balance Pillar:** Add idempotent `v5` SQLite columns (`sleep_episodes.average_respiratory_rate`, `daily_evaluations.nocturnal_respiratory_rate`, `daily_evaluations.respiratory_rate_baseline`), aggregate valid `0x6A` `8.0...28.0 brpm` medians in `SyncCoordinator`, compute 14d EMAs in `DailyEvaluationEngine` → `SignalProcessor.computeReadinessContributors`, preserve both `v5` columns in `LLMInferenceService`, and bump `org.openring.rawReprocessVersion = 4` for lossless launch backfill.
  4. **Six Structural Decoders (`0x49`/`0x4C`/`0x4F`/`0x44`/`0x6F`/`0x70`):** Add slice-safe `SleepSummary1`, `SleepSummary2`, `SleepSummary3`, `RawIBIEvent` (`300...2000 ms`), and `SpO2Event` (`70...100%`) in `EventPayloads.swift`/`RingEvent.swift` and promote all 6 tags to `isRecognized == true` in `RawTagSummary`.
  5. **Persistent `0x42` Clock Anchor & BLE Framing / `0x25` Hardening:** Persist `(org.openring.lastClockAnchorRingDs, org.openring.lastClockAnchorUnixSec)` in `UserDefaults` (`clearPersistedClockAnchor()` on reboot / Full Re-Sync), enforce `maxBufferBytes = 4096` + header desync recovery (`desyncDropCount`) in `PacketReassemblyEngine`, and gate `BLEEngine.provisionAuthKey(0x24)` on `0x25 status == 0x00` via a `5.0 s` timeout leak-proof `CheckedContinuation`.
  6. **Dedicated `AboutOpenRingView` Sub-Page:** Extract multi-row About OpenRing into `AboutOpenRingView.swift` so top-level `SettingsView` stays at 5 clean rows (`Ring Connection`, `Edge AI Engine`, `Temperature Units`, `About OpenRing`, `Advanced Options`).
* **Rationale:** Completes `DEC-024`'s Body Balance physiology, makes Metal memory/latency directly observable on-device before `v1.0` sideload packaging, hardens BLE packet framing and key provisioning against corrupt streams and rejected writes, eliminates clock-anchor restart drift, and keeps Settings uncluttered.
* **Consequences:** Shipped as **`v0.5`** (`0.5.0`, build `10`, commit `2156f87`, [`RELEASE_v0.5.md`](releases/RELEASE_v0.5.md), `167 + 58` tests) and hardened in **`v0.5.5`** (`0.5.5`, build `11`, [`RELEASE_v0.5.5.md`](releases/RELEASE_v0.5.5.md), **174 Swift Testing tests `72/10/43/18/31` + 58 `TestRunner` tests** adding `≥ 3h` primary & Ring Burst priority, `< 15m`/all-awake heuristic rejection, cross-restart `0x6A` respiratory rate inheritance, atomic `SleepViewModel`, live `0x0D` Ring Charging indicators, and `EdgeAIManagerView` Active Model dropdown). Per [DEC-027](#dec-027-roadmap-reprioritization-daily-steps-v06-5th-tab-workout-tracking-v07--oura-ring-gen-4--gen-5-v30), **`v0.6`** (Daily Steps Counter) and **`v0.7`** (5th Tab — Workout Tracking) now precede **`v1.0` (Phase 8)**.

---

### DEC-027: Roadmap Reprioritization: Daily Steps (`v0.6`), 5th Tab Workout Tracking (`v0.7`) & Oura Ring Gen 4 / Gen 5 (`v3.0`)
* **Status:** Accepted *(Roadmap Only — Implementation Deferred)*
* **Date:** 2026-12-23
* **Amends:** [DEC-018](#dec-018-native-swiftui-modular-architecture-4-tab-navigation--semantic-theming), [DEC-022](#dec-022-gen-3-fw-2104-overnight-sleep-synthesis-lossless-reprocessing-auto-sync-ux--v20v30-steps--apple-health-v031)
* **Context:** Following the `v0.5.5` release (`6928b88`), two core daily-use capabilities previously deferred to `v2.0` — **Daily Steps Counter** and the **5th Tab — Workout Tracking** — are high-priority enhancements to complete ahead of `v1.0` sideload hardening. In parallel, [`Th0rgal/open_oura`](https://github.com/Th0rgal/open_oura) expanded open BLE protocol/decoder coverage across **Oura Ring Gen 3, Gen 4, and Gen 5** while [`adhikary97/RingScope`](https://github.com/adhikary97/RingScope) demonstrated a local-first Swift/CoreBluetooth iOS Gen 4 client, motivating a safe `v3.0` expansion to Gen 4 & Gen 5 despite not currently owning physical Gen 4/5 hardware for testing.
* **Decision:**
  1. **Pull Daily Steps Counter (`DEC-022`) to `v0.6` (Next Up):** Decode daily step counts and activity totals from ring motion/activity packets (`0x50` `activity_info`, `0x47` `motion_event`, `0x6B` `motion_period`) into local SQLite WAL (with lossless raw-log reprocessing) and surface them in Readiness / Activity views without introducing a direct previous-day step penalty into Readiness scoring (`DEC-024`).
  2. **Pull 5th Tab — Workout Tracking (`DEC-018`) to `v0.7`:** Implement live HR zone streaming via BLE `0x22` feature mode, persist workout sessions locally in SQLite WAL with CSV/JSON export, and add a dedicated **Workouts** 5th tab in `MainTabView`.
  3. **Schedule Oura Ring Gen 4 & Gen 5 Support for `v3.0` (References: [`Th0rgal/open_oura`](https://github.com/Th0rgal/open_oura) & [`adhikary97/RingScope`](https://github.com/adhikary97/RingScope)):** Add Gen 4 and Gen 5 support alongside opt-in Write to Apple Health (HealthKit) in `v3.0`, structured around three safeguards since no physical Gen 4/5 ring is currently on hand:
     * **Hardware Generation Adapter:** Isolate Gen 3 vs. Gen 4 vs. Gen 5 auth/command/packet differences behind a `RingProtocolProfile` / firmware-version detection layer so Gen 3 stability is never regressed.
     * **Clean-Room & License Hygiene:** Re-implement documented Gen 4/5 BLE protocol details clean-room in Swift and verify upstream license compatibility before any direct code reuse so OpenRing's **GPLv3 + Apple App Store & Google Play Exception** (`DEC-014`) remains intact.
     * **Mock & Community Verification Gate:** Validate via deterministic unit tests + Gen 4/5 `OuraRingMock` profiles, ship behind an explicit `"Experimental (Gen 4/5)"` label initially, and graduate only after community physical Gen 4/5 captures confirm end-to-end reliability.
* **Rationale:** Delivers everyday activity and workout tracking before freezing `v1.0`, keeps `v2.0` focused on the opt-in same-tier model updater, custom GGUF import, and multi-platform expansion, and gives Gen 4 & Gen 5 support a safe, license-clean path in `v3.0` without risking Gen 3 regressions.
* **Consequences:** Updated [`docs/ROADMAP.md`](ROADMAP.md), [`README.md`](../README.md), [`docs/Decisions Log.md`](Decisions%20Log.md), and [`AboutOpenRingView.swift`](../Sources/OpenRingUI/Views/AboutOpenRingView.swift). Subsequent milestone numbering was shifted forward by `+0.1` in [DEC-028](#dec-028-morning-to-burst-score-alignment-qwen3-memory-protection-stale-coaching-detection-ui-polish--shifted-v07v09-milestones-v06) (`v0.6` Alignment/AI Memory/UI Polish → `v0.7` Steps → `v0.8` Workouts → `v0.9` Gen 3 `.raw`/SpO2/Stress → `v1.0` → `v2.0` → `v3.0`).

---

### DEC-028: Morning-to-Burst Score Alignment, Qwen3 Memory Protection, Stale-Coaching Detection, UI Polish & Shifted `v0.7`–`v0.9` Milestones (`v0.6`)
* **Status:** **Accepted & Implemented (`v0.6`)**
* **Date:** 2026-12-23
* **Amends:** [DEC-011](#dec-011-on-device-sleep-staging-recovery-hardware-hypnogram--fallback), [DEC-027](#dec-027-roadmap-reprioritization-daily-steps-v06-5th-tab-workout-tracking-v07--oura-ring-gen-4--gen-5-v30)
* **Context:** Morning (`08:07`) and afternoon (`13:31`) physical iPhone screen recordings on `v0.5.5` uncovered seven concrete UX/runtime issues plus an opportunity to incorporate [`Th0rgal/open_oura`](https://github.com/Th0rgal/open_oura) Gen 3 findings: (1) morning Raw Sensors fixed `±5%` HR heuristic staging under-reported Deep & REM and included high-motion awake spikes in nocturnal vitals, creating avoidable morning-vs-afternoon drift; (2) cold-loading 2.5 GB `Qwen3-4B` triggered `didReceiveMemoryWarningNotification` mid-stream and silently halted after `"Rest"` with no notice; (3) afternoon Ring Burst upgrades left morning Raw Sensors coaching on screen with no stale indicator; (4) Sleep stayed pinned on yesterday (`2026-12-22`) after syncing today (`2026-12-23`); (5) `TypewriterTextCard` showed its empty placeholder while Metal GPU was warming; (6) `withAnimation` around `TabView(selection:)` caused iOS 26 Liquid Glass tab bar lag during swipes; and (7) Settings' `About OpenRing` subtitle truncated and Readiness's `Syncing XX%` digits jittered.
* **Decision:**
  1. **Morning-to-Burst Score Alignment (`SignalProcessor.classifyNocturnalSleepStages`, `aggregateNocturnalVitals`, `SyncCoordinator`, `DailyEvaluationEngine`):** Upgrade morning heuristic sleep staging to percentile-adaptive (`p18/p25/p28/p50/p70/p78/p92`), ultradian-weighted, HRV-informed, and 3-epoch temporally smoothed staging, plus stillness-gated nocturnal RHR/HRV aggregation (`motionIntensity <= 0.30`) and `org.openring.rawReprocessVersion = 6`.
  2. **Qwen3 Memory-Warning Notice & `increased-memory-limit` Entitlement:** Add [`Sources/OpenRingApp/OpenRing.entitlements`](../Sources/OpenRingApp/OpenRing.entitlements) (`com.apple.developer.kernel.increased-memory-limit = true`) ahead of `v1.0`, wire `LLMInferenceService.unloadModel(reason: .memoryWarning)` to publish a user-facing `lastInterruptionMessage`, and restore previous coaching in `CoachViewModel` on interruption instead of leaving truncated partial tokens.
  3. **Stale-Coaching Detection (`v6_ai_synthesis_metadata`):** Add idempotent SQLite columns `ai_synthesis_generated_at` and `ai_synthesis_source` (`"raw_sensors"` / `"ring_burst"`) on `daily_evaluations` and show an **"Updated Ring Burst Data Available"** banner on `RecoveryCoachView` when finalized hardware sleep supersedes morning Raw Sensors coaching.
  4. **Video UI & Polish Fixes:** Pass `event.evaluationDate` into `sleepVM.refresh(for:)` (pinning dates only on `hasExplicitDateSelection == true`), add a Metal GPU warming state to `TypewriterTextCard`, drop the outer `withAnimation` in `MainTabView.tabSwipeGesture`, switch `About OpenRing` subtitle to `.caption2` + `.minimumScaleFactor(0.85)`, and add `.monospacedDigit()` to `Syncing XX%`.
  5. **Shifted Roadmap & Saved `open_oura` Blueprints:** Promote this release to **`v0.6`** (`0.6.0`, build `12`), shifting upcoming milestones to **`v0.7`** (Daily Steps Counter — saving `open_oura` `horizon-ring3-protocol-cheatsheet.md`/`oura-analysis` blueprint), **`v0.8`** (5th Tab Workout Tracking — saving `open_oura` `0x22`/`oura_realtime_listener.py` blueprint), **`v0.9`** (Remaining Gen 3 `.raw` tags `0x4A`/`0x5C`/`0x6C`/`0x6D`, `CAP_CVA_PPG_SAMPLER`, overnight SpO2 `0x6F`/`0x70` & daytime stress), **`v1.0`**, **`v2.0`**, and **`v3.0`** (Apple Health + unified Gen 3/4/5 `RingProtocolProfile` seam).
* **Rationale:** Eliminates all seven observed physical-device UX/runtime glitches in one cohesive `v0.6` release while tightening morning-vs-afternoon physiological consistency and documenting exact protocol references for `v0.7`–`v3.0`.
* **Consequences:** Shipped as **`v0.6`** (`0.6.0`, build `12`, commit `ebcab70`, [`RELEASE_v0.6.md`](releases/RELEASE_v0.6.md)), verified with **179 Swift Testing tests across 9 suites (`73/10/44/19/33`)** + **58 standalone `TestRunner` tests** (0 errors, 0 warnings on both Swift `6.1.2` and Swift `6.4.4`).

---

### DEC-029: Daily Steps Counter: Calibrated `0x50` Active-Pair & `0x47`/`0x6B` Decoders, `v7_activity_steps` SQLite, Day-Level Precedence & Readiness Activity UI (`v0.7`)
* **Status:** **Accepted & Implemented (`v0.7` — Ready for Hardware Testing)**
* **Date:** 2026-12-23
* **Implements:** [DEC-022](#dec-022-gen-3-fw-2104-overnight-sleep-synthesis-lossless-reprocessing-auto-sync-ux--v20v30-steps--apple-health-v031) (Item 4), [DEC-027](#dec-027-roadmap-reprioritization-daily-steps-v06-5th-tab-workout-tracking-v07--oura-ring-gen-4--gen-5-v30) (Item 1, shifted to `v0.7` in [DEC-028](#dec-028-morning-to-burst-score-alignment-qwen3-memory-protection-stale-coaching-detection-ui-polish--shifted-v07v09-milestones-v06))
* **Context:** Physical Oura Ring Gen 3 (`fw 2.10.4`) captures already archived daytime `0x50` (`activity_info`), `0x47` (`motion_event`), and `0x6B` (`motion_period`) payloads inside `raw_ingestion_log`. Initial physical iPhone testing against 6 days of real wear (`2026-12-18`–`2026-12-23`, `6,586` rows) and iPhone Fitness ground truth (`2026-12-23`: `6,937` steps) revealed that Gen 3 `fw 2.10.4` `0x50` payloads are **not** uniform 1-byte MET arrays: bytes `>= 50` (`0x32...0xFF`) exhibit a 13.5× histogram cliff at `50` and in `94.5%` (`511/541`) of occurrences form 2-byte active pairs `(steps >= 50, metByte)` followed immediately by a realistic MET byte (`11..79` → `1.1..7.9 MET`), while bytes `< 9` (`0x00`, `0x07`, `0x08`) are non-wear / mode headers and `9...49` are quiet 1-byte MET readings (`0` steps). Treating all `0x50` bytes as raw MET inflated Dec 23 to `27,637` steps / `1,430 kcal`; parsing calibrated active pairs dropped Dec 23 to **`7,230` steps (`+4.2%` vs. iPhone Fitness `6,937`), `3.42 mi`, `290` active min (`L:244 M:45 H:1`), and `434 kcal`**. OpenRing also needed day-level `activity_0x50` precedence over `motion_0x47` (preventing overnight/gap motion contamination on `0x50` days), a tightened `0x47` fallback for `0x47`-only days, lossless purge-and-rebuild auto-healing on launch, and a non-overflowing multi-day steps bar chart — all without adding any previous-day step penalty to Readiness (`DEC-024`).
* **Decision:**
  1. **Calibrated `0x50` Active-Pair & `0x47`/`0x6B` Decoders + Activity DSP (`OpenRingCore`, [`EventPayloads.swift`](../Sources/OpenRingCore/Decoders/EventPayloads.swift), [`RingEvent.swift`](../Sources/OpenRingCore/Decoders/RingEvent.swift), [`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift)):**
     * Add `ActivityIntensityZone` (`.inactive < 1.5`, `.low 1.5..<3.0`, `.medium 3.0..<6.0`, `.high >= 6.0`) and deterministic helpers: `decodeMetByte(_:)` (piecewise MET per [`Th0rgal/open_oura`](https://github.com/Th0rgal/open_oura) `docs/native-decoder.md`), `classifyActivityZone(met:)`, `estimateStepsFromMet(_:durationSeconds:)` (`0` steps below `1.5 MET`), `estimateDistanceMeters(steps:strideMeters:)` (`0.762 m` default stride), and `estimateActiveCalories(met:durationSeconds:bodyWeightKg:)` (ACSM active kcal above `1.0 MET`, gated at `>= 1.5 MET`).
     * Add slice-safe typed `ActivitySample(minuteOffset:metValue:steps:isActivePair:)` + `ActivityInfoEvent` (`0x50`): walk `Array(body)` where `b >= 50` decodes a 2-byte active pair `(steps: Int(b), met: min(18.0, decodeMetByte(next)))` (or trailing burst `met = clamp(2.0...5.0, 1.5 + b/40.0)` at packet boundary), `9...49` decodes a quiet 1-byte MET sample with `0` steps, and `< 9` (`0x00`/`0x07`/`0x08`) is skipped — verified on real captured Dec 23 25B walk payload (`1,088` steps, `7.9` peak MET, `10` active pairs) and quiet 14B capture (`0` steps, `6` active min).
     * Add tightened `MotionEvent` (`0x47`, 4–6B: requires `motionSeconds >= 10` when `stepSignal == nil`, scales `stepSignal` by `1.0×` / `1.4×` high-activity capped at `motionSeconds * (highActivityFlag ? 2 : 1)`, clamps MET `1.5...8.0` only when `signal > 0 || highActivityFlag`) and `MotionPeriod` (`0x6B`, 12-bit `periodCode` + unpacked 2-bit symbols), preserving legacy `.motion(intensityValues:)` fallback intact.
  2. **SQLite `v7_activity_steps` Schema, Day-Level Precedence & Launch Auto-Heal (`OpenRingStorage`, [`Models.swift`](../Sources/OpenRingStorage/Models.swift), [`DatabaseService.swift`](../Sources/OpenRingStorage/DatabaseService.swift), [`SyncCoordinator.swift`](../Sources/OpenRingStorage/SyncCoordinator.swift)):**
     * Promote `0x50` (`activity_info`) to **Recognized** in `RawTagSummary`.
     * Add idempotent migration `v7_activity_steps` creating `activity_intervals (timestampMs INTEGER PRIMARY KEY, metValue, estimatedSteps, activeSeconds, activeCalories, source)` + `idx_activity_ts`, `ActivityIntervalRecord`, `DailyActivitySummary` (24-bin local `hourlySteps`, `goalProgress`, zone minutes, `usesActivityMetPackets`), `DatabaseStats.activityCount`, `RawReprocessSummary.activityIntervalsUpdated`, and `deleteAllActivityIntervals()`.
     * Enforce both **per-minute `ON CONFLICT(timestampMs)` precedence** and **day-level `activity_0x50` precedence** in `buildDailyActivitySummary`: whenever a calendar day has any `activity_0x50` rows, all daily totals (`totalSteps`, active minutes, intensity breakdown, `activeCalories`, `hourlySteps`, `intervalCount`) are computed strictly from `activity_0x50` (eliminating overnight sleep and daytime gap `motion_0x47` noise), while `0x47`-only days cleanly fall back to `motion_0x47`.
     * Wire `SyncCoordinator` 1-minute binning (`alignToMinuteBin`) over `info.samples`, 30-second coalescing for `0x47`, completion emissions on activity-only syncs, and full `deleteAllActivityIntervals()` purge + lossless rebuild inside `reprocessStoredRawPackets` (`0x47`, `0x50`, `0x6B`), triggered automatically via **`org.openring.rawReprocessVersion = 8`** in [`OpenRingApp.swift`](../Sources/OpenRingApp/OpenRingApp.swift) — keeping [`DailyEvaluationEngine.swift`](../Sources/OpenRingStorage/DailyEvaluationEngine.swift) Readiness scoring untouched (`DEC-024`).
  3. **Recovery AI Activity-Load Context (`OpenRingAI`, [`PromptBuilder.swift`](../Sources/OpenRingAI/Prompt/PromptBuilder.swift), [`LLMInferenceService.swift`](../Sources/OpenRingAI/Service/LLMInferenceService.swift)):**
     * Extend `PromptBuilder` (`buildPrompt` & `buildBiometricStatusTable`) and `LLMInferenceService.generateRecoverySynthesis(for:)` to inject optional **Yesterday's Steps & Distance** (`mi`/`km` honoring `DistanceUnit`), **Yesterday's Active Burn** (kcal + Med/High minutes), and **Today's Activity So Far** when non-trivial (`>= 500` steps or `>= 50` kcal), enriching the *Actionable Recovery Protocol* with recent physical load while preserving `DEC-024`'s zero Readiness step penalty.
  4. **Readiness Steps Card, Clipped Multi-Day Steps Trend, Configurable Goal & Data Export (`OpenRingUI`, `OpenRingApp`):**
     * Add [`DailyStepsCard.swift`](../Sources/OpenRingUI/Components/DailyStepsCard.swift) (monospaced step count, zero-`GeometryReader` `StepsProgressBarShape` goal bar, `mi`/`km` distance via `DistanceUnit.formatDistance(meters:)`, active minutes, active burn kcal, 24-hour `BarMark` distribution chart, honest `"Ring Activity"` vs. `"Motion Est."` badge, intensity breakdown, and VoiceOver labels).
     * Wire `DashboardViewModel` (`dailyActivitySummary`, `trendActivitySummaries`, `refreshDailyActivity`), render `DailyStepsCard` in both evaluated and daytime-only states on [`ReadinessDashboardView.swift`](../Sources/OpenRingUI/Views/ReadinessDashboardView.swift), and add a **Daily Steps** `BarMark` sub-chart inside [`TrendChartsView.swift`](../Sources/OpenRingUI/Components/TrendChartsView.swift) using a `+1 day` X-domain (`barWindowDomain`), `.chartPlotStyle { $0.clipped() }`, dashed goal `RuleMark`, and compact trailing `k` Y-axis labels (`0`, `5k`, `10k`, `1.5k`) so the rightmost day bar never overlaps Y-axis labels.
     * Add independent `DistanceUnit` (`mi` / `km`, default `mi`) and `DailyStepGoalPreference` (`4,000`–`20,000`, default `8,000`) in [`Theme.swift`](../Sources/OpenRingUI/Theme/Theme.swift) & **Settings → Preferences** ([`SettingsView.swift`](../Sources/OpenRingUI/Views/SettingsView.swift)), surface **Activity Intervals** stats and file-based **Activity & Steps** CSV/JSON export (`openring-activity.csv` / `openring-activity.json`) in [`SettingsViewModel.swift`](../Sources/OpenRingUI/ViewModels/SettingsViewModel.swift) & [`AdvancedSettingsView.swift`](../Sources/OpenRingUI/Views/AdvancedSettingsView.swift), and bump version to **`0.7.0` / `v0.7`** (build `13`).
* **Rationale:** Aligns OpenRing's `0x50` decoder directly with real physical Gen 3 `fw 2.10.4` telemetry and iPhone Fitness ground truth (`+4.2%` accuracy vs. `4×` inflation), prevents overnight/gap `0x47` leakage on `0x50` days, self-heals existing local databases cleanly on upgrade via `rawReprocessVersion = 8`, honors `DEC-024` by keeping Readiness free of arbitrary step penalties, and maintains strict zero-cloud sovereignty.
* **Consequences:** Shipped as **`v0.7`** (`0.7.0`, build `13`, commit `43d538e`, [`RELEASE_v0.7.md`](releases/RELEASE_v0.7.md)), verified with **191 Swift Testing tests across 9 suites (`77/10/47/21/36`)** + **58 standalone `TestRunner` tests** (0 errors, 0 warnings on both Swift `6.1.2` and Swift `6.4.4`). **`v0.8`** (5th Tab — Workout Tracking via `0x22`) is next up.

---

### DEC-030: Sleep & Readiness Firmware Calibration: `0x58`/`0x4C` Exact Ring Burst Parity, Recalibrated Fallback Curves, Raw 30s Metrics, `0x80` Nocturnal HR Isolation & Firmware Audit Export
* **Status:** **Accepted & Implemented** *(Unstaged on top of `v0.7` `43d538e` for iPhone validation)*
* **Date:** 2026-12-24
* **Amends:** [DEC-024](#dec-024-scoring-calibration-v2-7-contributor-sleep-score--multi-window-readiness-model-v032-amends-dec-016)
* **Context:** To objectively validate user reports that overnight sleep quality felt overstated on mediocre/restless nights, we first shipped a read-only **Sleep Firmware Audit** (`.txt`) exporter ([`SleepFirmwareAudit.swift`](../Sources/OpenRingStorage/SleepFirmwareAudit.swift) surfaced in **Settings → Advanced Options → Diagnostics & Hardware Triage**) comparing OpenRing's computed episodes against archived Gen 3 `fw 2.10.4` packets (`0x49`, `0x4C`, `0x4F`, `0x58`, raw 30-second `0x5A`, `0x76`, `0x72`, `0x6A`). Capturing 5 real consecutive nights (`2026-12-19`–`2026-12-23`, `openring-sleep-audit.txt`) revealed four concrete root causes of `+18` to `+26 pt` Sleep Score inflation and nocturnal HR distortion:
  1. **Exact Firmware Contributors (`0x58`) & Overall Sleep Score (`0x4C`):** Gen 3 `0x58` (`SleepSummaryContributors`) byte order is **`[Total (35%), Deep (10%), REM (10%), Efficiency (10%), Latency (10%), Restfulness (15%), Timing (10%)]`**, and `0x4C` (`SleepSummary2`) byte 11 (`efficiencyScore` / `firmwareSleepScore`) is the ring's overall firmware Sleep Score — matching the weighted `0x58` sum at **`MAE = 0.17 pts`** with **5/5 exact integer matches (`79, 75, 72, 63, 76`)** across Dec 19–23!
  2. **Overly Generous `DEC-024` Fallback Curves:** Zero-origin linear Total Sleep (`7h -> 100`) and Efficiency (`85% -> 100`, `75% -> 88`), low Deep/REM ceilings, `85` `nil` defaults, and lenient Restfulness inflated mediocre nights by `+18` to `+26 pts`.
  3. **5-Minute Downsampling & Motion Dilution:** Downsampling raw 30-second `0x5A` stages to 5-minute majority bins erased brief `0.5–2.5 min` awakenings before `computeWakeTransitionsPerHour` and `computeSleepLatencyMinutes` ran, while averaging 10×30s `0x72`/`0x6A` motion frames diluted `highMotionBurstRatio` by `7×–21×`.
  4. **`0x80` Green-PPG Contamination of Nocturnal Vitals:** Daytime/green-PPG `0x80` rows inside `[startTime, endTime]` dragged nocturnal `lowestHR` down from `57–64 bpm` to `45–48 bpm` and further diluted `highMotionBurstRatio`.
* **Decision:**
  1. **Read-Only Sleep Firmware Audit Export (`SleepFirmwareAudit.swift`, `SettingsViewModel.swift`, `AdvancedSettingsView.swift`):** Retain **Export Sleep Firmware Audit (.txt)** (`openring-sleep-audit.txt`) in **Settings → Advanced Options** comparing OpenRing nights side-by-side against archived `0x49`/`0x4C`/`0x4F`/`0x58`/`0x76` summaries and un-downsampled raw 30-second `0x5A` & `0x72`/`0x6A` metrics.
  2. **Verified `0x58`/`0x4C` Firmware Mapping & Recalibrated Fallback Curves (`OpenRingCore`, [`EventPayloads.swift`](../Sources/OpenRingCore/Decoders/EventPayloads.swift), [`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift)):**
     * Add typed contributor accessors + `toSleepContributors()` on `SleepSummaryContributors` (`0x58`) and `firmwareSleepScore` alias on `SleepSummary2` (`0x4C` byte 11).
     * Update `SleepContributors.compositeScore` weights to **`35% Total, 10% Deep, 10% REM, 10% Efficiency, 10% Latency, 15% Restfulness, 10% Timing`**.
     * Recalibrate `computeSleepContributors(...)` fallback curves (`MAE = 3.0 pts` across all 5 real audit nights vs. `+18` to `+26 pts` previously): Total Sleep `0` at `<= 110m` → `100` at `510–600m` (`8h 30m–10h`, taper to `80` at `>= 720m`); Efficiency `50% -> 0` to `94%+ -> 100`; Deep `80m+ -> 100`; REM `110m+ -> 100`; Latency U-curve `20 + 80*(l/10)` below `10m`, `100` at `10–20m`, linear to `0` at `>= 75m` (`75` neutral if `nil`); Restfulness `100 - 7.5*max(0, wakes/hr - 0.5) - 35*max(0, motionRatio - 0.05)`; Timing optimal midpoint `12:00 AM – 2:15 AM` (`-22 pts/hr` outside, `75` neutral if `nil`).
  3. **SQLite `v8_sleep_firmware_calibration`, Raw 30s Preservation & `0x80` Nocturnal HR Isolation (`OpenRingStorage`, `OpenRingApp`):**
     * Add idempotent migration `v8_sleep_firmware_calibration` adding `biometric_samples.source` (`"hrv_0x5D"` vs. `"ibi_0x80"`) and 5 optional columns on `sleep_episodes` (`firmwareSleepScore`, `firmwareContributorsJson`, `rawWakeTransitionsPerHour`, `rawLatencyMinutes`, `rawHighMotionBurstRatio`) plus `deleteAllBiometricSamples()`.
     * In [`SyncCoordinator.swift`](../Sources/OpenRingStorage/SyncCoordinator.swift): tag `0x5D` (`"hrv_0x5D"`) and `0x80` (`"ibi_0x80"`), include `0x49`/`0x4C`/`0x4F` in `reprocessTags`, compute `rawLatencyMinutes` and `rawWakeTransitionsPerHour` on raw 30-second `0x5A` stages *before* 5-minute downsampling, compute `rawHighMotionBurstRatio` from raw 30-second `0x72`/`0x6A` samples, and attach matched `±120s` `0x58`/`0x4C` hardware summaries to `SleepEpisodeRecord`.
     * In [`DailyEvaluationEngine.swift`](../Sources/OpenRingStorage/DailyEvaluationEngine.swift): isolate nocturnal HR/HRV/Recovery Index/motion calculations to `source != "ibi_0x80"` (`0x5D` rows when present), use `firmwareContributors` + `firmwareSleepScore` directly on finalized Ring Burst nights (exact firmware parity), and feed raw 30s latency/wake-rate/motion metrics into recalibrated `computeSleepContributors(...)` whenever `0x58` is absent (e.g., morning Raw Sensors).
     * Bump `org.openring.rawReprocessVersion` from `8` → **`9`** in [`OpenRingApp.swift`](../Sources/OpenRingApp/OpenRingApp.swift) for automatic lossless self-healing on launch.
* **Rationale:** Grounds OpenRing's Sleep Score and Readiness vitals in verified on-ring hardware ground truth (`5/5` exact firmware matches on Ring Burst, `3.0 pt` MAE on morning fallback) while preserving 100% offline deterministic auditability and lossless local diagnostics.
* **Consequences:** Eliminates `+18` to `+26 pt` Sleep Score inflation and `0x80`-induced nocturnal RHR distortion automatically via `v8_sleep_firmware_calibration` + `rawReprocessVersion = 9`; see updated formulas in [`Math_Logic.md`](Math_Logic.md).




### DEC-031: Edge AI Latency Optimization (Conditional Morning Preload, System-Prompt KV-Cache Reuse, Compact Prompt & Metal Flash Attention)
* **Date:** 2026-12-24 (`v0.7.6`, app `0.7.6`, build `15`)
* **Status:** Accepted & Implemented
* **Context:** Physical-device profiling of `Qwen3-4B-Q4_K_M` on iPhone showed `13.14s` cold synthesis latency (`TTFT 7.44s`, `Decode 5.70s` @ `18.1 tok/s`, `Peak 474.7 MB`). Breaking cold TTFT apart revealed three addressable overheads: (~4.0s cold GGUF mmap + Metal init on button tap, ~1.0s re-prefilling the static system prompt from scratch on every run due to full `llama_memory_clear`, and ~457 dynamic tokens of verbose 4-column Markdown table pipes/targets running in a `2048`-token context without explicit Flash Attention). Meanwhile, preloading a 2.5 GB model on *every* daytime app open would waste RAM and battery once today's overnight data is already synced.
* **Decision:**
  1. **Conditional Morning Launch/Sync Preload ([`LLMInferenceService.swift`](../Sources/OpenRingAI/Service/LLMInferenceService.swift), [`OpenRingApp.swift`](../Sources/OpenRingApp/OpenRingApp.swift)):**
     * Add `preloadModelIfAwaitingOvernightData(forDate:)` triggered asynchronously on launch and foreground resume alongside BLE reconnect/auto-sync.
     * Preloads **only** when today (`yyyy-MM-dd` local) has **neither** a `DailyEvaluationRecord` **nor** a `SleepEpisodeRecord`, is strictly foreground-only (`DEC-007`), coalesces if the user taps Synthesize mid-preload, cancels/unloads cleanly on background or model switch, and backs off after `didReceiveMemoryWarning` until model reconfiguration.
  2. **System-Prompt KV-Cache Pre-Warm & Prefix Reuse ([`LlamaCppBackend.swift`](../Sources/OpenRingAI/Backend/LlamaCppBackend.swift), [`InferenceBackend.swift`](../Sources/OpenRingAI/Backend/InferenceBackend.swift), [`PromptBuilder.swift`](../Sources/OpenRingAI/Prompt/PromptBuilder.swift)):**
     * Add `PromptBuilder.systemPromptPrefix(format:)` and `InferenceBackend.prewarmPromptPrefix(_:)` + `lastPromptPrefixCacheStats`.
     * During morning preload, `LlamaCppBackend` pre-evaluates `systemPromptPrefix` into sequence 0's KV cache on `runtimeQueue`; on subsequent `generate()` calls, `reusablePrefixTokenCount(cached:prompt:)` matches the longest shared token prefix (leaving at least 1 trailing token for logits), validates `llama_memory_seq_pos_min`/`max`, trims only suffix tokens via `llama_memory_seq_rm(memory, 0, reused, -1)`, and prefills only the uncached suffix (falling back safely to `llama_memory_clear` on mismatch/error).
  3. **Compact Prompt Format & Explicit Metal Flash Attention (`n_ctx = 1024`):**
     * Move static physiological target thresholds into the KV-cached `systemPrompt` and format `buildBiometricStatusTable(...)` as concise `Key: Value` lines carrying identical metrics, pre-night EMA baselines, deltas, and daily activity load.
     * Explicitly enable `ctxParams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED` and reduce default `contextLength` from `2048` → `1024` in `LlamaCppBackend`.
  4. **Step-by-Step Recovery Telemetry ([`InferencePerformanceMetrics.swift`](../Sources/OpenRingAI/Model/InferencePerformanceMetrics.swift), [`TypewriterTextCard.swift`](../Sources/OpenRingUI/Components/TypewriterTextCard.swift)):**
     * Measure and surface `modelLoadSeconds`, `prefillSeconds`, `decodeSeconds`, `wasPreloaded`, `decodeTokensPerSecond`, `cachedPrefixTokens`, and `totalPromptTokens` as 3 step tiles (**Load · Prefill · Decode**) with a `Warm` pill and `KV X/Y` indicator.
* **Rationale:** Eliminates cold model load and static prompt prefill off the user-tap critical path without degrading daytime RAM usage or changing 4B model quality, while exposing transparent step-level telemetry to distinguish prefill overhead from the physical memory-bandwidth decode ceiling.
* **Consequences:** Physical iPhone testing on `Qwen3-4B-Q4_K_M` confirmed total latency dropped **`13.14s` → `6.48s`** (2.0× faster), warm same-day prefill dropped to **`0.07s`** (`KV 521/522`), decode stayed at the hardware ceiling (`18.5 tok/s`), and Peak RSS dropped **`474.7 MB` → `329.1 MB`** (`-31%`).


### DEC-032: 5th Tab — Workout Tracking (Hardware-Verified Gen 3 Exercise HR `0x22`/`0x73`/`0x74`, `v9_workout_sessions` & 5-Zone HR Preferences)
* **Date:** 2026-12-24 (`v0.8`, app `0.8.0`, build `16`)
* **Status:** Accepted & Implemented
* **Context:** To ship live Workout Tracking in `v0.8` without guessing unverified Gen 3 BLE bytes, we first built a safe Gate 0 diagnostic probe (`runWorkoutFeatureModeProbe`) and ran 15s and 45s captures on physical Gen 3 hardware (`fw 2.10.4` / `api 1.18.0`). Probe v1 revealed `SetFeatureModeExt(exerciseHR=0x03, requestedSubscription=0x03)` was rejected (`23 03 01`, ASCII `0x61` `"EHR_NOK_MC"`), whereas Probe v2 proved `2f 03 22 03 02` (`mode=requested=0x02`) returns `23 03 00`, turns the green LED **ON** (`"hr enable"`, `"EHR_mode:2,2"`, `"PPG_cont;25"`), buffers paired 4+1-peak `0x73` (`ehr_trace_event`) 512-pt FFT spectral packets every ~6s (`floor(bin * 25*60/512)` integer BPM, `channel 0x00` PPG + `channel 0x01` ACM cadence) plus `0x74` (`ehr_acm_intensity_event`) every ~14s (`UnsolicitedListenRX = 0`), and `2f 03 22 03 00` cleanly turns the green LED **OFF** (`"fea off"`, `"EHR_mode:0,0"`). Live walk testing also confirmed that unmerged odd 9-byte `0x73` tail packets (#5 weakest peak) caused false Z5 spikes (`172`/`196 bpm`) and that a horizontal activity pill bar conflicted with 5-tab swipe navigation.
* **Decision:**
  1. **Gen 3 Exercise HR Streaming & Paired Spectral Tracker (`OpenRingCore`, `OpenRingMock`):**
     * Decode `0x73` (`EhrTraceEvent`) and `0x74` (`EhrAcmIntensityEvent`) in [`EventPayloads.swift`](../Sources/OpenRingCore/Decoders/EventPayloads.swift) / [`RingEvent.swift`](../Sources/OpenRingCore/Decoders/RingEvent.swift).
     * In [`BLEEngine.swift`](../Sources/OpenRingCore/Engine/BLEEngine.swift): activate via `2f 03 22 03 02`, poll read-only every `6s` using an isolated workout cursor (never mutating `lastSyncedRingTimestamp`), merge `(even, odd)` `±1.5s` `0x73` pairs via `mergePairedEhrTraceWindows` (dropping solitary odd tail fragments and preserving ring-clock spacing), enforce `0x10` history-sync mutual exclusion, auto-rearm on mid-workout reconnect, cap at 4 hours, and guarantee `2f 03 22 03 00` LED-off teardown (`stopWorkoutHRStream` / `ensureExerciseHRStopped`).
     * In [`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift): implement `EhrSpectralTracker` (`amplitude >= 3`, `0.5×/1×/2×` ACM cadence penalty, `45–155 bpm` cold-start prior, and physiological rate-of-change spike suppression), 5-zone `HeartRateZone`, Tanaka `defaultMaxHeartRate(ageYears:)`, gap-clamped `accumulateHRZones`, and Karvonen `%HRR → MET` active calorie estimation.
  2. **Crash-Safe `v9_workout_sessions` Storage & Compact AI Context (`OpenRingStorage`, `OpenRingAI`):**
     * Add idempotent SQLite WAL migration `v9_workout_sessions` (`workout_sessions` + `workout_hr_samples` `ON DELETE CASCADE`, non-cascading `ON CONFLICT DO UPDATE` checkpoints), promote `0x73`/`0x74` to **Recognized**, keep 8 ring-safe `WorkoutActivityType` cases (`running`, `walking`, `cycling`, `hiit`, `yoga`, `hiking`, `rowing`, `other` — excluding lifting/strength for ring safety; no manual workout fallback), isolate workouts from `reprocessStoredRawPackets()`, and scope workout calories to Workouts + Recovery AI context (zero Readiness penalty per `DEC-024`, zero double-counting vs `0x50`).
     * Keep `PromptBuilder.systemPrompt` byte-identical (`DEC-031` KV cache intact), inject compact 1-line workout summaries for completed sessions `≥ 5m`, and suppress morning Qwen3 Metal preload via `LLMInferenceService.setWorkoutActive(_:)` while a workout is active.
  3. **5-Tab Shell, Swipe-Safe Workouts UI & Age / 5-Zone Settings (`OpenRingUI`, `OpenRingApp`):**
     * Expand `MainTabView` to 5 tabs ordered **`Readiness | Sleep | Workouts | Recovery | Settings`**, hoisting `WorkoutViewModel` with single-consumer BLE fan-out and a tappable `LIVE` return banner.
     * Use a native dropdown **Workout Type** menu in [`WorkoutsView.swift`](../Sources/OpenRingUI/Views/WorkoutsView.swift), an opt-in **Keep Screen Awake** toggle safely managing `isIdleTimerDisabled`, atomic `SelectedWorkoutDetail` sheet presentation for [`WorkoutDetailSheet.swift`](../Sources/OpenRingUI/Views/WorkoutDetailSheet.swift), inline **Age** picker in **Settings → Preferences** + [`HeartRateZonesView.swift`](../Sources/OpenRingUI/Views/HeartRateZonesView.swift) (Tanaka Max HR, optional manual override `120–220 bpm`, and all 5 standard HR zones), and **Workouts (CSV / JSON)** exports.
* **Rationale:** Grounds live workout heart rate in empirically verified Gen 3 `fw 2.10.4` hardware telemetry while protecting battery/LED safety, preventing swipe/sheet/spike glitches, and keeping `v0.7.6`'s Edge AI latency optimizations and `DEC-030` sleep accuracy untouched.
* **Consequences:** Delivers end-to-end offline live Workout Tracking on Gen 3 rings with **219 / 219** Swift Testing tests passing (0 warnings on Swift `6.1.2` & `6.4.4`); promotes **`v0.9`** (Remaining Gen 3 `.raw` Decoders, Overnight SpO2 & Daytime Stress) to Up Next.


### DEC-033: `v0.9` — Gen 3 `.raw` Decoders, Overnight SpO2 (`0x6F`/`0x70`/`0x77`), Daytime Stress & Opt-In Ring Feature Controls
* **Date:** 2026-12-24 (`v0.9`, app `0.9.0`, build `17`)
* **Status:** Accepted & Implemented
* **Context:** Following `v0.8`, OpenRing's lossless `raw_ingestion_log` already archived tens of thousands of Gen 3 `.raw` packets (`0x43`, `0x45`, `0x4A`, `0x5C`, `0x61`, `0x6C`, `0x6D`, plus opt-in `0x6F`/`0x70`/`0x77` SpO2 packets when hardware feature `0x04` is enabled). Physical Gen 3 (`fw 2.10.4` / `api 1.18.0`) validation confirmed two key hardware findings: (1) toggling **Overnight SpO2 Sensing (`0x04`)** via `2f 03 22 04 01` immediately transitions the ring to `Hardware Mode: Automatic (0x04)`, and (2) enabling **Real Steps (`0x0B`)** emits `0x6C: 0b 01 00` + `0x43: "RSMode;1"` followed every `30.0 s` by paired 14-byte `0x7E` + `0x7F` packets (28-byte compressed ML accelerometer feature vectors intended for Oura's closed-source step classifier, not integer step totals), confirming OpenRing should keep using its calibrated `0x50` step decoder and avoid streaming unnecessary `0x7E`/`0x7F` flash/battery overhead.
* **Decision:**
  1. **Gen 3 Decoders & Feature Control APIs (`OpenRingCore`, `OpenRingMock`):**
     * Upgrade `SpO2Event` (`0x6F`/`0x70`) for both Gen 3 multi-sample packed-header payloads and legacy single-sample packets; add structural `SpO2DCEvent` (`0x77`), semantic `FeatureSessionEvent` (`0x6C`), ASCII-extracting `RingDebugEvent` (`0x43`/`0x45`/`0x61`), and structural `PPGAmplitudeEvent` (`0x4A`), `SleepSessionMetaEvent` (`0x5C`), and `SignedSensorBlockEvent` (`0x6D`, 9B `Int16` & 13B `Int24` — fixing the prior `spo2_ibi_and_amplitude` mislabel).
     * Expand `OuraFeatureId` (`0x02`, `0x03`, `0x04`, `0x0B`, `0x0D`) and expose auth-gated, workout-excluded `queryFeatureStatus`, `queryAllFeatureStatuses`, and `setFeatureMode` (`250 ms` pacing + read-back) in [`BLEEngine.swift`](../Sources/OpenRingCore/Engine/BLEEngine.swift).
     * Add strictly non-diagnostic (`DEC-005`) `computeSpO2Summary` (`≥ 5` valid samples, *Optimal / Good / Fair / Variations Noted*) and stillness-gated 15-minute `computeDaytimeStress` (excluding sleep, workouts, `MET ≥ 2.0`, `motionIntensity > 0.25`; 45% HR / 45% HRV / 10% skin temp with 3-bucket smoothing into *Restored / Relaxed / Engaged / Stressed*) in [`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift).
  2. **Additive `v10_spo2_and_stress` Storage & KV-Safe AI Prompt Enrichment (`OpenRingStorage`, `OpenRingAI`):**
     * Ship idempotent migration `v10_spo2_and_stress` (`spo2_samples` + nullable overnight SpO2 columns on `sleep_episodes` and `daily_evaluations`, `DatabaseStats.spo2Count`, zero `DEC-024` Readiness penalty), promote the 8 newly decoded tags to **Recognized** in `RawTagSummary`, label `0x7E`/`0x7F` as `real_steps_features_1/2 (raw)`, add single-pass on-the-fly `fetchDaytimeStressSummary(forDate:)` / `fetchDaytimeStressSummaries(from:to:)`, and bump `rawReprocessVersion` `9 → 10` (preserving `workout_sessions` / `workout_hr_samples`).
     * Keep `PromptBuilder.systemPrompt` byte-identical (`DEC-031` KV cache preserved), append conditional compact `SpO2:` and `Yesterday Stress:` lines, and enforce `DEC-005` non-diagnostic language via an automated clinical-term denylist test.
  3. **Sleep SpO2, Readiness Daytime Stress & Decluttered Ring Features UI (`OpenRingUI`, `OpenRingApp`):**
     * Add `OvernightSpO2Card` on Sleep (with a 2-line *"No Overnight SpO2 Recorded"* empty state & 1-tap Ring Features link), `DaytimeStressCard` on Readiness above Live Daytime Vitals, and a multi-day **Daytime Stress (`Restored` vs `Stressed`)** chart in `TrendChartsView` aligned to `+1 day` `paddedWindowDomain` + `.clipped()`.
     * Keep **Gen 3 Ring Features** in `RingConnectionView` focused strictly on the opt-in **Overnight SpO2 Sensing (`0x04`)** toggle (removing the non-actionable read-only rows and Real Steps `0x0B` toggle), and add **Overnight SpO2** + **Daytime Stress** CSV/JSON exports in `AdvancedSettingsView`.
* **Rationale:** Completes OpenRing's Gen 3 local telemetry coverage (Overnight SpO2, Daytime Stress, and archived `.raw` visibility) with zero cloud egress, zero clinical/diagnostic claims (`DEC-005`), zero Readiness regressions (`DEC-024`), and zero KV-cache regressions (`DEC-031`).
* **Consequences:** Delivers full Gen 3 telemetry parity ahead of `v1.0` with **231 / 231** Swift Testing tests passing (0 warnings on Swift `6.1.2` & `6.4.4`); promotes **`v1.0` — Production Sideload Release** to Up Next.


### DEC-034: `v1.0` — Production Sideload Release (`willRestoreState` Background BLE, Native Apple SQLite Encryption, Zero-Egress Audit & Branded Packaging)
* **Date:** 2026-12-24 (`v1.0`, app `1.0.0`, build `18`)
* **Status:** Accepted & Implemented
* **Context:** To ship OpenRing `v1.0` as a hardened, daily-driver open-source iOS sideload release (deferring App Store submission metadata to `v2.0` per `DEC-021`), four production gates remained: (1) completing CoreBluetooth `willRestoreState` background sync (`FR-BLE-02`), (2) enabling native Apple hardware SQLite encryption at rest (`FR-DAT-01`) + verifying 1-year WAL scale, (3) formally verifying the biometric zero-egress air-gap and wellness copy (`DEC-005`/`DEC-006`/`DEC-014`), and (4) packaging a custom App Icon, Launch Screen, single-source versioning, and untracked local `.xcconfig` signing.
* **Decision:**
  1. **Native Apple SQLite File Protection (`completeUntilFirstUserAuthentication`, refining `DEC-021`):**
     * On iOS, cold-relaunching a terminated app in the background via CoreBluetooth `willRestoreState` while the iPhone is locked overnight cannot open an *existing closed* file protected with `NSFileProtectionCompleteUnlessOpen` (`SQLITE_CANTOPEN`).
     * We therefore use **`SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION`** + **`FileProtectionType.completeUntilFirstUserAuthentication`** on `Application Support/openring/`, `openring.sqlite`, `-wal`, and `-shm` ([`DatabaseService.swift`](../Sources/OpenRingStorage/DatabaseService.swift)), matching `KeychainAuthKeyStore`'s `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` — full hardware AES-256 encryption before first unlock while guaranteeing locked-screen background BLE sync reliability.
  2. **Full `willRestoreState` Background BLE Sync (`FR-BLE-02`):**
     * Wire `OpenRingAppDelegate` (`@UIApplicationDelegateAdaptor`) in [`OpenRingApp.swift`](../Sources/OpenRingApp/OpenRingApp.swift) to detect `UIApplication.LaunchOptionsKey.bluetoothCentrals` launches, keep `LLMInferenceService` strictly foreground-gated (`30–60 MB` background RAM), start `BLEEngine(restoreIdentifier: "OpenRingCentralRestoreID")` immediately on launch, and bracket background drains with a bounded `UIBackgroundTaskIdentifier` + `checkpointWAL()`.
     * Complete `BLECentralBridge.willRestoreState` → `BLEEngine.handleWillRestoreState` handoff for `.connected`/`.connecting`/`.disconnected` peripherals with a 25-second bounded deadline, `maxPages = 64`, non-destructive cursor preservation, and `BackgroundSyncTelemetry` surfaced in **Advanced Options**.
  3. **Automated Zero-Telemetry Air-Gap Audit & Branded Sideload Packaging:**
     * Enforce the biometric air-gap and GPLv3 attribution (`DEC-014`) via automated static tests in [`OpenRingUITests.swift`](../Tests/OpenRingUITests/OpenRingUITests.swift), publish [`SECURITY_AND_PRIVACY_AUDIT.md`](SECURITY_AND_PRIVACY_AUDIT.md), and set `SettingsViewModel.zeroNetworkVerified = true`.
     * Ship `Sources/OpenRingApp/Assets.xcassets` (`1024×1024` custom brushed-titanium & emerald-cyan biometric pulse `AppIcon` + `#0D1117` obsidian `UILaunchScreen`), switch `Info.plist` to `$(MARKETING_VERSION)` / `$(CURRENT_PROJECT_VERSION)` (`1.0.0` / `18`), and move personal `DEVELOPMENT_TEAM` out of `project.pbxproj` into gitignored `Config/LocalSigning.xcconfig` included via `Config/OpenRing.xcconfig`.
* **Rationale:** Eliminates locked-screen `willRestoreState` database failures, prevents accidental `DEVELOPMENT_TEAM` commits, enforces zero biometric egress mechanically in CI/unit tests, and delivers a polished sideloadable `v1.0` app experience.
* **Consequences:** Closes all Phase D `v1.0` sideload gates with **234 / 234** Swift Testing tests passing (0 warnings on Swift `6.1.2` & `6.4.4`) plus clean `generic/platform=iOS` `xcodebuild`; promotes **`v2.0` (Model Updater & Platforms)** to Up Next.
