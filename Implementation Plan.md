# Phased Implementation Plan: OpenRing Native iOS Client

OpenRing is an offline, zero-telemetry, local-first mobile client for Oura Ring hardware (primarily Gen 3) built natively in Swift 6 and SwiftUI. It is designed to communicate directly with the ring over Bluetooth Low Energy (BLE), persist telemetry to a local SQLite database via native `libsqlite3` in WAL mode (zero external dependencies, per `DEC-015`), process biometric time series with deterministic DSP pipelines (rMSSD, RHR, nocturnal temperature, sleep stages), and generate offline athletic/wellness recovery summaries on-device.

> **Current Codebase Reality (`v0.3` / `0.3.0` — Current Release; `v0.3.1` Overnight Gen 3 Capture Next):** Building on `v0.1-testable` (`c3b9226`) and `v0.2-testable` (`e3f3a7a`, live physical Gen 3 daytime triage on `oura_A038F8A7331B`, fw `2.10.4` / api `1.18.0` / boot `1.0.1` / bt `5.0.12`), **[`v0.3`](RELEASE_v0.3.md) (`0.3.0`)** ships **Phase A (`v0.2.1`, `dc50f8a`)** (strict FIFO BLE notification pump + GATT error forwarding, `0x41` slice safety + odd-byte pair decoding, `computeRmssd` outlier-adjacent diff fix, 3-hour nap guard + EMA baseline protection, Swift `6.1.2` strict-concurrency fix, Markdown rendering in `TypewriterTextCard`) and **Phase B (`v0.3`)** (`v3_storage_hardening` raw dedupe/pruning + composite index, monotonic `sequenceId`, multi-night accumulator seeding, `recomputeEvaluations(from:)` EMA cascade, `DaytimeBiometricsSummary`, historical date steppers + 7d/14d/30d `TrendChartsView`, Live Daytime Vitals, 1-tap Sync bar, floating 5-minute `RectangleMark` hypnogram bands, VoiceOver accessibility, graceful SQLite init recovery, decluttered Settings + `AdvancedSettingsView` + `Preferences` `°F`/`°C` + `About OpenRing` version/release tag + `PairingOnboardingSheet`, file-based `.csv`/`.json` exports, `AuthKeyStoring`/`InMemoryAuthKeyStore`, deterministic `MockDataGenerator`, [`ROADMAP.md`](ROADMAP.md), and GitHub Actions CI in [`.github/workflows/ci.yml`](.github/workflows/ci.yml)). The repository compiles cleanly with **0 errors / 0 warnings on both Apple CLT Swift `6.1.2` (Xcode 16) and Xcode 27.3 / Swift `6.4.4`** and passes **113 Swift Testing tests across 5 SwiftPM test targets (9 suites: `50/10/27/10/16`)** plus **58 standalone `TestRunner` tests** (throwing `expect()`/`fail()` + `InMemoryAuthKeyStore`; `0.72 ms` 30-day query; `plutil` & `xmllint` OK). Milestone ladder: `v0.3` (Current) → **`v0.3.1`** (Overnight Gen 3 decoders) → **`v0.4`** (Phase 6B `llama.cpp` + Metal GPU + opt-in GGUF downloader) → **`v1.0`** (Production Sideload Release) → **`v2.0`** (Future).

---

## Current Milestone Status & Immediate Objective

> [!IMPORTANT]
> **Current Release: [`v0.3`](RELEASE_v0.3.md) (`0.3.0`) — Next Up: `v0.3.1` Overnight Gen 3 Decoders**
> `v0.1-testable` (`c3b9226`), `v0.2-testable` (`e3f3a7a`), and **`v0.3`** (Phase A + Phase B) are complete and verified. The immediate next step (**`v0.3.1`** / remaining T5) is executing overnight sleep capture on physical Oura Ring Gen 3 using [`TEST_VALIDATION_GUIDE.md`](TEST_VALIDATION_GUIDE.md) and [`TESTING_WITH_RING.md`](TESTING_WITH_RING.md) to verify nocturnal `0x5D` HRV, `0x4B`/`0x4E`/`0x5A` hardware hypnograms, and ground-truth layouts for `0x44`/`0x60`, `0x49`/`0x4C`/`0x4F`/`0x58`, `0x6F`/`0x70`, and `0x47`/`0x6B`/`0x72` before proceeding to **`v0.4`** (Phase 6B) and **`v1.0`** (Phase 8).

Key scoping decisions governing this testable milestone and the path to `v1.0`/`v2.0` (recorded in [`Decisions Log.md`](Decisions%20Log.md), including `DEC-006` amended, `DEC-019`, `DEC-020`, and `DEC-021`):

1. **Primary Testing Targets:** Physical Oura Ring Gen 3 paired with an iPhone (Xcode build + real BLE scan/connect/sync/diagnostic logging) **and** macOS Swift 6 test suite + `MockRunner` virtual peripheral testing.
2. **Edge AI Scope (Deferred Real Runtime):** Use the deterministic simulated AI backend (`MockInferenceBackend`, model tag `simulated-mock-v0.1`) **explicitly labeled as `"Simulated AI (Mock Backend — On-Device llama.cpp Deferred)"` in the UI**, and unblock Xcode builds by removing the mandatory `.gguf` bundle resource. Real `llama.cpp` + Metal GPU integration (`~2.02 GB` `Llama-3.2-3B-Instruct-Q4_K_M.gguf`) is explicitly deferred to **Post-Testable Phase 6B**.
3. **Auth Key Flows:** Support **both** pre-paired 16-byte hex key import **and** factory-reset `Packet 0x24` key provisioning, persisted across app launches in iOS/macOS Keychain (`KeychainAuthKeyStore` via `SecItem*`).
4. **Honest Status Tracking:** All phase and track statuses below reflect verified codebase reality (`COMPLETED`, `READY FOR EXECUTION / NEXT UP`, `STUBBED / DEFERRED`, or `NOT STARTED / DEFERRED`).

---

## Immediate Track: Path to Testable State (`v0.1-testable` → `v0.2-testable`)

T1 through T4 (`v0.1-testable`, tag `c3b9226`) are **COMPLETED**; **T5** is **IN PROGRESS** (daytime physical Gen 3 triage complete in **`v0.2-testable`**; overnight sleep verification pending).

```
[T1: Green Builds & Honest Tests]                         ──► [COMPLETED]
               │
               ▼
[T2: End-to-End BLE, Dual Key Flows & Diagnostics]        ──► [COMPLETED]
               │
               ▼
[T3: Fix Data-Corrupting Sync, Eval & UI Bindings]        ──► [COMPLETED]
               │
               ▼
[T4: Honest Simulated AI & Safe Service Lifecycle]        ──► [COMPLETED (v0.1-testable)]
               │
               ▼
[T5: Hardware & Mock Triage ("See What's Not Working")]   ──► [IN PROGRESS (v0.2-testable: Daytime Gen 3 Done; Overnight Sleep Pending)]
               │
               ▼
   ┌───────────┴───────────┐
   ▼                       ▼
[Phase 6B: Real llama.cpp] [Phase 8: Hardening, Decoders & Audit]
       [DEFERRED]                      [DEFERRED]
```

### T1: Green Builds & Honest Automated Tests (COMPLETED)
**Objective:** Make SwiftPM (`swift build` / `swift test` under Swift 6 strict concurrency) and `OpenRing.xcodeproj` build cleanly out of the box, with real automated test discovery.

- **Resolved Swift 6 Concurrency Errors in `OpenRingCore`:**
  - `Sources/OpenRingCore/Protocol/GATTConstants.swift`: Added `@preconcurrency import CoreBluetooth` and `nonisolated(unsafe)` on all 9 `CBUUID` static constants.
- **Resolved `Package.swift` Manifest Defects:**
  - Created `Tests/OpenRingUITests/OpenRingUITests.swift` (7 Swift Testing `@Test` cases).
  - Added `"OpenRingCore"` to target dependencies for `MockRunner`, `OpenRingMockTests`, `OpenRingStorageTests`, and `OpenRingAITests`.
  - Added `exclude: ["Info.plist"]` to the `OpenRingApp` executable target.
- **Unblocked `OpenRing.xcodeproj`:**
  - `OpenRing.xcodeproj/project.pbxproj`: Removed the mandatory Copy Bundle Resources entry for the missing, gitignored `Models/Llama-3.2-3B-Instruct-Q4_K_M.gguf` so Xcode builds immediately without a `~2.02 GB` model download.
  - Updated `SWIFT_VERSION` from `5.0` to `6.0` (with `SWIFT_STRICT_CONCURRENCY = complete`) across `Debug` and `Release`.
  - Removed the `GENERATE_INFOPLIST_KEY_CFBundleDisplayName` typo and conflicting `INFOPLIST_KEY_*` settings; set `GENERATE_INFOPLIST_FILE = NO` with `INFOPLIST_FILE = Sources/OpenRingApp/Info.plist`.
  - `OpenRing.xcodeproj/xcshareddata/xcschemes/OpenRing.xcscheme`: Populated `<TestAction><Testables>` with all 5 local SwiftPM test targets (`OpenRingCoreTests`, `OpenRingStorageTests`, `OpenRingMockTests`, `OpenRingAITests`, `OpenRingUITests`).
- **Reconciled Automated Test Suites & Build Docs:**
  - Wired `Tests/OpenRingCoreTests/BLEEngineTests.swift` to Swift Testing (`@Suite`, 14 `@Test` functions) and expanded `OpenRingMockTests` (8 `@Test`), `OpenRingStorageTests` (12 `@Test`), `OpenRingAITests` (10 `@Test`), and `OpenRingUITests` (7 `@Test`).
  - Aligned standalone `Tests/TestRunner/main.swift` (58 tests) and `README.md` manual `swiftc` commands with `-swift-version 6` and `-emit-module`.
- **Verified Metrics (`v0.1-testable` baseline → `v0.3` current):** **0 errors / 0 warnings** across all 5 libraries, executables, and test targets on **both Apple CLT Swift `6.1.2` (Xcode 16) and Xcode 27.3 / Swift `6.4.4`** (`-swift-version 6`); **113 Swift Testing tests in 9 suites** (`50/10/27/10/16`, expanded from `66` at `v0.1-testable` and `88` at `v0.2-testable`, 0 failed) + **58 standalone `TestRunner` tests** (throwing `expect()`/`fail()` + `InMemoryAuthKeyStore`, 0 failed, `0.72 ms` 30-day query); GitHub Actions CI ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)) added; `plutil -lint OpenRing.xcodeproj/project.pbxproj` **OK**; `xmllint --noout OpenRing.xcodeproj/xcshareddata/xcschemes/OpenRing.xcscheme` **OK**; `Package.swift` typecheck **OK**.

### T2: End-to-End BLE Wiring, Dual Key Flows & Diagnostic Observability (COMPLETED)
**Objective:** Make real BLE discovery, pairing/provisioning, syncing, battery reads, and raw-packet diagnostics actually work on both a physical Oura Ring and `OuraRingMock`.

- **Started & Stabilized `BLEEngine`:**
  - `Sources/OpenRingApp/OpenRingApp.swift`: Calls `await bleEngine.start()` on startup (`.task`) so `CBCentralManager` initializes and iOS requests Bluetooth permission.
  - `Sources/OpenRingCore/Engine/BLEEngine.swift`: Protected `BLECentralBridge.discoveredPeripherals` with `NSLock`, replaced `unowned let engine` with `weak var engine`, mapped `.unsupported` in `handleCentralStateChange`, fixed the characteristic discovery order race (`isWriteReady && isNotifyReady && isNotifyEnabled && !didStartAuthForConnection`), passed device local timezone offset (`timezoneHalfHours`) in `synchronizeClock()`, and added a 15-second scan timeout returning `.scanning -> .disconnected`.
- **Dual Auth Key Flow + Keychain Persistence:**
  - Created `Sources/OpenRingCore/Crypto/KeychainAuthKeyStore.swift` implementing `SecItem*` Keychain persistence (`kSecClassGenericPassword`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) with `loadKey()`, `saveKey(_:)`, `deleteKey()`, and `loadOrCreateKey()`.
  - Updated `BLEEngine` with mutable actor auth key state (`currentAuthKey()`, `updateAuthKey(_:)`) and `provisionAuthKey(_:)` sending `Packet 0x24` (`setAuthKey`).
  - Wired `OpenRingApp`, `SettingsViewModel`, and `SettingsView` to load the persisted Keychain key at launch and support both **Import 16-Byte Hex Key** and **Factory-Reset Provisioning (`0x24`)**.
- **Wired Full BLE Actions & Response Parsing in UI:**
  - `MainTabView` fans out single-consumer `BLEEngine` `states`, `telemetry`, and `discoveredRings` streams to `DashboardViewModel` and `SettingsViewModel`.
  - `SettingsView` exposes interactive controls for **Scan for Oura Ring / Stop Scanning**, **Discovered Ring Picker (Name + RSSI + Connect)**, **Sync History (0x10)**, **Read Battery (0x0C) & Firmware (0x08)**, and **Disconnect Ring**.
  - `BLEEngine` parses `0x0C`→`0x0D` battery, `0x08`→`0x09` firmware (18-byte Gen 3 payload), `0x24`→`0x25` provisioning ACK (auto-retriggering `0x2F/0x2B` auth), `0x12`→`0x13` time-sync uptime ACK, and standard GATT Battery (`0x180F`/`0x2A19`) & Device Info (`0x180A`/`0x2A26`) fallbacks into `RingTelemetry`, and implements `0x10`→`0x11` `bytesLeft`-driven incremental `requestHistorySync()` draining (`maxEventsPerPage: 64`, `maxPages: 512`, upgraded from `16`/`32` in `v0.2-testable`).
- **In-App Local Diagnostic Log & Raw-Event Inspector:**
  - Created `Sources/OpenRingCore/Diagnostics/DiagnosticLogger.swift` (bounded ring-buffered Swift 6 actor logger covering `BLEEngine`, `SyncCoordinator`, `DatabaseService`, `LLMInferenceService`, and `OpenRingApp`).
  - Wired **"View Local Diagnostic Logs & Raw Packets"** in `SettingsView` with subsystem filtering, Copy/Share/Clear, and a **Raw Event Tag Inspector** (`fetchRawTagSummaries()`, `fetchRecentRawEvents()`) highlighting `"Recognized"` vs `"Unrecognized (.raw)"` tags and hex previews.
- **Upgraded `OuraRingMock` & `MockDataGenerator` for Realistic BLE Testing:**
  - `Sources/OpenRingMock/OuraRingMock.swift`: Added MTU-safe FIFO notification chunking (`chunkData(_:mtu:)`) with `peripheralManagerIsReady(toUpdateSubscribers:)` backpressure draining, gated `0x10` on `isAuthenticated`, implemented `0x12`, `0x0C` (`87%`), `0x08` (`3.0.1`), and `0x24` provisioning, and made concurrency Swift 6 clean.
  - `Sources/MockRunner/main.swift`: Prints active mock AES-128 key (`0102030405060708090a0b0c0d0e0f10`), GATT UUIDs, supported opcodes, and unbuffered live connection logs.
  - `Sources/OpenRingMock/MockDataGenerator.swift`: Emits valid 8-byte `0x42` time-sync packets (today-anchored `00:00–07:00` local window, non-zero `unixSeconds`) and packs 4 sleep stages per byte (`21 × 4 = 84` realistic epochs across 4 sleep cycles = **190 total events**).

### T3: Fix Data-Corrupting Sync, Evaluation & UI Binding Bugs (COMPLETED)
**Objective:** Ensure synced ring telemetry is stored with accurate timestamps, evaluated without corrupting records, and rendered accurately across Readiness and Sleep views.

- **Fixed Decisecond-to-Unix Timestamp Mapping:**
  - Added `RingEvent.anchoredTimestampMs(anchorRingDeciseconds:anchorUnixSeconds:)` and updated `SyncCoordinator` to pre-scan batches for Tag `0x42` (`.timeSync`) anchors, falling back cleanly to host wall-clock anchoring when `0x42` is absent (eliminating 1970/1975 timestamps) and logging anchor drift to `DiagnosticLogger`.
- **Fixed Sleep-Phase Consolidation, Batching & SQLite Error Handling:**
  - Replaced the fragile `baseDeep`/`stages[0]` workaround in `SyncCoordinator` with an epoch-indexed `SleepSessionAccumulator` consuming all 4 stages/byte, persisting `SleepEpisodeRecord.sleepStages` via the new `v2_testable_columns` SQLite migration (`sleepStagesEncoded`), committing each batch in a single atomic `saveSyncBatch` transaction, and evaluating each sleep session once per batch/debounced stream flush.
  - Propagated and logged SQLite errors across `DatabaseService` (`execute`, `runMigrations`, `countRows`, `sqlite3_step` loops) and added transactional savepoint helpers (`beginTransaction`/`commitTransaction`/`rollbackTransaction`/`performTransaction`).
- **Fixed `DailyEvaluationEngine` Bugs:**
  - Fixed AI synthesis isolation: queries `existingToday` separately from `priorEvaluation`, preserving only `existingToday?.aiSynthesisMarkdown` and `aiModelTag` (never copying yesterday's coaching onto today).
  - Replaced the hardcoded `33.0°C` temperature offset with a rolling 14-day EMA `temperatureBaseline` persisted on `DailyEvaluationRecord` (added by `v2_testable_columns` migration; falls back to `33.0°C` only when no raw temperature telemetry exists).
  - Added a daytime nap guard (`minimumPrimarySleepSeconds = 10_800`) preventing shorter naps from overwriting a date's primary sleep evaluation, and added date-matched `DatabaseService.fetchSleepEpisode(forDate:timeZone:)`.
- **Fixed Dashboard Vitals, Auto-Refresh & Hardware Hypnogram Rendering:**
  - `DashboardViewModel.refresh(for:)` loads the date-matched `SleepEpisodeRecord` alongside `DailyEvaluationRecord` so RHR, HRV, sleep efficiency, and temperature deviation display synced values.
  - `SyncCoordinator` exposes `syncCompletions: AsyncStream<SyncCompletionEvent>` wired through `OpenRingApp` into `MainTabView` to auto-refresh all 4 tabs after sync completes.
  - `SleepViewModel` and `SleepArchitectureView` plot persisted hardware sleep stages (`0x4B`/`0x4E`/`0x5A`) directly with a visible `"Hardware Hypnogram (Ring Firmware 0x4B/0x4E/0x5A)"` indicator, falling back to `SignalProcessor.classifySleepStageHeuristic` only when hardware stages are absent.

### T4: Honest Simulated Edge AI & Safe Service Lifecycle (COMPLETED)
**Objective:** Make the Recovery Coach tab completely honest about running a simulated backend while fixing actor deadlocks, date mismatches, and foreground lifecycle bugs.

- **Explicitly Labeled Simulated Backend in App & UI:**
  - `Sources/OpenRingApp/OpenRingApp.swift`: Instantiates `MockInferenceBackend(isLoadedInitially: true)` explicitly (`modelTag = "simulated-mock-v0.1"`, `isSimulated = true`). `LlamaCppBackend` also reports `isSimulated = true` and `"LlamaCppBackend Stub (llama.cpp Runtime Pending Phase 6B)"`.
  - `RecoveryCoachView`, `TypewriterTextCard`, and `SettingsView`: Query `LLMInferenceService.backendStatus()` dynamically, display the prominent `"Simulated AI (Mock Backend — On-Device llama.cpp Deferred)"` banner/metadata, and remove all hardcoded `"Llama-3.2-3B INT4"` / `"Apple Metal GPU"` labels (`0` occurrences across `Sources/`).
  - `SettingsView` / `SettingsViewModel`: Updated offline posture copy to `"Offline-First Architecture (No Network APIs in Code; Sandbox Audit Pending Phase 8)"` (`zeroNetworkVerified = false`).
- **Fixed `LLMInferenceService` & Lifecycle Bugs:**
  - Added the Jetsam foreground gate (`guard isForeground else { throw InferenceError.backgroundExecutionBlocked }`) to `loadModel(at:)`.
  - Fixed permanent `isBusy` deadlock when `backend.generate` throws or cancels via generation-scoped `beginGeneration()` / `finishGeneration(_:)` + `do/catch` and `onTermination` cleanup.
  - Switched `synthesizeDailyRecovery(for:)` to date-matched `fetchSleepEpisode(forDate:)`, persisted `saveDailyEvaluation` (preserving `temperatureBaseline` and refreshing `generatedAt`) and cleared `isBusy` **before** calling `continuation.finish()`, and logged `[LLMInferenceService]` events to `DiagnosticLogger`.
  - Wired `@Environment(\.scenePhase)` in `OpenRingApp` to `inferenceService.setForeground(_:)` and observed `UIApplication.didReceiveMemoryWarningNotification` to call `inferenceService.unloadModel()`.
  - Updated `PromptBuilder` to render `"N/A (No sleep episode synced)"` / `"Unavailable"` when `episode == nil` and added the `Sleep Efficiency` row to the prompt table.

### T5: Hardware & Mock Triage Checklist ("See What's Not Working") [IN PROGRESS — Physical Gen 3 Daytime Triage Complete; Overnight Sleep Verification Pending]
**Objective:** Execute the repeatable validation and hardware triage runbook to verify every link in the chain and capture real Oura Ring Gen 3 firmware telemetry to scope Phase 8 decoders.

> [!TIP]
> **Full Execution Suite:** Follow the structured step-by-step test cases (`macOS` automated/mock + `iPhone` physical ring triage + diagnostic capture templates) in [**`TEST_VALIDATION_GUIDE.md`**](TEST_VALIDATION_GUIDE.md) alongside the physical ring setup walkthrough in [**`TESTING_WITH_RING.md`**](TESTING_WITH_RING.md).

#### Completed in `v0.2-testable` (Physical Gen 3 Daytime Triage — `oura_A038F8A7331B`, fw `2.10.4` / api `1.18.0` / boot `1.0.1` / bt `5.0.12`, `DEC-020`)
- [x] **Odd Gen 3 Response Tags & Write Spacing:** Decoded `0x0C→0x0D` (battery + charging), `0x08→0x09` (18B `[api(3), fw(3), boot(3), bt(3), mac(6)]`), `0x10→0x11` (`bytesLeft`), `0x12→0x13` (ring uptime + reboot cursor reset), and `0x24→0x25` (auto-reauth `0x2F/0x2B`); added `< 0x41` catch-all logging, `didWriteValueFor:error:`, and 150ms write spacing (`2a53061`).
- [x] **Fast Incremental Pagination & Micro-Batched Streaming:** Upgraded `0x10`/`0x11` sync to `64` events/page × `512` pages driven by `bytesLeft`, duplicate in-flight guard, persistent per-page `UserDefaults` cursor + **`Full Re-Sync from Start (0x10)`**, live `HistorySyncStatus` progress UI, and 64-event micro-batched SQLite WAL streaming (`05e121d`, `33c7477`).
- [x] **Clean Idle Disconnect & Foreground Auto-Reconnect:** Mapped expected idle disconnects (`CBError.connectionTimeout`/`.peripheralDisconnected`) cleanly to `.disconnected` and added persisted ring UUID + foreground `reconnectLastRing()` via `retrievePeripherals(withIdentifiers:)` (`33c7477`).
- [x] **Daytime `0x80` IBI Ingestion, Temperature Stats & `.raw` Labels:** Wired `0x80` (`green_ibi_quality`) into `biometric_samples` (`300...2000 ms`, adjacent-pair rMSSD), exposed `DatabaseStats.temperatureCount` (**`Temperature Samples Stored`**), and labeled observed Gen 3 `.raw` tags `0x43`, `0x45`, `0x5B`, `0x61` (`05e121d`).
- [x] **Automated Gate, `v0.3` (`0.3.0`) Core Hardening/UX/CI:** Expanded SwiftPM suite to **113 Swift Testing tests (9 suites: `50/10/27/10/16`)** + **58 `TestRunner` tests** (0 errors/0 warnings on **both** Swift `6.1.2` and Swift `6.4.4`); added strict FIFO BLE framing, `v3_storage_hardening`, `TrendChartsView`, Live Daytime Vitals, decluttered Settings → `AdvancedSettingsView`, `PairingOnboardingSheet`, `OpenRingVersion` (`0.3.0`/`v0.3`), `AuthKeyStoring`/`InMemoryAuthKeyStore`, and [`.github/workflows/ci.yml`](.github/workflows/ci.yml) (see [`RELEASE_v0.3.md`](RELEASE_v0.3.md) & [`ROADMAP.md`](ROADMAP.md)).

#### (a) macOS Automated & Virtual Ring (`Swift Testing` + `TestRunner` + `MockRunner`)
1. Verify all 5 SwiftPM test targets (**113 Swift Testing tests in 9 suites**: `50/10/27/10/16`) and standalone `Tests/TestRunner/main.swift` (**58 tests**) compile and pass under `-swift-version 6` (both Apple CLT Swift `6.1.2` / Xcode 16 and Xcode 27.3 / Swift `6.4.4`) with 0 errors and 0 warnings.
2. Start `openring-mock` (`Sources/MockRunner/main.swift`) on macOS, note the logged mock AES-128 key (`0102030405060708090a0b0c0d0e0f10`), and confirm BLE GATT `98ed0001` advertising.
3. Connect from OpenRing on iPhone:
   - Verify **Pre-Paired Hex Key Import** → Auth `0x00` → Clock Sync `0x12`→`0x13` → MTU-chunked `0x10`→`0x11` History Sync (190 events) → Battery `0x0C`→`0x0D` & Firmware `0x08`→`0x09` → Disconnect.
   - Verify **Factory-Reset `0x24`→`0x25` Provisioning** (with automatic re-auth) → Force-quit & relaunch app → Verify Keychain persistence and automatic foreground reconnect (`reconnectLastRing()`).
4. Verify Readiness tab shows non-zero RHR, HRV, sleep efficiency, and temperature delta with today's date (never 1970/1975); Sleep tab renders `"Hardware Hypnogram (Ring Firmware 0x4B/0x4E/0x5A)"`; Recovery tab displays `"Simulated AI (Mock Backend — On-Device llama.cpp Deferred)"` and persists cleanly per date; Settings displays **`Temperature Samples Stored`** and CSV/JSON export succeeds.

#### (b) iPhone + Physical Oura Ring Gen 3 Overnight Triage (Next Up — `v0.3.1`)
1. Build and install `v0.3` (`0.3.0`) via `OpenRing.xcodeproj` onto physical iPhone (no `.gguf` download required).
2. **BLE Discovery, Pairing & Auto-Reconnect (Daytime Verified; Re-verify Overnight):** Confirm automatic foreground `reconnectLastRing()` after overnight idle disconnect and Keychain survival across relaunch.
3. **Incremental Overnight Sync & Pagination Audit:** Wear physical Gen 3 overnight, then tap **"Sync History (0x10)"** → verify incremental cursor resume from `lastSyncedRingTimestamp + 1`, `0x11` `bytesLeft` draining across pages, and check `[BLEEngine]` / `[SyncCoordinator]` logs for any MTU truncation or stalled frames.
4. **Raw Packet Tag Inventory (Overnight Discovery):** Open **Settings → "View Local Diagnostic Logs & Raw Packets" → Raw Event Tag Inspector** and record:
   - All observed overnight event tags and counts in `raw_ingestion_log` (including already-labeled `.raw` tags `0x43`, `0x45`, `0x5B`, `0x61`).
   - Every tag flagged `"Unrecognized (.raw)"` — specifically checking for IBI (`0x44`, `0x60`), SpO2 (`0x6F`, `0x70`), sleep summaries (`0x49`, `0x4C`, `0x4F`, `0x58`), and any unknown Gen 3 firmware tags.
   - Actual byte layout of motion tags (`0x47`, `0x6B`, `0x72`) and multi-tag temperature/sleep packets (`0x46/0x69/0x75`, `0x4B/0x4E/0x5A`, `0x5D`).
5. **Timestamp & Overnight Vitals Sanity Check:** Compare anchored `0x42` timestamps against actual bedtime/wake time; confirm Readiness vitals, Sleep hypnogram stages, and Battery (`0x0C`→`0x0D` / GATT `0x180F`) match physical ring reality.
6. **Triage Output:** Log all overnight firmware discrepancies, unparsed `.raw` tags, and BLE/sync edge cases using the capture template in [`TEST_VALIDATION_GUIDE.md`](TEST_VALIDATION_GUIDE.md) to finalize Phase 8 decoder work.

---

## Phase 1: Specifications & Protocol Clarifications (COMPLETED)

> [!NOTE]
> Protocol and architectural decisions are recorded in [`Decisions Log.md`](Decisions%20Log.md) (`DEC-001`–`DEC-021`) and reconciled in [`OpenRing App Engineering Docs.md`](OpenRing%20App%20Engineering%20Docs.md).

Based on reverse-engineering analysis of physical Oura Ring (Gen 3 Horizon & Heritage) communications in `Th0rgal/open_oura`:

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
  * For a factory-reset ring: Central generates a random 16-byte key, writes `Packet(0x24, key)`, and saves it locally in Keychain (`KeychainAuthKeyStore`).
  * For pre-paired rings: User inputs their 16-byte hex key (persisted in Keychain).
* **Time Sync:** Packet `0x12` with 8-byte LE Unix timestamp and local timezone offset (`timezoneHalfHours`).

### 2. Sensor Payload Binary Formats & Event Tag Mapping
* **Packet Framing:** `[Tag: 1 byte, Declared Length: 1 byte, Payload: Length bytes]`.
* **History Events:** Tags $\ge 0x41$. Each history event begins with a 4-byte LE decisecond timestamp followed by the event body.
  * **Tag `0x42` (`time_sync`):** 4-byte LE ring deciseconds + 4-byte LE Unix seconds used to anchor ring uptime to wall-clock time.
  * **Tag `0x5D` (`hrv_event`):** Consecutive pairs of `(avg HR bpm: u8, avg RMSSD ms: u8)` per 5-minute interval.
  * **Tags `0x46`, `0x69`, `0x75` (`temp_event`, `temp_period`, `sleep_temp`):** Series of `i16` LE centi-°C ($\text{temp} = \text{val} / 100.0\,^\circ\text{C}$).
  * **Tags `0x44`, `0x60`, `0x80` (`ibi_event`, `ibi_and_amplitude`, `green_ibi_quality`):** Inter-beat interval (ms) streams with validity/quality bits (`0x80` decoded; `0x44`/`0x60` captured as `.raw` pending Phase 8).
  * **Tags `0x47`, `0x6B`, `0x72` (`motion_event`, `motion_period`, `sleep_acm_period`):** Accelerometer 3-axis vectors and MAD motion intensity (refined in Phase 8 after T5 captures).
  * **Tags `0x6F`, `0x70` (`spo2_event`):** SpO2 optical percentages (captured as `.raw` pending Phase 8).

### 3. Sleep Stage Staging (Hardware Hypnogram)
* The Oura Ring Gen 3 firmware **computes sleep stages directly on-device**:
  * Tags **`0x4B`**, **`0x4E`**, and **`0x5A`** stream 2-bit hypnogram stage codes: `DEEP`, `LIGHT`, `REM`, `AWAKE` (4 samples packed per byte).
  * Tags **`0x49`**, **`0x4C`**, **`0x4F`**, **`0x58`** emit sleep summaries (bedtime, stage durations, lowest HR — captured as `.raw` pending Phase 8).
  * An open heuristic fallback (`DEC-011`) is used when firmware stage epochs are absent.

### 4. Hardware & Testing Strategy
* **Physical Hardware:** Physical Oura Ring Gen 3 and iPhone (Apple Silicon) for end-to-end device testing (`T5b`).
* **Mock Peripheral:** Virtual BLE mock peripheral (`OuraRingMock` / `MockRunner`) for rapid macOS and automated testing without physical ring wear (`T5a`).

---

## Phased Implementation Roadmap (Post `v0.2-testable` Status)

```
+------------------------------------------------------------------------------------+
| Phase 1: Discovery, Specifications & Protocol Clarification         [COMPLETED]    |
+------------------------------------------------------------------------------------+
                                         │
                                         ▼
+------------------------------------------------------------------------------------+
| Immediate Track (T1–T5): Path to Testable State (v0.1-testable -> v0.2-testable)   |
|   T1–T4: Builds, BLE/Keychain/Diagnostics, Sync/UI, Honest Mock AI  [COMPLETED]    |
|   T5:    Hardware & Mock Triage (Daytime Gen 3 Done; Sleep Next)    [IN PROGRESS]  |
+------------------------------------------------------------------------------------+
                                         │
                                         ▼
+------------------------------------------------------------------------------------+
| Phase 2: Scaffolding, Core Architecture & BLE Mock Environment      [COMPLETED]    |
+------------------------------------------------------------------------------------+
                                         │
                                         ▼
+------------------------------------------------------------------------------------+
| Phase 3: CoreBluetooth Central Engine & Frame Reassembly Actor      [COMPLETED     |
|          (v0.2-testable Gen 3 Odd Tags, Incremental Sync & Recon.)   FOR v0.2]     |
+------------------------------------------------------------------------------------+
                                         │
                                         ▼
+------------------------------------------------------------------------------------+
| Phase 4: Local Storage Engine (Native SQLite3 WAL) & SyncPipeline   [COMPLETED     |
|          (v0.2-testable Micro-Batching, 0x80 IBI & Temp Stats)       FOR v0.2]     |
+------------------------------------------------------------------------------------+
                                         │
                                         ▼
+------------------------------------------------------------------------------------+
| Phase 5: Deterministic DSP & Biometric Evaluation Pipelines         [COMPLETED     |
|          (v0.2-testable Scoring, EMA & 0x80 IBI; 0x44/0x60 in Ph.8)  FOR v0.2]     |
+------------------------------------------------------------------------------------+
                                         │
                                         ▼
+------------------------------------------------------------------------------------+
| Phase 6: Edge AI Engine Integration                                                |
|   6A: Protocol, PromptBuilder, MockBackend, Service & Lifecycle     [COMPLETED]    |
|   6B: Real llama.cpp + Metal GPU + GGUF Runtime (~2.02 GB)          [DEFERRED]     |
+------------------------------------------------------------------------------------+
                                         │
                                         ▼
+------------------------------------------------------------------------------------+
| Phase 7: Native SwiftUI Views, Diagnostics & 60 FPS Charts          [COMPLETED     |
|          (v0.2-testable 4-Tab App, Sync Progress & Temp Stats)       FOR v0.2]     |
+------------------------------------------------------------------------------------+
                                         │
                                         ▼
+------------------------------------------------------------------------------------+
| Phase 8: Background Restoration, Missing Decoders, Encryption &     [NOT STARTED / |
|          App Store / FDA SaMD Hardening                             DEFERRED]      |
+------------------------------------------------------------------------------------+
```

### Phase 2: Project Scaffolding, Core Architecture & BLE Mock Environment (COMPLETED)
- **Implemented & Resolved in T1–T2 & `v0.2-testable`:**
  - Modular Swift 6 SwiftPM workspace (`OpenRingCore`, `OpenRingStorage`, `OpenRingMock`, `OpenRingAI`, `OpenRingUI`, `OpenRingApp`, `MockRunner`) with zero external dependencies and `-swift-version 6` clean builds (0 errors, 0 warnings).
  - `GATTConstants.swift` fixed for Swift 6 strict concurrency; `Package.swift` target dependencies, `exclude: ["Info.plist"]`, and `Tests/OpenRingUITests` aligned; `.gitignore` hardened for local Swift/Xcode/installer artifacts (`90d5376`).
  - `OpenRing.xcodeproj` updated to `SWIFT_VERSION = 6.0`, authoritative `Info.plist`, populated 5-target `<TestAction>`, and unblocked from missing `.gguf` bundling (`plutil` & `xmllint` OK).
  - `OuraRingMock` upgraded with MTU-safe FIFO notification chunking + `peripheralManagerIsReady(toUpdateSubscribers:)`, authenticated `0x10` gating, real Gen 3 odd response opcodes (`0x0D`/`0x09` 18B/`0x11` `bytesLeft`/`0x13`/`0x25`), and Swift 6 concurrency safety; `MockDataGenerator` emits today-anchored 8-byte `0x42` time-sync packets and 4-stage-per-byte `0x4B` sleep packets (190 events total).
  - Automated suites expanded to **113 Swift Testing `@Test` cases across 5 SwiftPM test targets (9 suites: `50/10/27/10/16`)** plus **58 standalone `TestRunner` tests** (with throwing `expect()`/`fail()` and `InMemoryAuthKeyStore`), enforced by [`.github/workflows/ci.yml`](.github/workflows/ci.yml).

### Phase 3: CoreBluetooth Engine & Frame Reassembly Actor (COMPLETED FOR `v0.3` / Phase B)
- **Implemented & Resolved in T1–T2, `v0.2-testable` (`DEC-020`) & Phase A (`dc50f8a`):**
  - `BLEEngine` actor initialized on app startup (`await bleEngine.start()`), strict FIFO `AsyncStream` notification pump + awaited `reassemblyEngine.reset()`, GATT error forwarding in `didDiscoverServices`/`didDiscoverCharacteristicsFor`/`didUpdateNotificationStateFor`, `NSLock`-guarded `discoveredPeripherals`, `weak var engine` bridge safety, `.unsupported` state handling, characteristic discovery race fix, 15-second scan timeout, local-timezone `synchronizeClock()`, `< 0x41` catch-all + `didWriteValueFor:error:` logging, and `[BLEEngine]` diagnostic logging.
  - `AuthKeyStoring` protocol conformed by `KeychainAuthKeyStore` (`SecItem*`) and `InMemoryAuthKeyStore` (for test isolation), mutable `BLEEngine` key updates (`updateAuthKey`), and `Packet 0x24`→`0x25` factory provisioning (`provisionAuthKey`) with automatic `0x2F/0x2B` re-authentication on `status=0x00`.
  - Real Gen 3 odd response tag parsing (`0x0C`→`0x0D` battery + charging byte, `0x08`→`0x09` 18-byte `[api, fw, boot, bt, mac]` firmware offset, `0x12`→`0x13` uptime ACK with ring-reboot cursor reset, `0x10`→`0x11` `bytesLeft` summary) plus standard GATT `0x180F`/`0x2A19` and `0x180A`/`0x2A26` fallbacks exposed via `RingTelemetry`, with 150ms spacing between back-to-back GATT writes.
  - Fast incremental `0x10`/`0x11` `requestHistorySync()` draining (`maxEventsPerPage: 64`, `maxPages: 512`, duplicate in-flight guard, persistent per-page `UserDefaults` cursor, `HistorySyncStatus` / `syncStatuses` stream), plus clean idle disconnect handling (`CBError.connectionTimeout`/`.peripheralDisconnected` → `.disconnected`) and persisted ring UUID + foreground `reconnectLastRing()`.
  - `RingEvent` hardened for `0x41` slice safety and odd-byte `0x46`/`0x5D`/`0x80` pair decoding; `OpenRingCoreTests` expanded to **50** Swift Testing `@Test` cases across 5 suites.
- **Deferred to Phase 8:**
  - Full `CBCentralManager` `willRestoreState` background reconnection/re-auth/sync within iOS's 30-second background execution window.
  - Bond-eviction recovery and `Packet.encode`/`parse` edge hardening beyond `v0.2-testable`. *(Per `DEC-021`, `v1.0` keeps `v0.2`'s non-destructive client-side incremental cursor and intentionally does **not** mutate/wipe ring flash pointers.)*

### Phase 4: Local Storage Engine (Native SQLite3 WAL Mode) & SyncCoordinator (COMPLETED FOR `v0.3` / Phase B)
- **Implemented & Resolved in T2–T3, `v0.2-testable` (`DEC-020`) & Phase B:**
  - Native `libsqlite3` Swift 6 `DatabaseService` actor in WAL mode (`v1_initial_schema` + `v2_testable_columns` + **`v3_storage_hardening`** adding `ringTimestampDecisec` partial-unique dedupe on `raw_ingestion_log`, composite `idx_raw_tag_id`, dropping redundant PK indexes, adding `rawPacketCount`, `pruneRawPackets(olderThanDays:)`, `checkpointWAL()`, `fetchDailyEvaluations(from:to:)`, `fetchAllTemperatureRecords()`, `fetchAllSleepEpisodes()`, and `fetchDaytimeBiometricsSummary(forDate:)`).
  - Measured 30-day range query benchmark (8,640 samples, now also verified in SwiftPM `OpenRingStorageTests` — **27** tests): **`0.72 ms`** (target `< 10 ms`).
  - `SyncCoordinator` restores monotonic `sequenceId` from `fetchMaxRawSequenceId()`, seeds multi-night `SleepSessionAccumulator`s across `[minSleepTs - 30m, maxSleepTs + 30m]`, anchors `0x42` decisecond timestamps (with host wall-clock fallback), ingests live daytime `0x80` (`green_ibi_quality`) packets into `biometric_samples`, unpacks all 4 stages/byte, buffers live streams into 64-event atomic `saveSyncBatch` micro-batches (`streamBatchSize = 64`), and publishes `syncCompletions` to auto-refresh UI tabs.
- **Deferred to Phase 8:**
  - Native Apple encryption at rest (`SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` + `FileProtectionType.completeUnlessOpen`, per `DEC-021`) and dedicated reader pool optimization.

### Phase 5: Deterministic DSP & Biometric Evaluation Pipelines (COMPLETED FOR `v0.3` / Phase B)
- **Implemented & Resolved in T3, `v0.2-testable`, Phase A (`dc50f8a`) & Phase B:**
  - `SignalProcessor` (14-day EMA `alpha = 2/15`, Readiness Score, `DEC-016` Sleep Score, fixed outlier-adjacent `vDSP` `computeRmssd`, heuristic sleep stage fallback) plus live daytime `0x80` IBI mean HR + outlier-safe adjacent-pair rMSSD ingestion in `SyncCoordinator`.
  - `DailyEvaluationEngine` enforces the 3-hour `minimumPrimarySleepSeconds` nap guard, preserves `priorEvaluation` baselines when biometrics are absent, supports chronological `recomputeEvaluations(from:)` EMA cascades (preserving per-day `aiSynthesisMarkdown`/`aiModelTag`), isolates today's AI synthesis from prior days, and tracks rolling 14-day `temperatureBaseline` EMA persisted in SQLite.
- **Deferred to `v0.3.1` (Gated on Overnight Gen 3 Capture):**
  - Implementing nocturnal IBI (`0x44`, `0x60`), SpO2 (`0x6F`, `0x70`), sleep summary (`0x49`, `0x4C`, `0x4F`, `0x58`), and 3-axis/MAD motion (`0x47`, `0x6B`, `0x72`) decoders once overnight physical Gen 3 captures provide ground-truth hex payloads, plus integrating nocturnal rMSSD/temperature cues into the heuristic fallback (`DEC-011`).

### Phase 6: Edge AI Engine Integration (6A COMPLETED / 6B DEFERRED)
- **Phase 6A — Protocol, Prompting, Honest Mock Backend & Safe Lifecycle (COMPLETED in T4):**
  - `InferenceBackend` protocol (`isSimulated`, `backendDisplayName`), `MockInferenceBackend` (`simulated-mock-v0.1`, explicitly labeled simulated), `PromptBuilder` (non-diagnostic 3-paragraph `<140`-word Llama-3.2 instruct prompt, Sleep Efficiency row, safe `episode == nil` handling), and `LLMInferenceService` actor (foreground Jetsam gate on both `loadModel` and generation, throw/cancel-safe `isBusy` recovery, date-matched sleep episode lookup, pre-`finish()` SQLite commit, and `[LLMInferenceService]` diagnostic logs).
  - `OpenRingApp` wires `@Environment(\.scenePhase)` to `setForeground(_:)` and memory warnings to `unloadModel()`.
  - `Tests/OpenRingAITests/OpenRingAITests.swift` expanded to 10 Swift Testing `@Test` cases.
- **Phase 6B — Real `llama.cpp` + Metal GPU Runtime & Opt-In Model Downloader (STUBBED / DEFERRED POST-TESTABLE, `DEC-006` Amended, `DEC-021`):**
  - `LlamaCppBackend` remains a scaffold stub (`isSimulated = true`) with zero `llama.cpp`, GGUF parsing, or Metal GPU integration today.
  - Implement an **explicit, user-triggered in-app `.gguf` downloader** (isolated `URLSession` download with pinned SHA-256 verification into `Application Support/openring/models/` with `isExcludedFromBackup = true`; zero analytics, zero cloud sync, zero biometric egress per amended `DEC-006`), replacing `.ipa` model bundling.
  - Detect device RAM (`ProcessInfo.processInfo.physicalMemory`) and recommend between two tiers:
    - **Standard (`~2.02 GB`):** `Llama-3.2-3B-Instruct-Q4_K_M.gguf` for **8 GB+ iPhones** (with `com.apple.developer.kernel.increased-memory-limit` entitlement).
    - **Compact (`~0.80 GB`):** `Llama-3.2-1B-Instruct-Q4_K_M.gguf` for **4–6 GB iPhones**.
  - [`scripts/download_model.sh`](scripts/download_model.sh) remains an optional developer helper (add `curl -f` and SHA-256 verification during Phase 6B).
  - Real `llama.cpp` XCFramework/SPM integration, Metal GPU inference, mid-stream background abort/unload, and physical-device peak RAM profiling (`~1.85–2.2 GB` on 3B; compact envelope on 1B) resume after T5 overnight hardware triage completes.

### Phase 7: Native SwiftUI Views & Interactive 60 FPS Charts (COMPLETED FOR `v0.3` / Phase B)
- **Implemented & Resolved in T2–T4, `v0.2-testable`, Phase A (`dc50f8a`) & Phase B:**
  - Modular `OpenRingUI` + `OpenRingApp` 4-tab shell (`ReadinessDashboardView`, `SleepArchitectureView`, `RecoveryCoachView`, `SettingsView`, `AdvancedSettingsView`, `PairingOnboardingSheet`) with adaptive Light/Dark `Theme`, `ScoreGaugeView`, `MetricDeltaCard`, floating 5-minute `RectangleMark` `HypnogramChartView`, 7d/14d/30d `TrendChartsView`, and Markdown-rendering `TypewriterTextCard`.
  - Live BLE stream fan-out in `MainTabView` (including `BLEEngine.syncStatuses` to both Readiness & Settings, 1-tap Sync bar, empty-state "Go to Settings" deep links, and first-run `PairingOnboardingSheet`), historical date steppers across Readiness/Sleep/Recovery, **Live Daytime Vitals** card (Latest HR, Avg HR + range, Skin Temp — daytime HRV intentionally excluded), VoiceOver accessibility, and graceful SQLite init recovery view in `OpenRingApp`.
  - Decluttered **Tab 4: Settings** (`DEC-021`): primary Settings surfaces **My Oura Ring** (pairing/scan/connect/sync/battery/onboarding), **Edge AI Engine**, **Preferences** (default US `°F` / `°C` `TemperatureUnit`), **About OpenRing** (App Version `0.3.0`, clickable Release Tag `v0.3`, `AMathur20` + GitHub link + full v0.3–v2.0 Roadmap), and **Advanced Options** (`AdvancedSettingsView`) housing AES-128 keys/`0x24`, file-based `.csv`/`.json` Data Export (Biometrics, Temperature, Sleep Episodes, Daily Evaluations), Full Re-Sync (`0x10`), Local Diagnostics & Raw Tag Inspector, and SQLite WAL stats + Raw Packet pruning (`> 30 Days`).
  - `Tests/OpenRingUITests/OpenRingUITests.swift` expanded to **16** Swift Testing `@Test` cases using `InMemoryAuthKeyStore` (including `testOpenRingVersionMetadata`).
- **Remaining `v1.0` Packaging Polish (`DEC-021`):**
  - Add `Assets.xcassets` + 1024×1024 `AppIcon`, Phase 6B Local AI Model Manager UI, and optional hypnogram pinch-to-zoom/pan.

### Phase 8: Background Restoration, Missing Decoders, Security & `v1.0` Sideload Release (NOT STARTED / DEFERRED, `DEC-021`)
Deferred until after T5 overnight hardware triage completes:
- **Firmware Binary Decoders Informed by T5 Captures:**
  - Implement IBI decoders (`0x44`, `0x60`) and wire `SignalProcessor.computeRmssd` (fixing its outlier-adjacent diff bug) into `SyncCoordinator`.
  - Implement SpO2 (`0x6F`, `0x70`), sleep summary (`0x49`, `0x4C`, `0x4F`, `0x58`), and true 3-axis/MAD motion (`0x47`, `0x6B`, `0x72`) decoders based on real Gen 3 captures from T5.
  - Add any newly discovered Gen 3 firmware tags captured in `raw_ingestion_log`.
- **Background Execution & Non-Destructive Sync Reliability:**
  - Complete `CBCentralManager` `willRestoreState` reconnection/re-auth/sync within iOS's 30-second background execution window.
  - Retain `v0.2`'s **non-destructive client-side incremental cursor** (`UserDefaults` per-page checkpoint + `0x13` ring-reboot reset guard) as the `v1.0` design — do **not** mutate/wipe ring flash pointers (`DEC-021`).
  - Verify background memory stays $\le 30\text{–}60\text{ MB}$ without Jetsam `SIGKILL`.
- **Security, Privacy, UX & `v1.0` Sideload Packaging (`DEC-006` Amended, `DEC-021`):**
  - Native Apple encryption at rest via **`SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN`** + `FileProtectionType.completeUnlessOpen` (hardware AES-256, zero external deps per `DEC-015`, stays writable during locked-screen background BLE syncs) plus optional `raw_ingestion_log` retention/compaction.
  - Biometric zero-egress audit (`.entitlements` incl. `increased-memory-limit` for 3B LLM, verifying zero biometric/analytics/cloud traffic and that network access is strictly confined to the opt-in SHA-256 `.gguf` downloader).
  - Target **open-source Xcode sideload** for `v1.0` with **`Assets.xcassets` + 1024×1024 `AppIcon`** and the decluttered Settings **Advanced** sub-screen.
  - Formal Apple App Store submission (and App Store Guideline 1.4.1 / FDA SaMD review packaging) deferred **post-`v1.0`** while keeping non-diagnostic wellness framing enforced across all UI copy, prompts, and real LLM outputs (`DEC-005`).

### Post-`v1.0` / `v2.0` Roadmap (`DEC-001`, `DEC-012`, `DEC-018`, `DEC-021`)
- **Opt-In Same-Tier Model Updater (`DEC-021`):** Enhance the in-app `.gguf` downloader to check for and update to a newer similarly-sized model (`~2 GB` Standard or `~0.8 GB` Compact tier) when available — strictly opt-in and user-triggered, with pinned SHA-256 verification and zero biometric egress.
- **Custom Model Import & Workout Tracking:** User-imported GGUF model swapping via iOS Files app (`DEC-012`), 5th **Workout Tracking** tab (`DEC-018`), App Store submission, and Android client (`DEC-001`).

---

## Verification Plan

### Immediate Testable Milestone Checks (`v0.2-testable` / T1–T5)
- **Swift 6 Build & Automated Test Gate (`v0.3` — VERIFIED):** All 5 libraries, executables, and test targets compile with **0 errors / 0 warnings on both Apple CLT Swift `6.1.2` (Xcode 16) and Xcode 27.3 / Swift `6.4.4`** (`-swift-version 6`); **113 Swift Testing tests (9 suites: `50/10/27/10/16`)** and **58 `TestRunner` tests** (throwing `expect()`/`fail()` + `InMemoryAuthKeyStore`) pass (`0.72 ms` 30-day query); GitHub Actions CI ([`.github/workflows/ci.yml`](.github/workflows/ci.yml)), `OpenRing.xcodeproj` (`plutil`), and `OpenRing.xcscheme` (`xmllint`) validate cleanly without requiring `.gguf`.
- **Virtual Ring End-to-End Flow (T5a — VERIFIED IN TESTS / READY ON DEVICE):** `MockRunner` ↔ app completes Scan → Select Ring (RSSI) → Connect → AES-128-ECB Auth (both hex key import and `0x24`→`0x25` provisioning with auto-reauth) → MTU-chunked `0x10`→`0x11` incremental Sync (190 events) → Battery (`0x0C`→`0x0D`) & Firmware (`0x08`→`0x09` 18B) → Disconnect, with Keychain & sync-cursor persistence across app relaunch.
- **Data Integrity & UI Binding Checks (T3–T4 & `v0.2-testable` — VERIFIED IN TESTS):**
  - Anchored `0x42` timestamps map to current dates (no 1970/1975 dates); daytime `0x80` IBI samples populate `biometric_samples`; 64-event micro-batched streaming commits atomically without event loss.
  - 4-stage-per-byte hardware sleep packets decode and render on `HypnogramChartView` without dropping `.deep` epochs.
  - `DailyEvaluationEngine` never copies yesterday's AI synthesis onto today; `DashboardViewModel` renders non-zero RHR, HRV, sleep efficiency, and temperature delta after sync auto-refresh; `SettingsView` displays live sync progress, `Full Re-Sync from Start (0x10)`, and `Temperature Samples Stored`.
  - `LLMInferenceService` labels the simulated backend honestly, blocks background `loadModel` and `generate`, commits DB rows before stream completion, and resets `isBusy` on error.
- **Physical Oura Ring Gen 3 Triage (T5b — DAYTIME VALIDATED; OVERNIGHT SLEEP PENDING):** Daytime hardware validation completed on `oura_A038F8A7331B` (fw `2.10.4` / api `1.18.0` / boot `1.0.1` / bt `5.0.12`). Next: execute overnight sleep capture via [`TEST_VALIDATION_GUIDE.md`](TEST_VALIDATION_GUIDE.md) and [`TESTING_WITH_RING.md`](TESTING_WITH_RING.md) to verify `0x5D` / `0x4B` / sleep summary tags for Phase 8.

### Deferred Full-Implementation Benchmarks (Phase 6B & Phase 8)
- **Database Scale Benchmark (Disk WAL):** Ingest 100,000 synthetic biometric samples into on-disk SQLite WAL (verifying `PRAGMA journal_mode == "wal"`) and assert 30-day range query latency $< 10\text{ ms}$.
- **Protocol Framing & Resync Suite:** Verify `Packet.encode` length guards, slice-safe `Packet.parse`, and recovery under fragmented/corrupted/dropped BLE notifications.
- **DSP Reference Validation:** Validate fixed `computeRmssd` outlier rejection against reference IBI datasets, 14-day EMA convergence (including thermal baseline), and Readiness/Sleep Score bounds ($[0, 100]$).
- **On-Device LLM Memory & Latency (Phase 6B):** Measure active physical RAM and token throughput during real `llama.cpp` + Metal GPU inference across both RAM-recommended tiers (`Standard ~2.02 GB` `Llama-3.2-3B-Instruct-Q4_K_M` on 8 GB+ iPhones with `increased-memory-limit` and `Compact ~0.80 GB` `Llama-3.2-1B-Instruct-Q4_K_M` on 4–6 GB iPhones).
- **Background Sync & Jetsam Resilience (Phase 8):** Trigger background suspension and BLE state restoration via Xcode debug gauges, verifying non-destructive client-side incremental cursor resume, `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` locked-screen writes, and zero Jetsam `SIGKILL` ($\le 30\text{–}60\text{ MB}$ background footprint).
