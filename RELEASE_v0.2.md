# OpenRing `v0.2-testable` Release Notes

> [!NOTE]
> **Historical Release Snapshot:** Git tag `v0.2-testable` (`e3f3a7a`) has been superseded by **`v0.3` (`0.3.0`)** — see [**`RELEASE_v0.3.md`**](RELEASE_v0.3.md) for current release notes.

**Release Version:** `v0.2-testable` (Physical Gen 3 Hardware Triage & Incremental Sync Milestone)  
**Builds On:** [`v0.1-testable`](RELEASE_v0.1.md) (`c3b9226`)  
**Target Platforms:** iOS 17.0+ (iPhone & iPad), macOS 14.0+  
**Toolchain:** Swift 6 (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`; verified on Xcode 27.3 / Swift `6.4.4` per `.swift-version`)  
**License:** GNU General Public License v3.0 (with Apple App Store & Google Play Exception)  
**Hardware Validated:** Physical Oura Ring Gen 3 (`oura_A038F8A7331B`, firmware `2.10.4` / API `1.18.0` / bootloader `1.0.1` / BT stack `5.0.12`) + macOS `OuraRingMock` Virtual Ring  

---

## Executive Summary

**OpenRing `v0.2-testable`** hardens the BLE protocol, history sync throughput, daytime biometric ingestion, and background reconnect experience based on live physical **Oura Ring Gen 3** hardware testing on iPhone. Every Gen 3 control response opcode now matches real Nordic firmware framing, multi-page sync drains up to 4–8× faster with persistent per-page incremental cursors and micro-batched SQLite WAL commits, daytime ring wear immediately populates heart rate/HRV and temperature telemetry, and routine background idle timeouts reconnect automatically on foreground return.

> [!NOTE]
> **Scope Transparency (`v0.2-testable` vs. Deferred Phases):**
> - **Edge AI:** Still runs the offline simulated backend (`MockInferenceBackend`, tag `simulated-mock-v0.1`), explicitly labeled in the UI as `"Simulated AI (Mock Backend — On-Device llama.cpp Deferred)"`. No `.gguf` download is required to build or deploy in Xcode. Real on-device `llama.cpp` + Metal GPU inference (`Llama-3.2-3B-Instruct-Q4_K_M.gguf`, `~2.02 GB`) remains scheduled for **Phase 6B**.
> - **Overnight Sleep Triage & Hardening:** Physical Gen 3 overnight sleep verification (`0x5D`/`0x4B`/sleep summaries) is the next T5 step; background `willRestoreState`, pointer-safe ring flash ACK, SQLite encryption at rest, formal network sandbox audit, and remaining binary decoders remain scheduled for **Phase 8**.

---

## What's New Since `v0.1-testable` (`c3b9226`)

### 1. Real Oura Ring Gen 3 Odd Response Tags & GATT Reliability (`OpenRingCore`, `OpenRingMock`, `OpenRingUI`)
* **Odd Response Opcode Framing (`request + 1`):** Updated `BLEEngine.processPacket` and `OuraRingMock.processCommand` to match verified physical Gen 3 firmware behavior:
  * **`0x0C` → `0x0D` (Battery):** Parses battery percentage (`payload[0]`) and logs optional charging status byte (`payload[1]`).
  * **`0x08` → `0x09` (Firmware):** Parses the real 18-byte layout `[api(3), fw(3), bootloader(3), btStack(3), mac(6)]`, extracting firmware version from `bytes[3..<6]` (while logging API/bootloader/BT stack versions) with fallback for 3-byte binary and printable UTF-8 payloads.
  * **`0x10` → `0x11` (History Page Summary):** Parses `eventsReceived` (`payload[0]`) and `bytesLeft` (`UInt32 LE`, `payload[2..<6]`) to drive immediate page transitions and termination.
  * **`0x12` → `0x13` (TimeSync ACK):** Decodes 4-byte LE ring uptime deciseconds (`payload[0..<4]`) and resets the incremental sync cursor automatically if a ring reboot is detected (`lastSyncedRingTimestamp > ringUptime`).
  * **`0x24` → `0x25` (SetAuthKey ACK):** Logs provisioning status; on `status == 0x00`, automatically re-triggers the `0x2F/0x2B` auth handshake so factory-reset provisioning transitions directly to `Connected (Authenticated)` without manual reconnect.
* **Zero-Silent-Drop Diagnostics & Write Spacing:**
  * Added an `else` catch-all in `BLEEngine.processPacket` logging every unhandled control/error packet (`< 0x41`, including `0x2F/0x2F`) with tag and payload hex.
  * Implemented `peripheral(_:didWriteValueFor:error:)` in `BLECentralBridge` and logged `98ed0002` write characteristic properties on discovery.
  * Added `150 ms` spacing between `0x0C` and `0x08` in `SettingsViewModel.readBatteryAndFirmware()` so back-to-back GATT writes do not collide on Gen 3 Nordic firmware.

### 2. Fast Incremental History Sync, Per-Page Checkpointing & Micro-Batched SQLite (`OpenRingCore`, `OpenRingStorage`, `OpenRingUI`, `OpenRingApp`)
* **Higher Throughput & `bytesLeft`-Driven Pagination:** Raised default `BLEEngine.requestHistorySync` page size from `16` → **`64` events/page** and max pages from `32` → **`512`**. Stops immediately when `0x11` reports `bytesLeft == 0` and continues draining partial pages whenever `bytesLeft > 0`.
* **In-Flight Sync Guard & Persistent Incremental Cursor:**
  * Duplicate `requestHistorySync` calls while a sync is active are safely ignored without resetting pagination or sending duplicate `0x10` requests.
  * `lastSyncedRingTimestamp` is checkpointed **after every completed page** (and on mid-sync disconnect) and persisted via `UserDefaults` (`org.openring.ble.lastSyncedRingTimestamp` wired in `OpenRingApp.swift`), so incremental syncs resume across app relaunches and mid-sync drops.
* **Live Sync Progress & Full Re-Sync UI:**
  * Added `HistorySyncStatus` and `BLEEngine.syncStatuses` fanned out through `MainTabView.observeSharedBLEStreams()` to `SettingsViewModel`.
  * **Settings → Sync History (0x10)** disables while syncing, displays a trailing spinner, and renders live progress (`"Page <N> • <E> events • <K.K> KB left"`).
  * Added **Full Re-Sync from Start (0x10)** calling `resetSyncCursor()` + `requestHistorySync(startTimestamp: 0)`.
* **Micro-Batched SQLite WAL Streaming (`SyncCoordinator`):** Buffered streamed `RingEvent`s in memory (`streamBatchSize = 64`) and flushed atomically via single-transaction `database.saveSyncBatch(...)` on 64-event thresholds, idle debounce, stream close, and `async stopSync()` — eliminating per-packet disk commits while preserving `0x42` time-sync anchoring across chunks.

### 3. Clean Background/Idle Disconnects & Automatic Foreground Reconnect (`OpenRingCore`, `OpenRingApp`)
* **Non-Alarming Idle Disconnects:** Separated `handleDidFailToConnect(error:)` from `handleDisconnected(error:)`. Routine iOS BLE idle/supervision timeouts (`CBError.connectionTimeout` code 6 and `CBError.peripheralDisconnected` code 7) transition cleanly to `.disconnected` with an `.info` log instead of displaying a red error banner.
* **Persisted Ring UUID & Foreground Auto-Reconnect:**
  * Persists the last authenticated peripheral UUID (`org.openring.ble.lastRingUUID` in `OpenRingApp.swift`) and upgrades `BLECentralBridge.connect(to:)` to fall back to `CBCentralManager.retrievePeripherals(withIdentifiers:)`.
  * Added `BLEEngine.reconnectLastRing()`, invoked automatically on cold launch (`.task`) and foreground resume (`scenePhase == .active`), while respecting explicit user disconnects (`Disconnect Ring`).

### 4. Live Daytime `0x80` IBI Ingestion, Temperature Counter & Gen 3 Raw Tags (`OpenRingStorage`, `OpenRingUI`)
* **Daytime `0x80` (`green_ibi_quality`) Ingestion:** Wired `.interBeatIntervals` into both streaming and batch paths in `SyncCoordinator.makeBiometricSampleFromIBI`, filtering physiological beats (`300...2000 ms`), computing mean heart rate and **outlier-safe adjacent-pair rMSSD**, and persisting `BiometricSampleRecord` rows immediately on daytime syncs (firing `syncCompletions` even when no sleep episode exists).
* **Temperature Telemetry Counter:** Added `DatabaseService.DatabaseStats.temperatureCount` and surfaced **Temperature Samples Stored** in `SettingsView` under **Data Sovereignty & Local Storage**.
* **Labeled Real Gen 3 Raw Tags:** Added human-readable labels (`isRecognized: false`) in `RawTagSummary.tagMetadata(for:)` for 4 tags observed on live Gen 3 hardware: `0x43` (`debug_log (raw)`), `0x45` (`debug_state (raw)`), `0x5B` (`ble_connection (raw)`), and `0x61` (`debug_data (raw)`).

### 5. Repository Hygiene
* Updated `.gitignore` to ignore local tooling and Xcode workspace artifacts (`.swift-version`, `.swiftpm/`, `*.xcodeproj/project.xcworkspace/`, `*.pkg`) while keeping `OpenRing.xcodeproj/xcshareddata/xcschemes/OpenRing.xcscheme` tracked and keeping personal `DEVELOPMENT_TEAM` signing IDs out of git.

---

## Automated Test Suite Verification

Verified under **Xcode 27.3 / Swift `6.4.4`** (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`) with **0 errors and 0 compiler warnings** across all libraries, executables, and test targets:

*(Note: Apple's older Swift `6.1.2` Command Line Tools reports a strict-concurrency error in `OpenRingUI`; use Swift `6.4.4` per `.swift-version` or Xcode 27.3+.)*

### 1. SwiftPM Swift Testing Targets (`88 tests in 9 suites — 0 failed`)
| Test Target | Suites | Tests | Delta vs `v0.1` | Coverage Highlights |
| :--- | :---: | :---: | :---: | :--- |
| `OpenRingCoreTests` | 5 | 41 | +12 | Framing, AES-128-ECB, decoders, DSP, odd response tags (`0x0D`/`0x09`/`0x11`/`0x13`/`0x25`), `< 0x41` catch-all, `bytesLeft` pagination, per-page cursor checkpointing, `0x13` reboot reset, idle disconnect vs errors, `reconnectLastRing()`, `UserDefaults` persistence |
| `OpenRingMockTests` | 1 | 10 | +2 | 15B nonce, `0x42`, 4-stage `0x4B`, 190-event stream, MTU chunking, odd response tags, `maxEvents` + `bytesLeft` multi-page (`12`-page @ 16 and `3`-page @ 64) end-to-end sync |
| `OpenRingStorageTests` | 1 | 18 | +6 | `v1`/`v2` migrations, `temperatureCount`, real `0x80` daytime IBI ingestion & outlier-safe adjacent-pair rMSSD, 64-event micro-batched streaming & `stopSync()` flush, `0x43`/`0x45`/`0x5B`/`0x61` tag labels |
| `OpenRingAITests` | 1 | 10 | — | `PromptBuilder`, simulated backend metadata, foreground Jetsam gate, `isBusy` error recovery, pre-`finish()` persistence |
| `OpenRingUITests` | 1 | 9 | +2 | `DashboardViewModel`, `SleepViewModel`, `CoachViewModel`, `SettingsViewModel` key flows, diagnostics, `updateSyncStatus` progress/in-flight state, `refreshDatabaseStats()` temperature count |
| **Total** | **9** | **88** | **+22** | **88 Passed, 0 Failed** |

### 2. Standalone Consolidated `TestRunner` (`58 Passed, 0 Failed`)
* **All 58 consolidated tests pass** with **0 errors, 0 warnings**; 30-day SQLite range query benchmark (8,640 samples) verified at **`< 1.0 ms`** (`~0.77–0.78 ms`, target `< 10.0 ms`).

---

## What Remains Deferred & Next Up

* **Next Up (T5 Overnight Sleep Triage):** Run an overnight wear session on physical Oura Ring Gen 3 to verify `0x5D` HRV, `0x4B`/`0x4E`/`0x5A` hardware hypnograms, `0x42` bedtime/wake alignment, and capture real sleep summary tag layouts (`0x49`/`0x4C`/`0x4F`/`0x58`).
* **Phase 6B (On-Device LLM Runtime):** Integrate `llama.cpp` XCFramework + Metal GPU for `Llama-3.2-3B-Instruct-Q4_K_M.gguf` (`~2.02 GB`), SHA-256 verification, and physical-device RAM profiling.
* **Phase 8 (Production Hardening & Extended Decoders):**
  * Background BLE `willRestoreState` reconnection/sync within iOS's 30-second execution budget.
  * Pointer-safe ring flash ACK protocol.
  * SQLite encryption at rest (`NSFileProtectionComplete` / SQLCipher) and formal network sandboxing/entitlements audit.
  * Remaining binary decoders (`0x44`/`0x60` IBI + `SignalProcessor.computeRmssd` outlier-adjacency fix, `0x6F`/`0x70` SpO2, `0x49`/`0x4C`/`0x4F`/`0x58` sleep summaries, and 3-axis/MAD `0x47`/`0x6B`/`0x72` motion).

---

## Getting Started & Validation

1. **Structured Validation Suite (`T5`):** Follow [**`TEST_VALIDATION_GUIDE.md`**](TEST_VALIDATION_GUIDE.md) for the updated `v0.2-testable` macOS automated/mock and physical iPhone + Oura Ring Gen 3 test cases.
2. **Physical Ring Deployment Guide:** Follow [**`TESTING_WITH_RING.md`**](TESTING_WITH_RING.md) to deploy `OpenRing.xcodeproj` to your iPhone (no `.gguf` download required).
