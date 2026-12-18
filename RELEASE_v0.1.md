# OpenRing `v0.1-testable` Release Notes

> [!NOTE]
> Tag `v0.1-testable` (`c3b9226`) is preserved here as a historical snapshot and has been superseded by **`v0.2-testable`** — see [**`RELEASE_v0.2.md`**](RELEASE_v0.2.md).

**Release Version:** `v0.1-testable` (Hardware & Mock Triage Milestone)  
**Target Platforms:** iOS 17.0+ (iPhone & iPad), macOS 14.0+  
**Toolchain:** Swift 6 (`-swift-version 6`, strict concurrency complete)  
**License:** GNU General Public License v3.0 (with Apple App Store & Google Play Exception)  
**Supported Hardware:** Oura Ring Gen 3 (Horizon & Heritage, Nordic Semiconductor nRF52 BLE) + macOS `OuraRingMock` Virtual Ring  

---

## Executive Summary

**OpenRing `v0.1-testable`** is the inaugural end-to-end testable milestone of the offline-first, zero-telemetry, open-source native Swift 6 client for Oura Ring hardware. It brings together real Bluetooth Low Energy (BLE) discovery and authentication, Keychain-backed dual auth key flows, native `libsqlite3` WAL persistence with lossless raw packet archival, deterministic physiological scoring, 60 FPS SwiftUI hypnogram charts, in-app diagnostic observability, and an honestly labeled simulated Edge AI recovery pipeline.

> [!NOTE]
> **Scope Transparency (`v0.1-testable` vs. Deferred Phases):**
> - **Edge AI in `v0.1-testable`:** The Recovery tab currently runs `MockInferenceBackend` (`simulated-mock-v0.1`), explicitly labeled in the UI as **`"Simulated AI (Mock Backend — On-Device llama.cpp Deferred)"`**. `LlamaCppBackend` is a scaffold stub, and **no `.gguf` model download is required** to build or deploy in Xcode. Real on-device `llama.cpp` + Metal GPU inference (`Llama-3.2-3B-Instruct-Q4_K_M.gguf`, `~2.02 GB`) is deferred to **Phase 6B**.
> - **Hardening & Extended Decoders:** `willRestoreState` background sync, pointer-safe ring flash ACK, SQLite encryption at rest, formal network sandboxing/entitlements audit, and additional firmware decoders informed by physical ring captures are deferred to **Phase 8**.

---

## What's Included in `v0.1-testable`

### 1. Core Protocol, Cryptography & Diagnostics (`OpenRingCore`)
* **Nordic GATT Protocol & Framing:** Decodes Oura's `[Tag: 1B, Length: 1B, Payload: LB]` wire framing, `0x42` time-sync anchors (`anchoredTimestampMs`), and history event tags (`0x5D` HRV, `0x46`/`0x69`/`0x75` temperature, `0x4B`/`0x4E`/`0x5A` 4-stage-per-byte hardware hypnograms, `0x80` green IBI quality, plus `.raw` archival for unrecognized tags).
* **AES-128-ECB PKCS#7 Handshake & Dual Key Flows:** Automated challenge-response authentication (`0x2F/0x2B` → `0x2C` → `0x2D` → `0x2E`), supporting both **pre-paired 16-byte hex key import** and **factory-reset key provisioning (`Packet 0x24`)**.
* **Keychain Persistence (`KeychainAuthKeyStore`):** Persists the active 16-byte AES-128 key across app launches using Apple `SecItem*` APIs (`kSecClassGenericPassword`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`).
* **Hardened `BLEEngine` Actor:** Initialized on launch (`await bleEngine.start()`), with `NSLock`-guarded peripheral tracking, race-free characteristic readiness gating, local-timezone clock sync (`0x12`), 15-second scan timeout, paginated history sync (`0x10`), and battery/firmware telemetry (`0x0C`/`0x08` + GATT `0x180F`/`0x2A19` and `0x180A`/`0x2A26` fallbacks).
* **Offline Diagnostic Logger (`DiagnosticLogger`):** Bounded ring-buffered Swift 6 actor capturing structured `[BLEEngine]`, `[SyncCoordinator]`, `[DatabaseService]`, `[LLMInferenceService]`, and `[OpenRingApp]` events for local inspection and export.

### 2. Native SQLite WAL Storage & Sync Pipeline (`OpenRingStorage`)
* **Zero-Dependency SQLite Engine:** Native `libsqlite3` C-API actor configured in WAL mode (`v1_initial_schema` + `v2_testable_columns` adding `temperatureBaseline` and `sleepStagesEncoded`), with full SQLite error propagation and savepoint-safe transactional batching (`saveSyncBatch`).
* **Lossless Raw Archival & Tag Inspector:** Archives every incoming BLE frame in `raw_ingestion_log` and powers the in-app **Raw Event Tag Inspector** (`fetchRawTagSummaries()`, `fetchRecentRawEvents()`) to identify recognized vs. unrecognized (`.raw`) firmware tags on real hardware.
* **Sub-Millisecond Range Queries:** Indexed prepared statements delivering 30-day biometric range queries (8,640 samples) in **`0.72 ms`** (target `< 10 ms`).
* **Accurate `SyncCoordinator` Pipeline:** Anchors ring decisecond timestamps via Tag `0x42` (falling back to host wall-clock time when absent — never 1970/1975), unpacks all 4 stages/byte via `SleepSessionAccumulator`, persists hardware `sleepStages`, and emits `syncCompletions` to auto-refresh UI tabs.

### 3. Deterministic Physiological Algorithms (`OpenRingCore` & `OpenRingStorage`)
* **HRV (rMSSD) Formulation:** Vectorized `Accelerate` (`vDSP`) rMSSD calculation with physiological beat and jump filtering (live IBI ingestion wiring deferred to Phase 8 after T5 hardware captures).
* **14-Day Rolling Baselines:** Exponential Moving Average (EMA, $\alpha = 2/15 \approx 0.1333$) tracking resting heart rate, HRV, and persisted nocturnal skin `temperatureBaseline` (`daily_evaluations`).
* **Deterministic Readiness & Sleep Scores ($0–100$, `DEC-016`):**
  * **Readiness Score:** Multi-factor autonomic model penalizing elevated RHR, suppressed HRV, nocturnal temperature elevation ($> +0.50^\circ\text{C}$), and sleep efficiency deficits.
  * **Sleep Score (`DEC-016`):** Polysomnography-aligned 4-component formulation (duration 35, efficiency 30, deep sleep 20, REM sleep 15) with morning wake-up attribution and daytime nap guard (`minimumPrimarySleepSeconds = 10_800`).
* **Open Heuristic Sleep Stage Fallback (`DEC-011`):** Classifies Awake, Deep, REM, and Light epochs when hardware hypnograms are absent.
* **Isolated Daily AI Persistence:** Re-evaluating a day preserves only that date's existing AI synthesis and never copies yesterday's coaching onto a new day.

### 4. Honest Simulated Edge AI & Safe Service Lifecycle (`OpenRingAI`)
* **Simulated Backend (`MockInferenceBackend`, `simulated-mock-v0.1`):** Runs offline with live `AsyncStream<String>` token streaming, explicitly labeled in the UI as **`"Simulated AI (Mock Backend — On-Device llama.cpp Deferred)"`**.
* **Non-Diagnostic Prompt Pipeline (`PromptBuilder`, `DEC-005`, `DEC-012`):** Formats the Llama-3.2 instruct prompt with a biometric table (including Sleep Efficiency and graceful `episode == nil` handling) enforcing a 3-paragraph, `<140`-word sports-physiology structure with FDA SaMD disclaimers.
* **Foreground Jetsam Defense & Lifecycle Safety (`LLMInferenceService`, `DEC-007`, `DEC-017`):** Blocks both `loadModel(at:)` and generation when backgrounded, forwards `@Environment(\.scenePhase)` and iOS memory warnings from `OpenRingApp`, recovers cleanly from thrown errors without deadlocking `isBusy`, fetches date-matched sleep episodes, and commits SQLite records before finishing the token stream.
* **Deferred Phase 6B Runtime (`LlamaCppBackend`):** Scaffold stub prepared for future `llama.cpp` + Metal GPU integration with `Llama-3.2-3B-Instruct-Q4_K_M.gguf` (`~2.02 GB` via [`scripts/download_model.sh`](scripts/download_model.sh)).

### 5. Native SwiftUI Presentation Layer (`OpenRingUI` & `OpenRingApp`)
* **Modular Library Architecture (`DEC-018`):** Presentation isolated in `OpenRingUI` with thin `OpenRingApp` entry point and adaptive Light/Dark `Theme`.
* **4-Tab Navigation Shell (`MainTabView`):**
  - **Tab 1 (`ReadinessDashboardView`):** Live BLE status/battery bar, animated circular Readiness gauge (`Optimal Recovery`, `Good Recovery`, `Moderate Strain`, `Critical Recovery`), evaluation date, and 4 real-vitals comparison cards (`Resting HR`, `HRV (rMSSD)`, `Temperature`, `Sleep Efficiency`).
  - **Tab 2 (`SleepArchitectureView`):** Deterministic Sleep Score gauge, 60 FPS interactive hypnogram chart (SwiftUI `Charts`) plotting persisted hardware stages (`0x4B`/`0x4E`/`0x5A`) with fallback indicator, and stage duration breakdown.
  - **Tab 3 (`RecoveryCoachView`):** Honest simulated-AI banner, dynamic backend metadata card, live streaming typewriter card (`"Synthesize Morning Recovery"` / `"Regenerate Coaching"`), and FDA SaMD disclaimer footer.
  - **Tab 4 (`SettingsView`):** Interactive BLE controls (Scan/Stop Scan, Discovered Ring Picker with RSSI & Connect, Sync History `0x10`, Read Battery `0x0C` & Firmware `0x08`, Disconnect), Keychain-backed dual AES-128 key management (Hex Import & Factory-Reset `0x24` Provisioning), **"View Local Diagnostic Logs & Raw Packets"** inspector sheet, SQLite WAL stats, honest offline architecture posture copy, CSV/JSON `ShareLink` export, and Edge AI backend status.

### 6. Xcode & Virtual Ring Tooling (`OpenRing.xcodeproj` & `OpenRingMock`)
* **`OpenRing.xcodeproj`:** Configured for Swift `6.0` (`SWIFT_STRICT_CONCURRENCY = complete`), authoritative `Sources/OpenRingApp/Info.plist`, all 5 SwiftPM test targets in `OpenRing.xcscheme`, and **no mandatory `.gguf` resource copy** (`plutil` and `xmllint` verified).
* **Realistic Virtual Peripheral (`OuraRingMock` & `MockRunner`):** MTU-chunked `0x10` notification streaming with backpressure draining, authenticated command gating, `0x12`/`0x0C`/`0x08`/`0x24` support, and a **190-event** today-anchored night stream (1 `0x42`, 84 `0x5D`, 84 `0x46`, 21 four-stage-per-byte `0x4B` = 84 realistic epochs).

---

## Automated Test Suite Verification

Verified under **Swift `6.4.2` (`-swift-version 6`)** with **0 errors and 0 warnings** across all libraries, executables, and test targets:

### 1. SwiftPM Swift Testing Targets (`66 tests in 9 suites — 0 failed`)
| Test Target | Suites | Tests | Coverage |
| :--- | :---: | :---: | :--- |
| `OpenRingCoreTests` | 5 | 29 | Protocol framing, AES-128-ECB crypto, event decoders, DSP math, `BLEEngine` state machine, `DiagnosticLogger`, `anchoredTimestampMs`, Keychain/hex helpers |
| `OpenRingMockTests` | 1 | 8 | 15B nonce, `0x42` non-zero `unixSeconds`, 4-stage `0x4B` packing, 190-event night stream, MTU chunking/reassembly, `OuraRingMock` auth & opcode handling |
| `OpenRingStorageTests` | 1 | 12 | `v1`/`v2` migrations & disk upgrade, `temperatureBaseline` & `sleepStages`, transactions, date-matched queries, `RawTagSummary`, `SyncCoordinator` anchoring, `DailyEvaluationEngine` AI isolation & nap guard |
| `OpenRingAITests` | 1 | 10 | `PromptBuilder` (Sleep Efficiency & `episode == nil`), simulated backend metadata, foreground Jetsam gate (`loadModel` + generate), `isBusy` throw recovery, pre-`finish()` DB persistence, date-matched episode lookup |
| `OpenRingUITests` | 1 | 7 | `DashboardViewModel` real vitals & telemetry, `SleepViewModel` hardware vs heuristic staging, `CoachViewModel` simulated labeling & streaming, `SettingsViewModel` key flows, diagnostics, raw tag inspector & offline posture |
| **Total** | **9** | **66** | **66 Passed, 0 Failed (0.162s)** |

### 2. Standalone Consolidated TestRunner (`58 Passed, 0 Failed`)
```
==================================================
      OpenRing Swift 6 Core & Mock Test Suite     
==================================================
  [1]  Protocol & Packet Framing:           4 Passed
  [2]  Cryptographic Handshake (AES-128):   4 Passed
  [3]  History Event Decoders:              3 Passed
  [4]  Deterministic DSP & Readiness:       7 Passed
  [5]  Virtual BLE Mock & Streams:          3 Passed
  [6]  BLEEngine Central State Machine:     7 Passed
  [7]  Local Storage Engine (SQLite WAL):  10 Passed (30-day query: 0.72 ms)
  [8]  SyncCoordinator Event Ingestion:     3 Passed
  [9]  DailyEvaluationEngine Pipeline:      4 Passed
  [10] Edge AI Engine (LLMInference):       7 Passed
  [11] Native SwiftUI ViewModels & UI:      6 Passed
==================================================
 Test Results: 58 Passed, 0 Failed
==================================================
```

---

## Known Limitations & Deferred Scope

* **Phase 6B (Real On-Device LLM Runtime):** `LlamaCppBackend` is a scaffold stub; `llama.cpp` XCFramework/Metal integration, `~2.02 GB` `Llama-3.2-3B-Instruct-Q4_K_M.gguf` bundling/checksum validation, and physical-device peak RAM profiling are deferred until after T5 hardware triage.
* **Phase 8 (Production Hardening & Extended Decoders):**
  * Background BLE restoration (`willRestoreState`) reconnection/sync within iOS's 30-second execution budget.
  * Pointer-safe ring flash ACK protocol.
  * Encryption at rest (`NSFileProtectionComplete` / SQLCipher) and formal network sandboxing/entitlements audit.
  * Additional binary decoders informed by T5 physical ring captures (`0x44`/`0x60` IBI wired into `computeRmssd`, `0x6F`/`0x70` SpO2, `0x49`/`0x4C`/`0x4F`/`0x58` sleep summaries, and 3-axis/MAD `0x47`/`0x6B`/`0x72` motion).

---

## Getting Started & Validation

1. **Structured Validation Suite (`T5`):** Follow [**`TEST_VALIDATION_GUIDE.md`**](TEST_VALIDATION_GUIDE.md) for the complete macOS automated/mock and physical iPhone + Oura Ring Gen 3 test cases and triage templates.
2. **Physical Ring Deployment Guide:** Follow [**`TESTING_WITH_RING.md`**](TESTING_WITH_RING.md) to build and deploy `OpenRing.xcodeproj` to your iPhone (no `.gguf` download required).
3. **Run the Virtual BLE Ring on macOS:**
   ```bash
   swiftc -swift-version 6 -module-cache-path .build/cache -I .build -L .build \
     -lOpenRingCore -lOpenRingMock Sources/MockRunner/main.swift \
     -o .build/openring-mock
   DYLD_LIBRARY_PATH=.build .build/openring-mock
   ```
