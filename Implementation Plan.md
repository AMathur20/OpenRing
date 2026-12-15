# Phased Implementation Plan: OpenRing Native iOS Client

OpenRing is an offline, zero-telemetry, local-first mobile client for Oura Ring hardware (primarily Gen 3) built natively in Swift 6 and SwiftUI. It is designed to communicate directly with the ring over Bluetooth Low Energy (BLE), persist telemetry to a local SQLite database via native `libsqlite3` in WAL mode (zero external dependencies, per `DEC-015`), process biometric time series with deterministic DSP pipelines (rMSSD, RHR, nocturnal temperature, sleep stages), and generate offline athletic/wellness recovery summaries on-device.

> **Current Codebase Reality (Audit Baseline):** The repository currently contains a compiling architectural prototype / library scaffold (protocol framing, AES-128-ECB crypto, native `libsqlite3` WAL persistence, deterministic scoring formulas, and SwiftUI views), **not** yet a working end-to-end iOS app or real on-device LLM runtime. Critical runtime wiring, timestamp mapping, Keychain persistence, and SwiftPM/Xcode build defects prevent end-to-end testing today, and `LlamaCppBackend` is a 4-string stub with zero `llama.cpp`/Metal integration.

---

## Current Audit Status & Immediate Objective

> [!IMPORTANT]
> **Immediate Goal: Reach a Testable State (`v0.1-testable`) First**
> Before building full production features (background restoration, encryption at rest, or real `llama.cpp` + Metal inference), the immediate objective is to get OpenRing compiling cleanly and wired end-to-end so we can test against **both a physical Oura Ring (Gen 3) on iPhone and the macOS `OuraRingMock` / SwiftPM test suite** to discover exactly what works and what breaks on real hardware.

Key scoping decisions governing this testable milestone:

1. **Primary Testing Targets:** Physical Oura Ring Gen 3 paired with an iPhone (Xcode build + real BLE scan/connect/sync/diagnostic logging) **and** macOS `swift test` + `MockRunner` automated/mock testing.
2. **Edge AI Scope (Deferred Real Runtime):** Keep the simulated/mock AI backend (`MockInferenceBackend`) **explicitly labeled as simulated in the UI**, and unblock Xcode builds by removing the mandatory missing `.gguf` bundle resource. Real `llama.cpp` + Metal GPU integration is explicitly deferred to **Post-Testable Phase 6B**.
3. **Auth Key Flows:** Support **both** pre-paired 16-byte hex key import **and** factory-reset `Packet 0x24` key provisioning, persisted across app launches in iOS/macOS Keychain (`SecItem*`).
4. **Honest Status Tracking:** All phase statuses below have been audited against source code and corrected from inaccurate `COMPLETED` labels to reflect actual state (`COMPLETED`, `PARTIAL`, `STUBBED / PARTIAL`, or `NOT STARTED (DEFERRED)`).

---

## Immediate Track: Path to Testable State (`v0.1-testable`)

Work proceeds sequentially through **T1 → T5** to establish green builds, real BLE connectivity + observability, accurate data pipelines, honest simulated AI, and a structured hardware/mock triage runbook.

```
[T1: Green Builds & Honest Tests]
               │
               ▼
[T2: End-to-End BLE, Dual Key Flows & Diagnostics]
               │
               ▼
[T3: Fix Data-Corrupting Sync, Eval & UI Bindings]
               │
               ▼
[T4: Honest Simulated AI & Safe Service Lifecycle]
               │
               ▼
[T5: Hardware & Mock Triage Runbook ("See What's Not Working")]
               │
               ▼
   ┌───────────┴───────────┐
   ▼                       ▼
[Phase 6B: Real llama.cpp] [Phase 8: Hardening, Decoders & Audit]
```

### T1: Green Builds & Honest Automated Tests
**Objective:** Make SwiftPM (`swift build` / `swift test` under Swift 6 strict concurrency) and `OpenRing.xcodeproj` build cleanly out of the box, with real automated test discovery.

- **Fix Swift 6 Concurrency Errors in `OpenRingCore`:**
  - `Sources/OpenRingCore/Protocol/GATTConstants.swift`: Resolve the 9 Swift 6 strict-concurrency errors on non-`Sendable` `CBUUID` static `let`s (via `@preconcurrency import CoreBluetooth` or `nonisolated(unsafe)`).
- **Fix `Package.swift` Manifest Defects:**
  - Create `Tests/OpenRingUITests/` (or align target declaration) so the declared `OpenRingUITests` test target exists on disk.
  - Add `"OpenRingCore"` to target dependencies for both `MockRunner` and `OpenRingMockTests` (both `import OpenRingCore`).
  - Add `exclude: ["Info.plist"]` to the `OpenRingApp` executable target.
- **Unblock `OpenRing.xcodeproj`:**
  - `OpenRing.xcodeproj/project.pbxproj`: Remove the mandatory Copy Bundle Resources entry for the missing, gitignored `Models/Llama-3.2-3B-Instruct-Q4_K_M.gguf` so Xcode builds immediately without a ~2 GB model download.
  - Align `SWIFT_VERSION` from `5.0` to `6.0` (matching `Package.swift`'s `.swiftLanguageMode(.v6)`).
  - Clean up mixed `INFOPLIST_KEY_*` / `INFOPLIST_FILE` settings and fix the `GENERATE_INFOPLIST_KEY_CFBundleDisplayName` typo.
  - `OpenRing.xcodeproj/xcshareddata/xcschemes/OpenRing.xcscheme`: Populate `<TestAction>` with real testables instead of an empty block.
- **Reconcile Automated Test Suites & Build Docs:**
  - `Tests/OpenRingCoreTests/BLEEngineTests.swift`: Wire to Swift Testing (`import Testing`, `@Test` functions) instead of a plain `struct` with `assert()`/`fatalError()` so `swift test` actually runs BLE state-machine coverage.
  - Reconcile `Tests/TestRunner/main.swift` (currently holds the 56 `assert()`-based tests outside `Package.swift`) by migrating core assertions into proper SwiftPM `@Test` targets (`OpenRingCoreTests`, `OpenRingStorageTests`, `OpenRingMockTests`, `OpenRingAITests`, `OpenRingUITests`) or registering it cleanly, and fix `README.md` manual `swiftc` commands (missing `-emit-module` and `-swift-version 6`).
- **Exit Criteria:** `swift build` and `swift test` succeed cleanly under Swift 6 strict concurrency; `OpenRing.xcodeproj` builds and deploys to an iPhone without requiring `.gguf`; SwiftPM test targets execute non-trivial tests across all modules.

### T2: End-to-End BLE Wiring, Dual Key Flows & Diagnostic Observability
**Objective:** Make real BLE discovery, pairing/provisioning, syncing, battery reads, and raw-packet diagnostics actually work on both a physical Oura Ring and `OuraRingMock`.

- **Start & Stabilize `BLEEngine`:**
  - `Sources/OpenRingApp/OpenRingApp.swift`: Call `bleEngine.start()` on launch so `CBCentralManager` initializes and iOS requests Bluetooth permission.
  - `Sources/OpenRingCore/Engine/BLEEngine.swift`:
    - Fix the `BLECentralBridge.discoveredPeripherals` data race under `@unchecked Sendable` (protect/marshal peripheral map access onto a single isolation domain), guard against unsafe `unowned let engine` traps on deinit, and map `.unsupported` in `handleCentralStateChange`.
    - Fix the characteristic discovery order race (defer `authNonce()` until **both** `writeCharacteristic` and `notifyCharacteristic` with notifications enabled are ready).
    - Fix `synchronizeClock()` to pass the device's local timezone offset (`timezoneHalfHours`) instead of hardcoded UTC `0`.
    - Add a scan timeout (e.g., 15s) and explicit `stopScanning()` cleanup.
- **Dual Auth Key Flow + Keychain Persistence:**
  - `Sources/OpenRingCore/Crypto/OuraAuthCrypto.swift` (or a new Keychain store helper in `OpenRingCore` / `OpenRingStorage`): Implement `SecItem*` Keychain persistence (`load`/`save`/`delete`) for the 16-byte AES-128 auth key so keys survive app relaunches.
  - `Sources/OpenRingCore/Engine/BLEEngine.swift`: Change `authKey` from an immutable `private let` to mutable actor state (`updateAuthKey(_:)`) and add `provisionAuthKey(_:)` sending `OuraProtocolRequests.setAuthKey(_:)` (`Packet 0x24`) for factory-reset rings.
  - `Sources/OpenRingApp/OpenRingApp.swift`, `Sources/OpenRingUI/ViewModels/SettingsViewModel.swift`, `Sources/OpenRingUI/Views/SettingsView.swift`: Load persisted Keychain key at startup; wire **Import 16-byte Hex Key** (persist + update `BLEEngine`) **and** **Factory-Reset Provisioning (`0x24`)** (generate or supply key → write `0x24` → persist on success).
- **Wire Full BLE Actions & Response Parsing in UI:**
  - `Sources/OpenRingUI/ViewModels/DashboardViewModel.swift` & `SettingsViewModel.swift`: Subscribe to `bleEngine.states` and `bleEngine.discoveredRings` (exposing ring name and RSSI).
  - `Sources/OpenRingUI/Views/SettingsView.swift`: Add explicit interactive controls for **Scan → Select Discovered Ring (with RSSI) → Connect → Authenticate → Sync History (`0x10`) → Read Battery (`0x0C`) → Disconnect**.
  - `Sources/OpenRingCore/Engine/BLEEngine.swift`: Parse non-history responses (`tag < 0x41`) for battery (`0x0C`) and firmware (`0x08`), discover/read standard GATT Battery Service (`0x180F` / `0x2A19`) as fallback, expose battery/firmware state to UI, and implement paginated `0x10` `requestHistorySync()` draining (continuing until the ring signals no more events rather than stopping after a single 16-event request).
- **In-App Local Diagnostic Log & Raw-Event Inspector:**
  - Add an offline ring-buffered diagnostic logger capturing structured subsystem entries (`[BLEEngine]`, `[SyncCoordinator]`, `[DatabaseService]`, `[LLMInferenceService]`) and wire a **"View Local Diagnostic Logs"** view in `SettingsView.swift`.
  - Include a **Raw Event Tag Inspector** backed by `raw_ingestion_log` showing per-tag packet counts and hex previews (especially highlighting unrecognized `.raw` tags) so physical ring tests immediately reveal what firmware actually transmits.
- **Fix `OuraRingMock` & `MockDataGenerator` for Realistic BLE Testing:**
  - `Sources/OpenRingMock/OuraRingMock.swift`: Chunk `0x10` notifications to negotiated central MTU (`maximumUpdateValueLength`) and queue remainder via `peripheralManagerIsReady(toUpdateSubscribers:)` instead of dumping ~1,938 bytes in one `updateValue`; gate `0x10` on authenticated state; handle `0x12` (time sync), `0x0C` (battery), `0x08` (firmware), and `0x24` (key provisioning).
  - `Sources/MockRunner/main.swift`: Print the active mock auth key hex and connection/command logs on startup.
  - `Sources/OpenRingMock/MockDataGenerator.swift`: Fix `0x42` time-sync packet construction (include the 4-byte decisecond header + valid Unix seconds body so `unixSeconds != 0`) and pack 4 sleep stages per byte (2 bits/stage) to match hardware firmware instead of 1-stage-per-byte zero-padding.
- **Exit Criteria:** Both `MockRunner` and a physical Oura Ring can be scanned, selected by name/RSSI, connected, authenticated (via imported hex key or `0x24` provisioning), synced via `0x10`, queried for battery, and disconnected; key persists across relaunch; diagnostic log & raw tag inspector show live traffic.

### T3: Fix Data-Corrupting Sync, Evaluation & UI Binding Bugs
**Objective:** Ensure synced ring telemetry is stored with accurate timestamps, evaluated without corrupting records, and rendered accurately across Readiness and Sleep views.

- **Fix Decisecond-to-Unix Timestamp Mapping:**
  - `Sources/OpenRingStorage/SyncCoordinator.swift` & `Sources/OpenRingCore/Decoders/RingEvent.swift`: Stop multiplying raw `UInt32` ring deciseconds by `100` directly into Unix epoch milliseconds (which maps real ring uptime deciseconds to 1970 and mock timestamps to June 1975). Anchor ring deciseconds using Tag `0x42` (`.timeSync`) pairs `(ringDeciseconds, unixSeconds)` — falling back cleanly to host sync wall-clock anchor when `0x42` is absent — and log anchor drift in diagnostics.
- **Fix Sleep-Phase Consolidation, Batching & SQLite Error Handling:**
  - `Sources/OpenRingStorage/SyncCoordinator.swift`: Remove the fragile 1-stage-per-byte mock-padding workaround (which zeroes `baseDeep` on packet 0 and only reads `stages[0]` on subsequent packets, breaking 4-stage-per-byte hardware packets). Persist decoded hardware sleep stages per epoch, batch database writes in a SQLite transaction, and trigger `DailyEvaluationEngine.evaluateSleepSession` once per sync batch / session boundary instead of 84 times per night.
  - `Sources/OpenRingStorage/DatabaseService.swift`: Check and propagate/log SQLite errors in `execute(sql:db:)`, `runMigrations()`, `countRows()`, and `sqlite3_step` loops instead of silently discarding failures.
- **Fix `DailyEvaluationEngine` Bugs:**
  - `Sources/OpenRingStorage/DailyEvaluationEngine.swift`:
    - Fix the bug copying `priorEvaluation?.aiSynthesisMarkdown` and `priorEvaluation?.aiModelTag` onto **today's** `DailyEvaluationRecord` (preserve existing synthesis for `evalDate` only; leave `nil` on fresh evaluation).
    - Address the hardcoded `33.0°C` temperature baseline (add a persisted `temperatureBaseline` column via migration or compute/store rolling 14-day nocturnal temperature EMA, and stop silently overwriting primary sleep evaluations with daytime naps in `calculateWakeDate`).
- **Fix Dashboard Vitals, Auto-Refresh & Hardware Hypnogram Rendering:**
  - `Sources/OpenRingUI/ViewModels/DashboardViewModel.swift`: Update `refresh(for:)` to fetch the matching `SleepEpisodeRecord` alongside `DailyEvaluationRecord` so RHR, HRV, sleep efficiency, and temperature deviation display real synced values instead of `0 bpm` / `0 ms` / `0%`.
  - `Sources/OpenRingStorage/SyncCoordinator.swift`, `Sources/OpenRingApp/OpenRingApp.swift`, `Sources/OpenRingUI/Views/MainTabView.swift`: Expose a sync-completion `AsyncStream` / notification from `SyncCoordinator` and pass it into `MainTabView` so Readiness, Sleep, and Recovery tabs automatically refresh after sync completes.
  - `Sources/OpenRingUI/ViewModels/SleepViewModel.swift`: Plot decoded hardware sleep stages (`0x4B`/`0x4E`/`0x5A`) stored during sync, invoking `SignalProcessor.classifySleepStageHeuristic` only as a fallback for unstageable gaps.
- **Exit Criteria:** Syncing `OuraRingMock` or a physical ring produces current-date rows in SQLite with accurate timestamps, preserves distinct daily AI records, auto-refreshes the UI, renders real non-zero vitals on the Readiness tab, and renders hardware sleep stages on the Sleep tab.

### T4: Honest Simulated Edge AI & Safe Service Lifecycle
**Objective:** Make the Recovery Coach tab completely honest about running a simulated backend while fixing actor deadlocks, date mismatches, and foreground lifecycle bugs.

- **Explicitly Label Simulated Backend in App & UI:**
  - `Sources/OpenRingApp/OpenRingApp.swift`: Instantiate `MockInferenceBackend` explicitly for `v0.1-testable` (instead of eagerly `try? loadModel` on the 4-string `LlamaCppBackend` stub with a nonexistent `.gguf` file).
  - `Sources/OpenRingUI/Views/RecoveryCoachView.swift` & `Sources/OpenRingUI/Views/SettingsView.swift`: Read `modelTag` / backend status from `LLMInferenceService` instead of hardcoding `"Llama-3.2-3B INT4"` and `"Apple Metal GPU"`. Display a clear `"Simulated AI (Mock Backend — On-Device llama.cpp Deferred)"` badge and update `SettingsView`'s network badge copy to accurately reflect static code posture (no runtime socket verifier or `.entitlements` sandbox yet).
- **Fix `LLMInferenceService` & Lifecycle Bugs:**
  - `Sources/OpenRingAI/Service/LLMInferenceService.swift`:
    - Fix permanent `isBusy` deadlock when `backend.generate` throws (reset `isBusy = false` in `defer` / `catch` paths in both `synthesizeDailyRecovery` and `streamCustomPrompt`).
    - Fix `synthesizeDailyRecovery(for: date)` to fetch the `SleepEpisodeRecord` matching `date` rather than global `fetchLatestSleepEpisode()`.
    - Persist `saveDailyEvaluation` (updating `generatedAt` to `Date()`) and clear `isBusy` **before** calling `continuation.finish()` to eliminate stream/DB race conditions.
    - Add the Jetsam foreground gate (`guard isForeground else { throw InferenceError.backgroundExecutionBlocked }`) to `loadModel(at:)`.
    - Emit `[LLMInferenceService]` entries into the local diagnostic log.
  - `Sources/OpenRingApp/OpenRingApp.swift`: Observe `@Environment(\.scenePhase)` and forward foreground/background transitions to `inferenceService.setForeground(_:)` (and unload model on memory warning).
  - `Sources/OpenRingAI/Prompt/PromptBuilder.swift`: Guard `episode == nil` gracefully (avoid printing `0h 0m` / `Deficit (-420m)` when no sleep episode exists) and include Sleep Efficiency in the prompt table.
- **Exit Criteria:** Recovery tab streams simulated text cleanly, persists to the matching date before stream termination, recovers cleanly if an error is thrown, respects `scenePhase`, and accurately labels the active mock backend everywhere in the UI.

### T5: Hardware & Mock Triage Checklist ("See What's Not Working")
**Objective:** Execute a repeatable diagnostic runbook to verify every link in the chain and log exact firmware findings for subsequent phases.

#### (a) macOS Automated & Virtual Ring (`swift test` + `MockRunner`)
1. Run `swift test` under Swift 6 strict concurrency and confirm all SwiftPM targets (`OpenRingCoreTests`, `OpenRingStorageTests`, `OpenRingMockTests`, `OpenRingAITests`, `OpenRingUITests`) compile and pass with 0 failures.
2. Start `MockRunner` on macOS, note the logged mock AES-128 key (`0102030405060708090a0b0c0d0e0f10`), and confirm BLE GATT `98ed0001` advertising.
3. Connect from the OpenRing app on iPhone (or macOS test client):
   - Verify **Pre-Paired Hex Key Import** → Auth `0x00` → Clock Sync `0x12` → MTU-chunked `0x10` History Sync → Battery `0x0C` → Disconnect.
   - Verify **Factory-Reset `0x24` Provisioning** → Relaunch app → Verify Keychain persistence and automatic re-auth.
4. Verify Readiness tab shows non-zero RHR, HRV, sleep efficiency, and temperature delta with today's date (not 1970/1975); Sleep tab renders hardware hypnogram stages; Recovery tab streams clearly labeled simulated text and persists without overwriting adjacent days; Settings CSV/JSON export succeeds.

#### (b) iPhone + Physical Oura Ring Gen 3 Triage
1. Build and install via `OpenRing.xcodeproj` onto physical iPhone (no `.gguf` file required).
2. **BLE Discovery & Pairing:** Tap Scan → confirm physical ring appears with name and RSSI → connect → test either pre-paired 16-byte hex key import or factory-reset `0x24` provisioning → confirm Keychain survival across force-quit and relaunch.
3. **Sync & Pagination Audit:** Trigger `0x10` history sync → verify whether the ring paginates across multiple `0x10` requests, measure total events received, check for any BLE MTU truncation or stalled frames in `[BLEEngine]` logs.
4. **Raw Packet Tag Inventory (Critical Discovery):** Open **Settings → Local Diagnostic Logs / Raw Event Inspector** and record:
   - All observed event tags and counts in `raw_ingestion_log`.
   - Every tag falling through to `.raw` — specifically checking for IBI (`0x44`, `0x60`), SpO2 (`0x6F`, `0x70`), sleep summaries (`0x49`, `0x4C`, `0x4F`, `0x58`), and any unknown Gen 3 firmware tags.
   - Actual byte layout of motion tags (`0x47`, `0x6B`, `0x72`) and multi-tag temperature/sleep packets (`0x46/0x69/0x75`, `0x4B/0x4E/0x5A`).
5. **Timestamp & Vitals Sanity Check:** Compare anchored `0x42` timestamps against actual sleep bedtime/wake time; confirm Readiness vitals, Sleep hypnogram stages, and Battery (`0x0C` / `0x180F`) match physical ring reality.
6. **Triage Output:** Document all firmware discrepancies, unparsed `.raw` tags, and BLE/sync edge cases to scope decoder work in Phase 8.

---

## Phase 1: Specifications & Protocol Clarifications (COMPLETED)

> [!NOTE]
> Protocol and architectural decisions in Phase 1 are settled (see `Decisions Log.md` `DEC-001`–`DEC-018`). However, `OpenRing App Engineering Docs.md` still contains superseded draft sections (legacy GATT UUIDs `9E5D0E00`/`9E5D0E10`, Opcodes `0x0C/0x0D/0x0E`, SOF `0xAA` + CRC-16 framing, and `GRDB.swift` references) that have not yet been reconciled against `DEC-009`, `DEC-010`, and `DEC-015`.

Based on reverse-engineering analysis of physical Oura Ring (Gen 3 Horizon & Ring 5) communications in `Th0rgal/open_oura`:

### 1. BLE Protocol & Cryptographic Handshake
* **GATT Service:** `98ed0001-a541-11e4-b6a0-0002a5d5c51b`
* **Characteristics:**
  * Write: `98ed0002-a541-11e4-b6a0-0002a5d5c51b`
  * Notify: `98ed0003-a541-11e4-b6a0-0002a5d5c51b`
* **Cryptographic Handshake:**
  * Request Nonce: Central writes `[0x2f, 0x01, 0x2b]` to `98ed0002`.
  * Ring responds on `98ed0003` with a 15-byte challenge nonce.
  * Algorithm: **AES-128 / ECB mode with PKCS#7 padding** under a shared 16-byte key.
  * Auth Response: Central writes `[0x2f, 0x11, 0x2d, <16-byte ciphertext>]`.
  * Ring returns Status `0x00` (Success).
* **Key Provisioning:**
  * For a factory-reset ring: Central generates a random 16-byte key, writes `Packet(0x24, key)`, and saves it locally in Keychain.
  * For pre-paired rings: User inputs their 16-byte hex key (persisted in Keychain).
* **Time Sync:** Packet `0x12` with 8-byte LE Unix timestamp and timezone offset.

### 2. Sensor Payload Binary Formats & Event Tag Mapping
* **Packet Framing:** `[Tag: 1 byte, Declared Length: 1 byte, Payload: Length bytes]`.
* **History Events:** Tags $\ge 0x41$. Each history event begins with a 4-byte LE decisecond timestamp followed by the event body.
  * **Tag `0x5D` (`hrv_event`):** Consecutive pairs of `(avg HR bpm: u8, avg RMSSD ms: u8)` per 5-minute interval.
  * **Tags `0x46`, `0x69`, `0x75` (`temp_event`, `temp_period`, `sleep_temp`):** Series of `i16` LE centi-°C ($\text{temp} = \text{val} / 100.0\,^\circ\text{C}$).
  * **Tags `0x44`, `0x60`, `0x80` (`ibi_event`, `ibi_and_amplitude`, `green_ibi_quality`):** Inter-beat interval (ms) streams with validity/quality bits.
  * **Tags `0x47`, `0x6B`, `0x72` (`motion_event`, `motion_period`, `sleep_acm_period`):** Accelerometer 3-axis vectors and MAD motion intensity.
  * **Tags `0x6F`, `0x70` (`spo2_event`):** SpO2 optical percentages.

### 3. Sleep Stage Staging (Hardware Hypnogram)
* The Oura Ring Gen 3 firmware **computes sleep stages directly on-device**:
  * Tags **`0x4B`**, **`0x4E`**, and **`0x5A`** stream 2-bit hypnogram stage codes: `DEEP`, `LIGHT`, `REM`, `AWAKE` (4 samples packed per byte).
  * Tags **`0x49`**, **`0x4C`**, **`0x4F`**, **`0x58`** emit sleep summaries (bedtime, stage durations, lowest HR).
  * An open heuristic fallback (`DEC-011`) is used for gaps in firmware reports.

### 4. Hardware & Testing Strategy
* **Physical Hardware:** Physical Oura Ring Gen 3 and iPhone (Apple Silicon) for end-to-end device testing.
* **Mock Peripheral:** Virtual BLE mock peripheral (`OuraRingMock` / `MockRunner`) for rapid macOS and automated testing without physical ring wear.

---

## Phased Implementation Roadmap (Audited Status)

```
+------------------------------------------------------------------------------------+
| Phase 1: Discovery, Specifications & Protocol Clarification         [COMPLETED]    |
+------------------------------------------------------------------------------------+
                                         │
                                         ▼
+------------------------------------------------------------------------------------+
| Immediate Track (T1–T5): Path to Testable State (v0.1-testable)     [ACTIVE NOW]   |
|   Green Builds -> Real BLE & Diagnostics -> Sync/UI Fixes -> Honest Mock AI -> QA  |
+------------------------------------------------------------------------------------+
                                         │
                                         ▼
+------------------------------------------------------------------------------------+
| Phase 2: Scaffolding, Core Architecture & BLE Mock Environment      [PARTIAL]      |
+------------------------------------------------------------------------------------+
                                         │
                                         ▼
+------------------------------------------------------------------------------------+
| Phase 3: CoreBluetooth Engine & Frame Reassembly Actor              [PARTIAL]      |
+------------------------------------------------------------------------------------+
                                         │
                                         ▼
+------------------------------------------------------------------------------------+
| Phase 4: Local Storage Engine (Native SQLite3 WAL) & SyncPipeline   [PARTIAL]      |
+------------------------------------------------------------------------------------+
                                         │
                                         ▼
+------------------------------------------------------------------------------------+
| Phase 5: Deterministic DSP & Biometric Evaluation Pipelines         [PARTIAL]      |
+------------------------------------------------------------------------------------+
                                         │
                                         ▼
+------------------------------------------------------------------------------------+
| Phase 6: Edge AI Engine Integration                                 [STUBBED /     |
|   6A: Protocol, PromptBuilder, MockBackend, Service Scaffold        PARTIAL]       |
|   6B: Real llama.cpp + Metal GPU + GGUF Runtime                     [DEFERRED]     |
+------------------------------------------------------------------------------------+
                                         │
                                         ▼
+------------------------------------------------------------------------------------+
| Phase 7: Native SwiftUI Views & Interactive 60 FPS Charts           [PARTIAL]      |
+------------------------------------------------------------------------------------+
                                         │
                                         ▼
+------------------------------------------------------------------------------------+
| Phase 8: Background Restoration, Missing Decoders, Encryption &     [NOT STARTED / |
|          App Store / FDA SaMD Hardening                             DEFERRED]      |
+------------------------------------------------------------------------------------+
```

### Phase 2: Project Scaffolding, Core Architecture & BLE Mock Environment (PARTIAL)
- **Implemented:**
  - Created modular SwiftPM workspace (`OpenRingCore`, `OpenRingStorage`, `OpenRingMock`, `OpenRingAI`, `OpenRingUI`, `OpenRingApp`, `MockRunner`) with zero external dependencies.
  - Built `PacketReassemblyEngine`, `SignalProcessor`, `OuraRingMock` (GATT `98ed0001` advertiser + AES-128-ECB challenge/response), and `MockRunner/main.swift`.
- **Audited Gaps (Tracked in T1 & T2):**
  - `Sources/OpenRingCore/Protocol/GATTConstants.swift` fails `-swift-version 6` with 9 non-`Sendable` `CBUUID` concurrency errors.
  - `Package.swift` references nonexistent `Tests/OpenRingUITests`, omits `"OpenRingCore"` dependency on `MockRunner` and `OpenRingMockTests`, and omits `exclude: ["Info.plist"]` on `OpenRingApp`.
  - `OpenRing.xcodeproj` sets `SWIFT_VERSION = 5.0`, mixes `INFOPLIST_KEY_*` (with typo `GENERATE_INFOPLIST_KEY_CFBundleDisplayName`) + `INFOPLIST_FILE`, has an empty `<TestAction>`, and unconditionally bundles a missing gitignored `.gguf` file.
  - `OuraRingMock` dumps ~1,938 bytes in a single `updateValue` call (overflowing BLE MTU without chunking/`peripheralManagerIsReady`), does not gate `0x10` on auth, and ignores `0x12`/`0x0C`/`0x08`/`0x24`. `MockDataGenerator` creates an empty-body `0x42` time-sync packet (`unixSeconds: 0`) and packs 1 sleep stage per byte instead of 4.
  - SwiftPM test targets currently contain only 22 `@Test` cases total; the 56 tests previously cited live solely in standalone `Tests/TestRunner/main.swift` (using `assert()`).

### Phase 3: CoreBluetooth Engine & Frame Reassembly Actor (PARTIAL)
- **Implemented:**
  - `BLEEngine` actor with `AsyncStream` outputs (`states`, `events`, `discoveredRings`), GATT `98ed0001`/`0002`/`0003` discovery, AES-128-ECB-PKCS#7 handshake (`0x2F/0x2B` → `0x2C` → `0x2D` → `0x2E`), request builders (`0x08`, `0x0C`, `0x10`, `0x12`, `0x22`, `0x24`, `0x2F`), and `PacketReassemblyEngine` feeding `RingEvent` decoding (`0x41`, `0x42`, `0x5D`, `0x46/0x69/0x75`, `0x4B/0x4E/0x5A`, `0x80`, plus `.raw` fallback).
- **Audited Gaps (Tracked in T1, T2 & Phase 8):**
  - **Unwired in App:** `BLEEngine.start()` is never called anywhere in `OpenRingApp` or `OpenRingUI`, so `CBCentralManager` is never created and scanning fails immediately.
  - **Concurrency & State Races:** `BLECentralBridge.discoveredPeripherals` has a data race under `@unchecked Sendable` (mutated on BLE queue, read on actor); characteristic discovery order race hangs in `.authenticating` if `notifyUUID` activates before `writeCharacteristic`; `unowned let engine` risks deinit trap; `.unsupported` state is never emitted.
  - **Missing Keychain & Provisioning:** Zero `SecItem*` Keychain APIs exist; `authKey` is an immutable `private let`; `Packet 0x24` (`setAuthKey`) is never called.
  - **Missing Responses & Sync Pagination:** `processPacket` silently drops `0x0C` battery and `0x08` firmware responses; GATT `0x180F`/`0x180A` are never discovered; `synchronizeClock()` hardcodes UTC `0`; `requestHistorySync()` is single-shot (`maxEvents: 16`) with no pagination loop; no MTU negotiation or bond-eviction error recovery.
  - **Broken Background Restoration:** `willRestoreState` only caches peripherals without notifying `BLEEngine`, reconnecting, or syncing (deferred to Phase 8).
  - **Framing & Test Gaps:** `Packet.encode()` silently truncates payloads $> 255$ bytes and `Packet.parse(from:)` uses `data.count` instead of `data.endIndex` (breaking non-zero-based slices). `Tests/OpenRingCoreTests/BLEEngineTests.swift` is not wired to Swift Testing or XCTest (0 tests discovered by `swift test`).

### Phase 4: Local Storage Engine (Native SQLite3 WAL Mode) & SyncCoordinator (PARTIAL)
- **Implemented:**
  - Real native `libsqlite3` Swift 6 `actor` (`DatabaseService`) supporting `:memory:` and disk WAL persistence (`PRAGMA journal_mode = WAL`, `synchronous = NORMAL`, `foreign_keys = ON`, `busy_timeout = 5000`), `v1_initial_schema` across all 5 tables (`raw_ingestion_log`, `biometric_samples`, `temperature_telemetry`, `sleep_episodes`, `daily_evaluations`), prepared statements, and `INSERT OR REPLACE` idempotency.
  - `SyncCoordinator` bridges `BLEEngine.events` into `DatabaseService`, losslessly archiving every packet to `raw_ingestion_log` and storing `.hrv`, `.temperature`, and `.sleepPhases`.
  - In-memory 30-day query benchmark (8,640 samples) measured `< 1 ms` (~0.77–0.82 ms in `TestRunner/main.swift`).
- **Audited Gaps (Tracked in T3 & Phase 8):**
  - **Critical Timestamp Corruption:** `SyncCoordinator` computes `Int64(event.timestampDeciseconds) * 100` while ignoring `0x42` `.timeSync` — mapping real ring uptime deciseconds to **1970** and mock data to **June 1975**.
  - **Fragile Sleep-Phase Hack & Unbatched Sync:** `SyncCoordinator` strips mock zero-padding by zeroing `baseDeep` on packet 0 and reading only `stages[0]` on subsequent packets (breaking 4-stage-per-byte hardware packets), and triggers full DB read/write + `DailyEvaluationEngine` evaluation on **every** `.sleepPhases` packet (84 cycles/night instead of transactional batching).
  - **Silent SQL Errors & Serialized Reads:** `execute(sql:db:)`, `runMigrations()`, `countRows()`, and `sqlite3_step` loops silently ignore SQLite error codes; single actor/handle serializes reads behind writes; `fetchDatabaseStats` omits `-wal`/`-shm` file sizes.
  - **No UI Reactive Publishing:** `SyncCoordinator` has no sync-completion stream and is never passed to `MainTabView`.
  - **Deferred Items (Phase 8):** No encryption at rest (SQLCipher / `NSFileProtectionComplete`), no raw compression/downsampling, and no pointer-safe ACK protocol.

### Phase 5: Deterministic DSP & Biometric Evaluation Pipelines (PARTIAL)
- **Implemented:**
  - `SignalProcessor` implements 14-day EMA (`alpha = 2/15`), Readiness Score (0.35 RHR / 0.35 HRV / 0.15 Temp / 0.15 Sleep Eff), Sleep Score (`DEC-016`: 35 duration / 30 efficiency / 20 deep / 15 REM), `computeRmssd` (using `vDSP_meanvD` for mean), and `classifySleepStageHeuristic`.
  - `DailyEvaluationEngine` correlates nocturnal samples/temperature with sleep episodes, updates RHR/HRV 14-day EMA baselines, and persists `DailyEvaluationRecord`.
- **Audited Gaps (Tracked in T3 & Phase 8):**
  - **Prior-Day AI Overwrite Bug:** `DailyEvaluationEngine` copies `priorEvaluation?.aiSynthesisMarkdown` and `aiModelTag` (fetched for `before: evalDate`) onto **today's** `DailyEvaluationRecord`, duplicating yesterday's coaching text and overwriting today's synthesis on re-evaluation.
  - **Hardcoded Thermal Baseline:** Uses a hardcoded `33.0°C` offset instead of a 14-day rolling thermal EMA (`DailyEvaluationRecord` has no `temperatureBaseline` column).
  - **Wake-Up Attribution:** `calculateWakeDate` unconditionally uses `endTimeMs` without a 04:00–14:00 check or daytime nap guard, allowing naps to overwrite the day's primary record.
  - **Unwired / Buggy DSP Paths:** `SignalProcessor.computeRmssd` has **zero production callers** in `Sources/` (IBI events are not piped into DSP) and its step-1 filter removes outlier beats before step-2 differencing (causing diffs across non-adjacent beats). `classifySleepStageHeuristic` omits `DEC-011`'s nocturnal rMSSD dip and temperature drop signals, and motion tags `0x47`/`0x6B`/`0x72` decode raw bytes `0...255` instead of 3-axis/MAD vectors.

### Phase 6: Edge AI Engine Integration (STUBBED / PARTIAL)
- **Phase 6A — Protocol, Prompting & Mock Scaffold (Implemented, with Bugs Tracked in T4):**
  - `InferenceBackend` protocol & `InferenceError`, hermetic `MockInferenceBackend` token streamer, `PromptBuilder` (Llama-3.2 instruct special tokens + exact non-diagnostic 3-paragraph `<140`-word system prompt per `DEC-005`), and `LLMInferenceService` actor with generation foreground gate and SQLite persistence.
  - Download helper script [`scripts/download_model.sh`](scripts/download_model.sh) exists (needs `curl -f` error handling and SHA-256 checksum verification before Phase 6B).
  - **Audited Bugs (Tracked in T4):** `LLMInferenceService` lacks a foreground gate on `loadModel(at:)`, permanently deadlocks `isBusy = true` if `backend.generate` throws, queries global `fetchLatestSleepEpisode()` instead of matching `evaluationDate`, calls `continuation.finish()` before DB commit / `setBusy(false)`, and is never wired to `@Environment(\.scenePhase)` or memory warnings. `PromptBuilder` compares sleep/temp/scores against hardcoded static targets (not 14-day baselines), omits Sleep Efficiency, and renders `0h 0m` when `episode == nil`. `Tests/OpenRingAITests` has only 1 trivial test.
- **Phase 6B — Real `llama.cpp` + Metal GPU Runtime (STUBBED — DEFERRED POST-TESTABLE):**
  - **Zero `llama.cpp`, GGUF parsing, Metal GPU, or CoreML integration exists anywhere in the repo.** `LlamaCppBackend` imports only `Foundation`; `loadModel(at:)` only checks `fileExists` and `size >= 500 MB`; `generate()` ignores the prompt and yields 4 hardcoded strings (18 words, 1 paragraph).
  - Secondary fallback (`Gemma-2-2B-Instruct`) and peak RAM memory-pressure benchmarks (`<= 1.5 GB`) are not implemented.
  - Real `llama.cpp` XCFramework/SPM integration, Metal acceleration, model checksum validation, and Jetsam RAM profiling will resume in **Phase 6B** after T1–T5 validate hardware telemetry end-to-end.

### Phase 7: Native SwiftUI Views & Interactive 60 FPS Charts (PARTIAL)
- **Implemented:**
  - Modular `OpenRingUI` library and `OpenRingApp` entry point with 4-tab `MainTabView` (`ReadinessDashboardView`, `SleepArchitectureView`, `RecoveryCoachView`, `SettingsView`), adaptive Light/Dark `Theme`, `ScoreGaugeView`, `MetricDeltaCard`, `TypewriterTextCard` (with FDA SaMD disclaimer), and `HypnogramChartView` (SwiftUI `Charts` with drag-scrubbing).
  - Real SQLite reads in `SleepViewModel`, `CoachViewModel`, and `SettingsViewModel` (database stats + `ShareLink` export of `biometric_samples` CSV and `daily_evaluations` JSON).
  - iOS `Info.plist` Bluetooth usage descriptions and `bluetooth-central` background mode.
- **Audited Gaps (Tracked in T2, T3 & T4):**
  - **BLE & Vitals Unwired:** ViewModels never subscribe to `BLEEngine.states`/`discoveredRings`; `SettingsView` has no discovered ring picker, RSSI/name display, connect button, sync trigger, battery read trigger, disconnect button, or factory pairing reset; key import/generation only mutates in-memory UI strings. `DashboardViewModel.refresh()` never fetches `SleepEpisodeRecord`, rendering `0 bpm` / `0 ms` / `0%`.
  - **Hardcoded Inaccurate Labels:** `RecoveryCoachView` and `SettingsView` hardcode `"Llama-3.2-3B INT4"` and `"Apple Metal GPU"` regardless of backend; `SettingsViewModel` hardcodes `zeroNetworkVerified = true` with no `.entitlements` file or socket enforcement.
  - **Missing Diagnostic & Chart Features:** No local offline diagnostic log viewer (`SettingsView`); `SleepViewModel` always runs the heuristic classifier instead of plotting hardware sleep stages (`0x4B/0x4E/0x5A`); `HypnogramChartView` lacks pan/pinch-to-zoom; data export omits `temperature_telemetry`, `sleep_episodes`, and `raw_ingestion_log` (and caps evaluations at 1,000 rows).

### Phase 8: Background Restoration, Missing Decoders, Security & Audit (NOT STARTED / DEFERRED)
Deferred until after `v0.1-testable` (T1–T5) hardware triage completes:
- **Firmware Binary Decoders Informed by T5 Captures:**
  - Implement IBI decoders (`0x44`, `0x60`) and wire `SignalProcessor.computeRmssd` (fixing its outlier-adjacent diff bug) into `SyncCoordinator`.
  - Implement SpO2 (`0x6F`, `0x70`), sleep summary (`0x49`, `0x4C`, `0x4F`, `0x58`), and true 3-axis/MAD motion (`0x47`, `0x6B`, `0x72`) decoders based on real Gen 3 captures from T5.
  - Add any newly discovered Gen 3 firmware tags captured in `raw_ingestion_log`.
- **Background Execution & Reliability:**
  - Complete `CBCentralManager` `willRestoreState` reconnection/re-auth/sync within iOS's 30-second background execution window.
  - Implement Pointer-Safe ACK protocol (advancing ring flash pointer only after verified SQLite WAL commit).
  - Verify background memory stays $\le 30\text{–}60\text{ MB}$ without Jetsam `SIGKILL`.
- **Security, Privacy & Compliance Hardening:**
  - Encryption at rest (`NSFileProtectionComplete` and/or SQLCipher) and optional raw BLOB compaction/downsampling.
  - Real network sandboxing audit (`.entitlements`, zero outbound socket verification on iOS/macOS).
  - App Store Guideline 1.4.1 & FDA SaMD non-diagnostic compliance audit across all UI copy, prompts, and Phase 6B real LLM outputs.

---

## Verification Plan

### Immediate Testable Milestone Checks (`v0.1-testable` / T1–T5)
- **Swift 6 & SwiftPM Build/Test Gate (T1):** `swift build` and `swift test` pass with 0 errors under Swift 6 strict concurrency; `OpenRing.xcodeproj` builds and deploys cleanly to iPhone without a bundled `.gguf` file; `BLEEngineTests` and all module suites run via Swift Testing (`@Test`).
- **Virtual Ring End-to-End Flow (T2–T5a):** `MockRunner` ↔ app completes Scan → Select Ring → Connect → AES-128-ECB Auth (both hex key import and `0x24` provisioning) → MTU-chunked `0x10` Sync → Battery (`0x0C`) → Disconnect, with Keychain persistence across app relaunch.
- **Data Integrity & UI Binding Checks (T3–T4):**
  - Anchored `0x42` timestamps map to current dates (no 1970/1975 dates).
  - 4-stage-per-byte hardware sleep packets decode and render on `HypnogramChartView` without dropping `.deep` epochs.
  - `DailyEvaluationEngine` never copies yesterday's AI synthesis onto today; `DashboardViewModel` renders non-zero RHR, HRV, sleep efficiency, and temperature delta after sync auto-refresh.
  - `LLMInferenceService` labels the simulated backend honestly, blocks background `loadModel` and `generate`, commits DB rows before stream completion, and resets `isBusy` on error.
- **Physical Oura Ring Gen 3 Triage (T5b):** Capture live `[BLEEngine]` / `[SyncCoordinator]` logs and `raw_ingestion_log` tag inventory on iPhone with a physical ring, verifying auth, `0x10` pagination, timestamp alignment, battery readout, and enumerating all unrecognized `.raw` tags for Phase 8.

### Deferred Full-Implementation Benchmarks (Phase 6B & Phase 8)
- **Database Scale Benchmark (Disk WAL):** Ingest 100,000 synthetic biometric samples into on-disk SQLite WAL (verifying `PRAGMA journal_mode == "wal"`) and assert 30-day range query latency $< 10\text{ ms}$.
- **Protocol Framing & Resync Suite:** Verify `Packet.encode` length guards, slice-safe `Packet.parse`, and recovery under fragmented/corrupted/dropped BLE notifications.
- **DSP Reference Validation:** Validate fixed `computeRmssd` outlier rejection against reference IBI datasets, 14-day EMA convergence (including thermal baseline), and Readiness/Sleep Score bounds ($[0, 100]$).
- **On-Device LLM Memory & Latency (Phase 6B):** Measure active physical RAM and token throughput during real `llama.cpp` + Metal GPU inference with `Llama-3.2-3B-Instruct-Q4_K_M.gguf` (reconciling documented `<= 1.5 GB` vs `~1.85 GB` RAM envelopes on iPhone 16 / Apple Silicon).
- **Background Sync & Jetsam Resilience (Phase 8):** Trigger background suspension and BLE state restoration via Xcode debug gauges, verifying pointer-safe ACK and zero Jetsam `SIGKILL` ($\le 30\text{–}60\text{ MB}$ background footprint).
