# OpenRing Testing & Validation Guide (`v0.3.1.1`)

This runbook provides step-by-step validation procedures for **OpenRing `v0.3.1.1`** (`0.3.1.1`, build `6`, git tag `v0.3.1.1` — [`RELEASE_v0.3.1.1.md`](RELEASE_v0.3.1.1.md) / [GitHub Release](https://github.com/AMathur20/OpenRing/releases/tag/v0.3.1.1)) across three environments:

1. **Part 1 — Automated Build & Test Validation (macOS):** Swift 6 strict-concurrency compilation (0 errors, 0 warnings on **both Apple CLT / Swift `6.1.2` and Xcode 27.3 / Swift `6.4.4`**), SwiftPM Swift Testing suites (**131 tests across 9 suites**: `59/10/33/10/19`), standalone `TestRunner` (58 throwing tests + `InMemoryAuthKeyStore` + `< 10 ms` SQLite benchmark), and `OpenRing.xcodeproj` validation.
2. **Part 2 — End-to-End Virtual Ring Validation (`MockRunner` on macOS + OpenRing on iPhone):** Full BLE discovery via dedicated **Settings → My Oura Ring → Ring Connection** (`RingConnectionView`) or 3-step `PairingOnboardingSheet`, pre-paired hex key import, factory-reset `0x24`→`0x25` key provisioning with auto-reauth, Keychain persistence, odd Gen 3 response opcodes (`0x0D`/`0x09`/`0x11`/`0x13`/`0x25`), **`autoSyncOnConnect`**, unified data+battery sync (`syncDataAndTelemetry()`) with **`Syncing XX%`** progress + incremental cursor + **Settings → Advanced Options → Full Re-Sync from Start (0x10)** & **Reprocess Stored Raw Packets**, idle disconnect & foreground auto-reconnect, Readiness (single-row battery badge + Sync pill, Live Daytime Vitals, 7d/14d/30d trends, `°F`/`°C` toggle), Sleep (floating 5-min `RectangleMark` hypnogram), Recovery (Markdown streaming), **Settings → About OpenRing** (`0.3.1.1` / clickable `v0.3.1.1` release link / Roadmap `v1.0 – v3.0`), diagnostic log & Raw Event Tag Inspector Copy/Share `.txt`, and file-based CSV/JSON export.
3. **Part 3 — Physical Oura Ring Gen 3 Hardware Triage (iPhone):** Real-hardware BLE discovery, authentication, `autoSyncOnConnect`, `64`-event/page `0x10`→`0x11` paginated sync (`Syncing XX%`), post-wake **`0x5A` MSB-first 30s + `0x76` bedtime-anchored hardware hypnograms**, overnight Gen 3 binary decoders (`0x6A`, `0x72`, `0x60`, `0x75` @ 30s) & heuristic fallback, lossless `v2` launch auto-heal reprocessing, daytime `0x80` (`|diff| <= 300 ms`) & `0x46` temperature ingestion, `0x0D`/`0x09` battery/firmware readouts, timestamp alignment, and raw firmware event tag verification.
4. **Part 4 — Triage Reporting Template:** Copy-pasteable report template to record test outcomes, observed `.raw` firmware tags, and diagnostic logs for future firmware & **`v1.0`** production hardening.

See [Implementation Plan.md](Implementation%20Plan.md) for the T1–T5 engineering scope, [ROADMAP.md](ROADMAP.md) for the `v0.3.1.1 → v0.4 → v1.0 → v2.0 → v3.0` roadmap, [RELEASE_v0.3.1.1.md](RELEASE_v0.3.1.1.md) for `v0.3.1.1` release notes (plus [RELEASE_v0.3.1.md](RELEASE_v0.3.1.md), [RELEASE_v0.3.md](RELEASE_v0.3.md), and [RELEASE_v0.2.md](RELEASE_v0.2.md) for historical notes), and [README.md](README.md) for project architecture details.

---

## 1. Overview & Scope (`v0.3.1.1` / `0.3.1.1`)

### What This Guide Validates (T1–T5 + Phase A/B + `v0.3.1`–`v0.3.1.1` Overnight Gen 3)
- **T1 (Green Builds & Honest Tests):** Clean Swift 6 (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`) compilation across all 5 library targets, 2 executables, and 5 Swift Testing targets (**131 tests across 9 suites** + **58 `TestRunner` tests** using throwing `expect()`/`fail()` and `InMemoryAuthKeyStore`) with **0 errors and 0 warnings on both Swift `6.1.2` (Xcode 16) and Swift `6.4.4` (Xcode 27.3)**; `OpenRing.xcodeproj` builds and deploys to iPhone without a `.gguf` model file.
- **T2 (End-to-End BLE, Odd Gen 3 Opcodes, Auto-Sync, `RingConnectionView` & Diagnostics):** `BLEEngine.start()` on launch, strict FIFO RX notification/reset pump, GATT error forwarding, 15-second scan timeout, dedicated **Settings → My Oura Ring → Ring Connection** (`RingConnectionView`) sub-page, 3-step `PairingOnboardingSheet`, AES-128-ECB-PKCS#7 challenge-response auth (`0x2F`), pre-paired 16-byte hex import, factory-reset `0x24`→`0x25` key provisioning (with automatic `0x2F/0x2B` re-auth), Keychain persistence (`AuthKeyStoring`/`KeychainAuthKeyStore`), local timezone clock sync (`0x12`→`0x13` ring uptime + reboot cursor reset), **`autoSyncOnConnect: true`** & unified **`syncDataAndTelemetry()`** (150ms-spaced battery `0x0C`→`0x0D` + optional 18-byte firmware `0x08`→`0x09` `bytes[3..<6]` + `64`-event/page × `512`-page `0x10`→`0x11` `bytesLeft`-driven sync with **`Syncing XX%`** progress + persistent per-page incremental cursor + **Full Re-Sync from Start (0x10)**), clean idle disconnect (`CBError.connectionTimeout`/`.peripheralDisconnected` → `.disconnected`) + foreground `reconnectLastRing()`, `< 0x41` catch-all + `didWriteValueFor:error:` logging, paginated `OuraRingMock`, and **Settings → Advanced Options** (keys, 4 file-based exports, Full Re-Sync, **Reprocess Stored Raw Packets**, Local Diagnostics + Raw Event Tag Inspector Copy/Share `.txt`, SQLite WAL stats + Raw Packet pruning).
- **T3 (Sync, `0x5A`+`0x76` Hardware Hypnograms, `0x80` Filter, Evaluation & UI Bindings):** `0x42` time-sync decisecond-to-Unix timestamp anchoring (with host wall-clock fallback — never 1970/1975), real Gen 3 `fw 2.10.4` **`0x5A` (`sleep_phase_data`) 14B MSB-first 30-second chunk decoding anchored to `0x76` (`bedtime_period` 8B)** with 10×30s→5m majority downsampling (eliminating the `88h 40m` noon-anchor duration bug), overnight decoders (`0x6A` `sleep_period_info`, `0x72` `sleep_acm_period` 6× `UInt16 LE`, `0x60` `ibi_and_amplitude`), `0x75` (`sleep_temp`) **30-second** sample spacing, live `0x80` (`green_ibi_quality`) daytime IBI ingestion (`300...2000 ms`, **`|diff| <= 300 ms` adjacent-beat artifact filter** preventing `589 ms` HRV spikes) into `biometric_samples`, `DatabaseStats.temperatureCount` & `rawPacketCount`, `v3_storage_hardening` raw deduplication & pruning, monotonic `sequenceId`, hardware-first consolidation + Gen 3 heuristic 4-stage fallback + lossless **`v2` launch auto-heal `reprocessStoredRawPackets()` (`org.openring.rawReprocessVersion = 2`)** preserving AI markdown, enforced 3h `minimumPrimarySleepSeconds` nap guard + missing-biometric EMA protection + `recomputeEvaluations(from:)`, 64-event micro-batched SQLite WAL streaming (`SyncCoordinator.streamBatchSize = 64`), rolling 14-day thermal EMA baseline, daily AI isolation, reactive `SyncCoordinator.syncCompletions` & `BLEEngine.syncStatuses` UI auto-refresh, single-row Readiness status bar (battery badge next to `Oura Ring Connected` + `Sync` / `Syncing XX%` pill), Live Daytime Vitals (Latest HR, Avg HR + range, Skin Temp — daytime HRV intentionally excluded), historical date steppers + 7d/14d/30d `TrendChartsView`, default US `°F` / `°C` toggle, and floating 5-min `RectangleMark` Hypnogram rendering with honest hardware vs Gen 3 heuristic badge.
- **T4 (Honest Simulated AI & Safe Lifecycle):** Explicit simulated AI labeling (`MockInferenceBackend`, model tag `simulated-mock-v0.1`), Markdown `TypewriterTextCard` with inline streaming cursor, zero inaccurate `"Llama-3.2-3B INT4"` / `"Apple Metal GPU"` claims, `isBusy` error recovery, date-matched SQLite persistence before stream termination, and `@Environment(\.scenePhase)` + memory warning lifecycle hooks.
- **T5 (Hardware & Mock Triage):** Repeatable verification against `MockRunner` and physical Oura Ring Gen 3 hardware (daytime, overnight, and post-wake `0x5A`+`0x76` captures verified on `oura_A038F8A7331B` fw `2.10.4`).

> [!IMPORTANT]
> ### What Is Intentionally Deferred (Not a Bug in `v0.3.1.1` / `0.3.1.1`)
> Do **not** file defects for the following items — they are explicitly out of scope for `v0.3.1.1` and scheduled on the **`v0.3.1.1` → `v0.4` → `v1.0` → `v2.0` → `v3.0`** roadmap ([`ROADMAP.md`](ROADMAP.md)):
> - **Real On-Device LLM (`llama.cpp` + Metal GPU + GGUF) — Scheduled for `v0.4` (Phase 6B):** `v0.3.1.1` intentionally runs `MockInferenceBackend` (`simulated-mock-v0.1`) and displays `"Simulated AI (Mock Backend — On-Device llama.cpp Deferred)"` in the UI. No `.gguf` file is bundled or required (`v0.4` introduces the explicit user-triggered SHA-256 `.gguf` downloader).
> - **Production Sideload Hardening — Scheduled for `v1.0` (Phase 8):** Background BLE `willRestoreState` reconnection/sync validation, native Apple SQLite encryption at rest (`SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` + `FileProtectionType.completeUnlessOpen` per `DEC-021` — zero external deps), `Assets.xcassets`/`AppIcon`, and formal biometric air-gap verification (`Settings` honestly states `"Offline-First Architecture"`). Ring sync retains the non-destructive client-side incremental cursor in `v1.0` (no ring-side flash pointer mutation, `DEC-021`).
> - **`v2.0` (Future) & `v3.0` (Ecosystem Integrations):** Opt-in similar-size model updater, custom GGUF via Files, **Daily Steps Counter**, 5th Workout Tracking tab, iPad/macOS & Android (`v2.0`), and **Write to Apple Health (HealthKit)** (`v3.0`, opt-in local on-device write with zero cloud egress).
> - **Non-Primary `.raw` Firmware Tags:** Seeing Gen 3 auxiliary tags (`0x49`/`0x4C`/`0x4F`/`0x58` `sleep_summary_1..4`, `0x67` `raw_ppg_summary`, `0x68` `raw_ppg_data`, `0x4A` `ppg_amplitude`, `0x50` `activity_info`, `0x5C` `sleep_session_meta`, `0x6C` `meas_quality`, `0x6D` `spo2_ibi_and_amplitude`, and debug/BLE tags `0x43`/`0x45`/`0x5B`/`0x61`) marked `Unrecognized (.raw)` in the Raw Event Tag Inspector is **expected** — they are archived losslessly in `raw_ingestion_log` and cleanly labeled.

---

## 2. Prerequisites & Environment Setup

### macOS Host (Required for Parts 1 & 2, and Xcode Deployment)
- **OS:** macOS 14.0+ (Apple Silicon recommended).
- **Toolchain:** Xcode 16+ / Swift **6.1.2** OR Xcode 27.3+ / Swift **6.4.4** (`.swift-version`). **Both toolchains build and pass all 131 Swift Testing tests + 58 `TestRunner` tests with 0 errors and 0 warnings.** Confirm with:
  ```bash
  swift --version
  ```
- **Bluetooth (for `MockRunner`):** Enable Bluetooth in macOS Control Center and grant Bluetooth permission to your terminal app (Terminal / iTerm2 / Warp) or Xcode under **System Settings → Privacy & Security → Bluetooth**.

### Physical iPhone (Required for Parts 2 & 3)
- **OS:** iOS 17.0+.
- **Developer Mode:** Enabled under **Settings → Privacy & Security → Developer Mode** (device must reboot after enabling).
- **Code Signing:** Connect iPhone via USB (or Wi-Fi debugging), open [OpenRing.xcodeproj](OpenRing.xcodeproj) in Xcode, select the **OpenRing** target → **Signing & Capabilities**, and choose your Apple Developer Team (and a unique Bundle Identifier if needed).
- **No `.gguf` Model Required:** You do **not** need to run `scripts/download_model.sh` or place any `.gguf` file in `Models/` to build, install, or test `v0.3.1.1` (`0.3.1.1`).

### Physical Oura Ring Gen 3 (Optional — Required Only for Part 3)
- **Option A (Pre-Paired Ring):** Your ring's existing 16-byte (32 hexadecimal character) AES-128 authentication key.
- **Option B (Factory-Reset Ring):** A factory-reset Oura Ring Gen 3 ready to accept a new 16-byte key via Packet `0x24`. *(Only factory-reset a ring you intend to re-pair from scratch.)*

---

## 3. Part 1 — Automated Build & Test Validation (macOS)

Run all commands from the repository root (`/path/to/OpenRing`).

### TC-AUTO-01: SwiftPM Build & Swift Testing Suites (`swift build` / `swift test`)
**Preconditions:** macOS with Swift 6.0+ toolchain installed.

**Steps:**
1. Validate the SwiftPM manifest syntax under Swift 6:
   ```bash
   swift package dump-package > /dev/null
   ```
2. Build all targets and run the Swift Testing suites:
   ```bash
   swift build
   swift test
   ```

**macOS Santa / Sandbox Caveat & Fallback:**
On managed macOS machines with Google Santa binary allowlisting or restricted clang module caches, `swift test` / `swift package` may be blocked when executing the freshly compiled unsigned `openring-manifest` helper (exit code `137` / `Reason: No matching rule`). If that occurs, verify full Swift 6 compilation of all 5 library targets and `OpenRingApp` using the manual `swiftc -swift-version 6` build steps in [README.md](README.md) (reproduced in TC-AUTO-02 below), and run the 5 test targets directly in Xcode via **`Cmd+U`** on the `OpenRing` scheme (see TC-AUTO-03).

**Expected Results:**
- `swift package dump-package` exits `0`, 0 errors, 0 warnings.
- All **5 library targets** (`OpenRingCore`, `OpenRingStorage`, `OpenRingMock`, `OpenRingAI`, `OpenRingUI`), **2 executables** (`OpenRingApp`, `MockRunner` / product `openring-mock`), and **5 test targets** (`OpenRingCoreTests`, `OpenRingStorageTests`, `OpenRingMockTests`, `OpenRingAITests`, `OpenRingUITests`) compile cleanly under Swift 6 (`6.1.2` and `6.4.4`) with **0 errors and 0 warnings**.
- **131 Swift Testing tests across 9 suites pass, 0 failed** (`OpenRingCoreTests`: 59, `OpenRingMockTests`: 10, `OpenRingStorageTests`: 33, `OpenRingAITests`: 10, `OpenRingUITests`: 19).

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-AUTO-02: Standalone Consolidated `TestRunner` & SQLite Benchmark
**Preconditions:** macOS with Swift 6.0+ toolchain installed.

**Steps:**
Run the verbatim manual Swift 6 build & execution sequence from [README.md](README.md):
```bash
mkdir -p .build/cache

# 1. OpenRingCore
swiftc -swift-version 6 -module-cache-path .build/cache -parse-as-library \
  $(find Sources/OpenRingCore -name '*.swift') \
  -emit-library -emit-module -emit-module-path .build/OpenRingCore.swiftmodule \
  -module-name OpenRingCore -o .build/libOpenRingCore.dylib

# 2. OpenRingMock
swiftc -swift-version 6 -module-cache-path .build/cache -I .build -L .build -lOpenRingCore \
  -parse-as-library $(find Sources/OpenRingMock -name '*.swift') \
  -emit-library -emit-module -emit-module-path .build/OpenRingMock.swiftmodule \
  -module-name OpenRingMock -o .build/libOpenRingMock.dylib

# 3. OpenRingStorage
swiftc -swift-version 6 -module-cache-path .build/cache -I .build -L .build -lOpenRingCore -lsqlite3 \
  -parse-as-library $(find Sources/OpenRingStorage -name '*.swift') \
  -emit-library -emit-module -emit-module-path .build/OpenRingStorage.swiftmodule \
  -module-name OpenRingStorage -o .build/libOpenRingStorage.dylib

# 4. OpenRingAI
swiftc -swift-version 6 -module-cache-path .build/cache -I .build -L .build -lOpenRingCore -lOpenRingStorage -lsqlite3 \
  -parse-as-library $(find Sources/OpenRingAI -name '*.swift') \
  -emit-library -emit-module -emit-module-path .build/OpenRingAI.swiftmodule \
  -module-name OpenRingAI -o .build/libOpenRingAI.dylib

# 5. OpenRingUI
swiftc -swift-version 6 -module-cache-path .build/cache -I .build -L .build -lOpenRingCore -lOpenRingStorage -lOpenRingAI -lsqlite3 \
  -parse-as-library $(find Sources/OpenRingUI -name '*.swift') \
  -emit-library -emit-module -emit-module-path .build/OpenRingUI.swiftmodule \
  -module-name OpenRingUI -o .build/libOpenRingUI.dylib

# 6. Execute consolidated TestRunner via Swift interpreter against compiled dylibs
DYLD_LIBRARY_PATH=.build swift -swift-version 6 -module-cache-path .build/cache \
  -I .build -L .build -lOpenRingCore -lOpenRingMock -lOpenRingStorage -lOpenRingAI -lOpenRingUI -lsqlite3 \
  Tests/TestRunner/main.swift
```

**Expected Results:**
- All 5 `swiftc -swift-version 6` invocations exit `0` with **0 errors and 0 warnings**.
- `Tests/TestRunner/main.swift` prints:
  ```text
  ==================================================
   Test Results: 58 Passed, 0 Failed
  ==================================================
  ```
- The 30-day SQLite range query benchmark (8,640 samples) completes in **`< 10 ms`** (baseline verified at **~0.69–0.72 ms**).

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-AUTO-03: Xcode Project & Scheme Validation (No `.gguf` Required)
**Preconditions:** Xcode 16+ installed; confirm no `.gguf` file exists in `Models/`.

**Steps:**
1. Lint the Xcode project file and shared scheme XML:
   ```bash
   plutil -lint OpenRing.xcodeproj/project.pbxproj
   xmllint --noout OpenRing.xcodeproj/xcshareddata/xcschemes/OpenRing.xcscheme
   ```
2. Open [OpenRing.xcodeproj](OpenRing.xcodeproj) in Xcode.
3. Verify under **OpenRing** target → **Build Settings** that **Swift Language Version** is `Swift 6` (`SWIFT_VERSION = 6.0`).
4. Verify under **Build Phases → Copy Bundle Resources** that no `.gguf` file is listed.
5. Select the **OpenRing** scheme, choose your physical iPhone (or an iOS 17+ destination), and press **`Cmd+B`** to build.
6. *(Optional)* Switch destination to **My Mac** and press **`Cmd+U`** to run all 5 registered Swift Testing targets (`OpenRingCoreTests`, `OpenRingStorageTests`, `OpenRingMockTests`, `OpenRingAITests`, `OpenRingUITests`) from Xcode's Test Navigator.

**Expected Results:**
- `plutil -lint OpenRing.xcodeproj/project.pbxproj` prints `OpenRing.xcodeproj/project.pbxproj: OK`.
- `xmllint --noout OpenRing.xcodeproj/xcshareddata/xcschemes/OpenRing.xcscheme` exits `0` with no output.
- Xcode builds the `OpenRing` iOS app cleanly with **0 errors** and **no missing `.gguf` resource error**.
- *(If running `Cmd+U`)* All 5 test targets are discovered and pass (**131 tests across 9 suites, 0 failed**: `59/10/33/10/19`).

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

## 4. Part 2 — End-to-End Virtual Ring Validation (`MockRunner` on macOS + OpenRing on iPhone)

### Setup: Build & Start `MockRunner` on macOS
Start the virtual Oura Ring Gen 3 BLE peripheral on your Mac before executing TC-MOCK-01 through TC-MOCK-09.

**Option A — Via SwiftPM:**
```bash
swift run openring-mock
```

**Option B — Manual `swiftc` Fallback (if SwiftPM is blocked by Santa/sandbox):**
Assuming `.build/libOpenRingCore.dylib` and `.build/libOpenRingMock.dylib` were built in TC-AUTO-02:
```bash
DYLD_LIBRARY_PATH=.build swift -swift-version 6 -module-cache-path .build/cache \
  -I .build -L .build -lOpenRingCore -lOpenRingMock \
  Sources/MockRunner/main.swift
```

**Verify Startup Console Output:**
Confirm the terminal prints the banner and begins advertising:
```text
=================================================================
   OpenRing Virtual BLE Peripheral & Telemetry Harness (Gen 3)   
=================================================================
Device Name:    Oura Ring Gen3 Mock
Active AES Key: 0102030405060708090a0b0c0d0e0f10
GATT Service:   98ED0001-A541-11E4-B6A0-0002A5D5C51B
Write Char:     98ED0002-A541-11E4-B6A0-0002A5D5C51B
Notify Char:    98ED0003-A541-11E4-B6A0-0002A5D5C51B
-----------------------------------------------------------------
Supported Opcodes:
  - 0x2F / 0x2B & 0x2D : AES-128-ECB-PKCS#7 Challenge-Response Auth
  - 0x24               : Factory Key Provisioning (updates active key)
  - 0x12               : Host Wall-Clock & Timezone Sync (ACK)
  - 0x0C               : Battery Status (87%)
  - 0x08               : Firmware Version (3.0.1)
  - 0x10               : MTU-Chunked History Sync (requires auth)
-----------------------------------------------------------------
```
*(Protocol note: `OuraRingMock` replies on real Oura Gen 3 odd response tags — `0x24→0x25`, `0x12→0x13`, `0x0C→0x0D` `[87, 0x00]`, `0x08→0x09` 18-byte `[api, fw=3.0.1, boot, bt, mac]`, and `0x10→0x11` paginated summary with remaining `bytesLeft`.)*
Followed immediately by:
```text
[OuraRingMock] CBPeripheralManager powered ON. Setting up Oura GATT Services...
[OuraRingMock] Service 0x98ED added successfully. Starting BLE advertisement...
[OuraRingMock] Advertising as 'Oura Ring Gen3 Mock' on GATT 98ED0001-A541-11E4-B6A0-0002A5D5C51B
```

Keep this terminal visible throughout Part 2 to observe live BLE logs.

---

### TC-MOCK-01: Bluetooth Permission Prompt & BLE Discovery with RSSI
**Preconditions:** `MockRunner` is running and advertising on macOS; OpenRing is freshly installed on iPhone (from Xcode `Cmd+R`).

**Steps:**
1. Launch **OpenRing** on iPhone.
2. When iOS presents the Bluetooth permission dialog (`OpenRing communicates directly with your Oura Ring over Bluetooth Low Energy...`), tap **Allow**.
3. Verify the **Readiness** tab initially shows `Ring Disconnected` and `No Telemetry Synced Yet`.
4. Switch to the **Settings** tab (bottom bar: **Readiness**, **Sleep**, **Recovery**, **Settings**). *(If the first-run **`PairingOnboardingSheet`** appears automatically, you may test it directly or dismiss it and also re-open it anytime via **Settings → My Oura Ring → Ring Connection → Pairing & Setup Guide...**.)*
5. Open **My Oura Ring → Ring Connection** (`RingConnectionView`) and tap **Scan for Oura Ring**.
6. Observe the discovered ring row(s) that appear below the scan button.
7. Wait **15 seconds** without tapping **Connect** (or tap **Stop Scanning** first, then re-test letting the scan run for 15 seconds) to confirm the automatic scan timeout.

**Expected Results:**
- iOS Bluetooth permission prompt appears immediately on first launch (confirming `BLEEngine.start()` runs in `OpenRingApp.swift`).
- While scanning, **Status** shows `Scanning...` and the button toggles to **Stop Scanning** with an activity spinner.
- The ring picker lists **`Oura Ring Gen3 Mock`** with a live **`RSSI: -XX dBm`** readout and a **Connect** button.
- After 15 seconds, scanning stops automatically, **Stop Scanning** reverts to **Scan for Oura Ring**, and **Status** returns to `Disconnected`.

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-MOCK-02: Pre-Paired 16-Byte Hex Key Import, Auth (`0x00`), Clock Sync (`0x12`), & Rejection of Invalid Hex
**Preconditions:** `MockRunner` is running with default key `0102030405060708090a0b0c0d0e0f10`; OpenRing is open on the **Settings** tab.

**Steps:**
1. Navigate to **Settings → Advanced Options → Cryptographic Handshake (AES-128)** and tap **Import 16-Byte Hex Key...** (opens the **Import Key** sheet).
2. **Invalid Hex Check:** In **Enter 16-Byte Hexadecimal Key** (`32 hex characters (e.g. 01020304...)`), enter `1234abcd` (too short) and tap **Save Key to BLE Engine & Keychain**. Dismiss the alert.
3. Repeat with 32 non-hex characters (`zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz`) and tap **Save Key to BLE Engine & Keychain**. Dismiss the alert.
4. **Valid Hex Import:** Clear the field, enter the exact 32-character mock key:
   ```text
   0102030405060708090a0b0c0d0e0f10
   ```
   Tap **Save Key to BLE Engine & Keychain**.
5. Dismiss the confirmation alert and verify **Active 16-Byte Secret Key** displays `0102030405060708090a0b0c0d0e0f10`.
6. Return to **Settings → My Oura Ring → Ring Connection**, tap **Scan for Oura Ring**, then tap **Connect** next to **`Oura Ring Gen3 Mock`**.
7. Observe **`autoSyncOnConnect`** automatically reading battery (`0x0C`→`0x0D`), firmware (`0x08`→`0x09`), and starting incremental history sync (`0x10`→`0x11`) without tapping any separate Battery/Firmware button.

**Expected Results:**
- Both invalid inputs are rejected with the alert: `Invalid key: must be exactly 32 hex characters (16 bytes).` and the sheet stays open.
- Valid key import shows alert: `16-byte cryptographic key imported successfully and saved to Keychain.` and closes the sheet.
- After tapping **Connect**, **Status** transitions `Connecting...` → `Discovering...` → `Authenticating...` → **`Connected (Authenticated)`**, and **Selected Ring** displays **`Oura Ring Gen3 Mock`**.
- `MockRunner` terminal logs:
  - `Central <UUID> subscribed to 98ED0003-...`
  - `Generated 15-byte challenge nonce. Emitting notify challenge (0x2F/0x2C)...`
  - `Handshake SUCCESS! Auth result: 0x00 (authenticated=true)`
  - `TimeSync (0x12) acknowledged: hostUnix=... (...), tz=<N> half-hours (UTC±HH:MM)` matching your iPhone's local timezone offset.
- Automatically after authentication (via `autoSyncOnConnect`, spaced `150 ms` apart to avoid Nordic GATT write collisions), **Settings** displays (with no separate Battery/Firmware button):
  - **Ring Battery:** **`87%`** *(from odd response tag `0x0D`)*
  - **Firmware:** **`3.0.1`** *(from `bytes[3..<6]` of 18-byte odd response tag `0x09`)*

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-MOCK-03: Paginated MTU-Chunked History Sync (`0x10` → `0x11`), Live Progress, Incremental Cursor & Full Re-Sync
**Preconditions:** TC-MOCK-02 passed; ring status is `Connected (Authenticated)`.

**Steps:**
1. In **Settings → My Oura Ring → Ring Connection** (or via the 1-tap Sync pill on the **Readiness** tab), tap **Sync History (0x10)** (which invokes unified `syncDataAndTelemetry()` to refresh battery and history together).
2. While syncing, observe the **Sync History (0x10)** button disabled state, trailing spinner, and live percentage progress (**`Syncing XX%`** from `bytesLeft`, or **`Syncing...`** before the first `0x11`).
3. Observe the `MockRunner` terminal output while the 190-event stream drains across 3 pages (`64 + 64 + 62` events with default `maxEventsPerPage = 64`).
4. Wait 1–2 seconds for the 64-event micro-batched SQLite flush to complete and observe **Last Sync** in **My Oura Ring → Ring Connection** and **Local Database (SQLite WAL)** under **Settings → Advanced Options**.
5. Tap **Sync History (0x10)** a second time to verify incremental cursor resume (requests from `lastSyncedRingTimestamp + 1` → 0 new events, fast completion).
6. Navigate to **Settings → Advanced Options → Sync Maintenance** and tap **Full Re-Sync from Start (0x10)** to verify cursor reset (`startTimestamp = 0`) re-drains all 190 events cleanly without duplicating `raw_ingestion_log` rows.
7. Without pulling to refresh, tap through the **Readiness**, **Sleep**, and **Recovery** tabs.

**Expected Results:**
- While syncing, both **Sync History (0x10)** and **Full Re-Sync from Start (0x10)** are disabled, a trailing spinner appears on **Sync History (0x10)**, and live percentage progress renders (`Syncing XX%` / `Syncing...`) until clearing on completion.
- `MockRunner` logs paginated `0x10` requests (`maxEvents=64`) followed by `0x11` summaries with decreasing `bytesLeft` down to `0` (`3` pages for `190` events), with MTU-safe chunk draining and zero stalls.
- **Settings → My Oura Ring → Ring Connection → Last Sync** updates to **`<N> events synced (YYYY-MM-DD)`**, where `YYYY-MM-DD` is **today's local date** (confirm it is **NOT** `1970-01-01` or `1975-06-XX`).
- **Settings → Advanced Options → Local Database (SQLite WAL)** auto-updates to:
  - **Biometric Samples Stored:** `84`
  - **Temperature Samples Stored:** `84`
  - **Sleep Episodes Stored:** `1`
  - **Daily Evaluations Stored:** `1`
  - **Raw Packets Stored:** `190` *(deduplicated across Full Re-Syncs via `v3_storage_hardening`)*
  - **Database File Size:** `> 0 KB`
- Second tap on **Sync History (0x10)** completes immediately with 0 new events (incremental cursor persisted in `UserDefaults`), while **Full Re-Sync from Start (0x10)** resets the cursor and re-syncs all 190 events.
- **Readiness**, **Sleep**, and **Recovery** tabs automatically display synced data without manual pull-to-refresh.

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-MOCK-04: Readiness Dashboard Vitals & Telemetry Validation
**Preconditions:** TC-MOCK-03 completed (190-event mock night synced, battery read).

**Steps:**
1. Open the **Readiness** tab.
2. Inspect the top BLE status bar, `Evaluation Date:` label, radial **Readiness** gauge, all four metric cards, and the **Autonomic Balance** card.

**Expected Results:**
- Top status bar renders on one crisp row with a green indicator dot, **`Oura Ring Connected`**, dynamic battery badge (`battery.100`/`75`/`50`/`25` + **`87%`**) right next to it, and a trailing **1-tap Sync** pill (`Sync` / `Syncing XX%`).
- `Evaluation Date: YYYY-MM-DD` matches **today's local date** (with date stepper arrows and `7d`/`14d`/`30d` `TrendChartsView` once $\ge 2$ days exist).
- Central **Readiness** radial gauge renders a non-zero score (`0–100`) with a tier subtitle (e.g. `Optimal Recovery` / `Good Recovery`).
- All 4 metric cards show real synced values (no zeroed-out placeholders):
  - **Resting HR:** `50 bpm` (lowest HR from mock range `50–57 bpm`) with populated `14d Base:`
  - **HRV (rMSSD):** `~62–63 ms` (average from mock range `57–68 ms`) with populated `14d Base:`
  - **Temperature:** Formatted in **`°F`** by default (switchable to **`°C`** under **Settings → Preferences → Temperature Units**); first synced night initializes the 14-day thermal EMA baseline (`~+0.00 °F` / `+0.00 °C`) with status badge `Normal`
  - **Sleep Efficiency:** **`94%`** (79 asleep epochs / 84 total epochs) with status `Target ≥ 85%`
- **Autonomic Balance** card displays a driver-aware summary referencing actual RHR, HRV, and temperature deltas.
- *(Daytime wear check: when awake `0x80`/`0x46` samples exist outside sleep windows, the **Live Daytime Vitals** card displays Latest HR, Avg HR + range, and Skin Temp — daytime HRV is intentionally omitted.)*

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-MOCK-05: Sleep Architecture Hardware Hypnogram Validation
**Preconditions:** TC-MOCK-03 completed.

**Steps:**
1. Open the **Sleep** tab.
2. Inspect the **Sleep Score** gauge and the **Sleep Architecture** hypnogram chart.
3. Verify the stage source label immediately beneath the hypnogram chart.
4. Touch and drag your finger horizontally across the hypnogram bars from left to right.
5. Scroll down to inspect **Stage Breakdown** and **Nocturnal Vitals**.

**Expected Results:**
- **Sleep Score** gauge renders a non-zero score.
- Stage source indicator beneath the chart displays the green sensor icon and exact text:
  **`Hardware Hypnogram (Ring Firmware 0x4B/0x4E/0x5A)`** *(must NOT say `Heuristic Sleep Staging (Gen 3 Sensors: 0x5D / 0x6A / 0x72)`)*.
- Chart plots **84 five-minute epochs** spanning today's **`12:00 AM`–`7:00 AM`** local window across 4 realistic sleep cycles.
- Drag-scrubbing updates the chart header pill smoothly (replacing `Touch to inspect`) across all 4 stages: **`Awake`**, **`Light Sleep`**, **`Deep Sleep`**, and **`REM Sleep`**, along with each epoch's timestamp.
- **Stage Breakdown** header shows **`7h 0m`** with exact mock stage durations (zero spurious `.deep` padding):
  - **Deep Sleep:** `1h 40m (24%)` *(20 epochs = 100m)*
  - **REM Sleep:** `1h 40m (24%)` *(20 epochs = 100m)*
  - **Light Sleep:** `3h 15m (46%)` *(39 epochs = 195m)*
  - **Awake / Latency:** `25m (6%)` *(5 epochs = 25m)*
- **Nocturnal Vitals** displays non-zero **Lowest HR** (`50 bpm`), **Avg HR** (`~53–54 bpm`), **Avg HRV** (`~62–63 ms`), and **Temp Offset**.

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-MOCK-06: Recovery Coach Simulated AI Streaming, Labeling & Persistence
**Preconditions:** TC-MOCK-03 completed (today's `DailyEvaluationRecord` exists in SQLite).

**Steps:**
1. Open the **Recovery** tab.
2. Inspect the warning banner, engine header card, synthesis card badges, and disclaimer footer.
3. Tap **Synthesize Morning Recovery** and watch the text stream into the card.
4. Open the **Settings** tab and scroll to **Edge AI Engine Status** to verify matching metadata.
5. **Force-quit** OpenRing from the iOS App Switcher, relaunch it, and return to the **Recovery** tab.

**Expected Results:**
- Amber warning banner at the top of **Recovery** displays verbatim:
  **`Simulated AI (Mock Backend — On-Device llama.cpp Deferred)`**
- Engine header card shows **`Simulated Recovery Engine`**, amber pill **`Mock Backend`**, subtitle `Simulated AI (Mock Backend — On-Device llama.cpp Deferred)`, and **`Model Tag: simulated-mock-v0.1`**.
- Synthesis card displays badge `simulated-mock-v0.1`, right-hand label `Simulated / Offline`, and non-diagnostic footer (`OpenRing provides athletic recovery and sleep hygiene coaching exclusively for general wellness...`).
- **Zero** occurrences of `"Llama-3.2-3B INT4"` or `"Apple Metal GPU"` appear anywhere in **Recovery** or **Settings**.
- **Settings → Edge AI Engine Status** displays:
  - **Backend Mode:** `Simulated (Mock)`
  - **Active Model Tag:** `simulated-mock-v0.1`
  - **Runtime Details:** `Simulated AI (Mock Backend — On-Device llama.cpp Deferred)`
- Tapping **Synthesize Morning Recovery** streams a 3-paragraph recovery analysis (`Your resting heart rate...` / `Sleep architecture...` / `Protocol: ...`) and switches the button label to **Regenerate Coaching**.
- After force-quitting and relaunching OpenRing, the generated 3-paragraph synthesis is immediately visible on the **Recovery** tab (persisted to SQLite before stream termination).

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-MOCK-07: Factory-Reset Key Provisioning (`0x24`) & Keychain Survival Across Force-Quit/Relaunch
**Preconditions:** `MockRunner` is running; OpenRing is connected to `Oura Ring Gen3 Mock` (if disconnected after TC-MOCK-06 relaunch, scan & connect first).

**Steps:**
1. In **Settings → Advanced Options → Cryptographic Handshake (AES-128)**, tap **Factory-Reset: Generate & Provision Key (0x24)**.
2. Dismiss the confirmation alert and record the new 32-character hex key shown under **Active 16-Byte Secret Key**.
3. Check the `MockRunner` terminal output to verify the new key was received and activated.
4. Return to **Settings → My Oura Ring → Ring Connection** and tap **Disconnect Ring**.
5. **Force-quit** OpenRing from the iOS App Switcher (keep `MockRunner` running so it retains the newly provisioned key in memory).
6. Relaunch OpenRing and open **Settings → Advanced Options**.
7. Confirm **Active 16-Byte Secret Key** matches the newly provisioned key from Step 2.
8. Return to **Settings → My Oura Ring → Ring Connection** and tap **Scan for Oura Ring** → **Connect** next to **`Oura Ring Gen3 Mock`**.

**Expected Results:**
- Alert reads: `Provisioned 16-byte key to ring via Packet 0x24 and saved to Keychain.`
- `MockRunner` logs:
  `[OuraRingMock] Provisioned new 16-byte AES-128 auth key (0x24): <exact 32-char hex shown in iOS Settings>`
  and responds with **`0x25`** (`status=0x00`), triggering automatic `0x2F/0x2B` re-authentication in `BLEEngine` without needing a manual reconnect.
- After force-quit and relaunch, **Active 16-Byte Secret Key** still shows the exact newly provisioned key (verifying `KeychainAuthKeyStore` `SecItem*` persistence).
- Reconnecting to `Oura Ring Gen3 Mock` automatically authenticates to **`Connected (Authenticated)`** with `MockRunner` logging `Handshake SUCCESS! Auth result: 0x00 (authenticated=true)` using the Keychain-persisted key.

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-MOCK-08: Diagnostic Logs, Raw Event Tag Inspector & CSV/JSON Data Export
**Preconditions:** TC-MOCK-03 and TC-MOCK-06 completed (telemetry synced and AI synthesis generated).

**Steps:**
1. In **Settings → Advanced Options → Diagnostics & Hardware Triage**, tap **View Local Diagnostic Logs & Raw Packets** (opens **Local Diagnostics** sheet).
2. On the **Subsystem Logs** tab:
   - Tap through the filter pills: **All**, **BLEEngine**, **SyncCoordinator**, **DatabaseService**, **LLMInferenceService**, **OpenRingApp**.
   - Tap **Copy Logs** (verify label toggles to **Copied**) and tap **Share** to verify the iOS share sheet opens.
3. Switch the segmented picker at the top to **Raw Event Tag Inspector**.
4. Inspect **Observed Packet Tags** and **Recent Raw Packets**, then test **Copy Report** (toggles to **Copied**) and **Share** (`openring-raw-tags.txt`).
5. Tap **Done** to dismiss **Local Diagnostics**.
6. In **Settings → About OpenRing**, verify **App Version (`0.3.1.1`)**, clickable **Release Tag (`v0.3.1.1`)** (linking to GitHub Releases), **Product Roadmap (v1.0 – v3.0)** (`v0.3.1.1 → v0.4 → v1.0 → v2.0` [Daily Steps] `→ v3.0` [Apple Health]), and the offline posture text; in **Settings → Advanced Options → Local Database (SQLite WAL)**, verify **Local Database Engine**, **Raw Packets Stored**, **Reprocess Stored Raw Packets**, and **Prune Raw Packets (> 30 Days)**.
7. In **Settings → Advanced Options → Data Export**:
   - Tap **Export Biometric Samples (CSV)**, **Export Temperature Telemetry (CSV)**, **Export Sleep Episodes (JSON)**, and **Export Daily Evaluations (JSON)** → inspect each capped preview sheet and tap **Share / Save** (verifying a real `.csv`/`.json` file is shared via `ShareLink`).

**Expected Results:**
- **Subsystem Logs** contains timestamped entries across subsystems:
  - `BLEEngine`: scanning, connection, auth `0x00`, `0x12`→`0x13` clock sync, `0x0C`→`0x0D` battery & `0x08`→`0x09` firmware telemetry, `0x10`→`0x11` pagination.
  - `SyncCoordinator`: `0x42` time-sync anchor mapping and 64-event micro-batched SQLite WAL commits.
  - `DatabaseService`: WAL initialization/migrations.
  - `LLMInferenceService`: simulated synthesis start/completion.
  - `OpenRingApp`: launch Keychain load and `OpenRing` initialization.
- **Raw Event Tag Inspector** supports **Copy Report** & **Share** (`openring-raw-tags.txt`) and displays **`Observed Packet Tags (4)`**, all with green **`Recognized`** badges and counts proportional to sync runs (for 1 sync):
  - `0x42` `time_sync` — `1x`
  - `0x46` `temp_event` — `84x`
  - `0x4B` `sleep_phase_info` — `21x`
  - `0x5D` `hrv_event` — `84x`
- **Recent Raw Packets** lists packet tags, sequence numbers, current dates/times, and hex payloads.
- **Settings → About OpenRing** displays **App Version (`0.3.1.1`)**, clickable **Release Tag (`v0.3.1.1`)** linking to `https://github.com/AMathur20/OpenRing/releases/tag/v0.3.1.1`, **Product Roadmap (v1.0 – v3.0)**, and the `Offline-First Architecture` posture; **Settings → Advanced Options → Local Database (SQLite WAL)** displays engine `SQLite 3 (WAL Mode)` alongside live table & raw packet counts, **Reprocess Stored Raw Packets**, and **Prune Raw Packets (> 30 Days)**.
- **CSV / JSON exports** (Biometrics CSV, Temperature CSV, Sleep Episodes JSON, Daily Evaluations JSON) write real `.csv`/`.json` files to temp storage, display a capped preview sheet, and share the complete file via iOS `ShareLink` (Biometrics CSV starts with `timestamp_ms,heart_rate_bpm,rmssd_ms,motion_intensity,signal_quality` with current `17...` epoch-ms timestamps; Evaluations JSON includes `"evaluationDate"`, `"readinessScore"`, `"sleepScore"`, `"temperatureBaseline"`, and `"aiModelTag" : "simulated-mock-v0.1"`).

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-MOCK-09: Disconnect, Idle Auto-Reconnect, Auth Error Recovery & Background/Foreground `scenePhase` Gate
**Preconditions:** `MockRunner` is running; OpenRing is connected to `Oura Ring Gen3 Mock`.

**Steps:**
1. **Clean Manual Disconnect (No Auto-Reconnect):** In **Settings**, tap **Disconnect Ring**. Verify UI state and `MockRunner` logs. Send OpenRing to the background for 3 seconds and return to the foreground — confirm it **remains `Disconnected`** (respecting the user-initiated disconnect).
2. **Foreground Auto-Reconnect After Unplanned/Idle Drop:** Reconnect to `Oura Ring Gen3 Mock` (`Connected (Authenticated)`), then **force-quit** OpenRing (without tapping **Disconnect Ring**) and relaunch it while `MockRunner` stays running. Confirm `OpenRingApp` automatically reconnects to `Oura Ring Gen3 Mock` via `BLEEngine.reconnectLastRing()` without tapping Scan.
3. **Wrong Key Auth Failure:** Tap **Disconnect Ring**. Under **Settings → Advanced Options → Cryptographic Handshake (AES-128)**, tap **Generate Random 16-Byte Key** (do **NOT** tap Provision `0x24`). Dismiss the alert.
4. Return to **Settings → My Oura Ring → Ring Connection**, tap **Scan for Oura Ring** → **Connect** to `Oura Ring Gen3 Mock`. Observe the auth failure in **Ring Connection** and `MockRunner`.
5. Tap **Disconnect Ring**. *(Optional: Re-import `MockRunner`'s active key afterward to leave the app paired.)*
6. **Background/Foreground `scenePhase` Gate:** Swipe up to send OpenRing to the background for 3 seconds, then return OpenRing to the foreground.
7. Open **Settings → Advanced Options → View Local Diagnostic Logs & Raw Packets**, filter by **OpenRingApp** and **LLMInferenceService**.

**Expected Results:**
- After **Disconnect Ring**, Settings **Status** becomes `Disconnected`, **Sync History (0x10)** and **Full Re-Sync from Start (0x10)** become disabled, **Readiness** banner reads `Ring Disconnected`, returning to foreground does **not** override the manual disconnect, and `MockRunner` logs `Central ... unsubscribed ... Reset authentication state.`
- After force-quit/relaunch (or an idle BLE timeout) without manual disconnect, `BLEEngine.reconnectLastRing()` automatically reconnects to the persisted ring UUID via `retrievePeripherals(withIdentifiers:)` and authenticates to **`Connected (Authenticated)`** without displaying an error banner.
- Connecting with a mismatched key causes `MockRunner` to log `Handshake FAILED: Nonce mismatch (check active AES-128 key)` and Settings **Status** to display `Error: Authentication failed with code: ...` without crashing or hanging; **Sync History (0x10)** remains disabled.
- Returning from background logs `ScenePhase changed to inactive (isForeground=false)` / `ScenePhase changed to background (isForeground=false)` and `ScenePhase changed to active (isForeground=true)` under `OpenRingApp` (and foreground state updates under `LLMInferenceService`), confirming the Jetsam foreground gate is wired.

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

## 5. Part 3 — Physical Oura Ring Gen 3 Hardware Triage (iPhone)

> [!NOTE]
> **Goal of Part 3:** Validate real Oura Ring Gen 3 daytime & overnight decoding (`0x5A` MSB-first 30s + `0x76` bedtime-anchored hardware hypnograms, `0x80` `|diff| <= 300 ms` daytime HRV filter, `0x6A`/`0x72`/`0x60`/`0x5D`/`0x75` @ 30s), lossless `v2` launch auto-heal reprocessing, `autoSyncOnConnect`, `%` sync progress, and `RingConnectionView`, while capturing any newly observed `.raw` firmware tags for future releases and **`v1.0`** reliability work.
>
> Stop `MockRunner` on macOS before starting Part 3 so it does not appear alongside your physical ring.

### TC-HW-01: Xcode Device Deployment (No `.gguf`) & Physical Ring Discovery
**Preconditions:** `MockRunner` stopped; physical Oura Ring Gen 3 charged and awake (wear it or briefly place on/off charger); iPhone Bluetooth enabled.

**Steps:**
1. Deploy OpenRing to your physical iPhone from [OpenRing.xcodeproj](OpenRing.xcodeproj) via Xcode **`Cmd+R`** (verify no `.gguf` file exists in the workspace).
2. Open **Settings → My Oura Ring → Ring Connection** (or **Pairing & Setup Guide...**) and tap **Scan for Oura Ring**.
3. Wait up to 15 seconds for your physical ring to appear in the discovered list.

**Expected Results:**
- App builds, signs, installs, and launches on iPhone without any `.gguf` file.
- Physical Oura Ring Gen 3 appears in the ring picker with its advertised BLE name (e.g. `Oura A0...` / `Oura Ring...`) and live **`RSSI: -XX dBm`**.
- Record the exact advertised name and RSSI in Part 4.

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-HW-02A (Pre-Paired Ring): Hex Key Import + Auth (`0x00`) + Keychain Survival
*(Execute TC-HW-02A **OR** TC-HW-02B depending on your ring's state.)*

**Preconditions:** You have your physical ring's 16-byte (32-hex-char) AES-128 key.

**Steps:**
1. In **Settings → Advanced Options → Cryptographic Handshake (AES-128)**, tap **Import 16-Byte Hex Key...**, paste your ring's 32-char hex key, and tap **Save Key to BLE Engine & Keychain**.
2. Return to **Settings → My Oura Ring → Ring Connection**, tap **Scan for Oura Ring** → tap **Connect** on your physical ring.
3. Open **Settings → Advanced Options → View Local Diagnostic Logs & Raw Packets** (`BLEEngine` filter) and verify auth `0x00` and clock sync `0x12`.
4. Tap **Disconnect Ring**, **force-quit** OpenRing, relaunch OpenRing, confirm **Active 16-Byte Secret Key** persisted, and reconnect to verify re-authentication.

**Expected Results:**
- Status transitions to **`Connected (Authenticated)`**.
- `[BLEEngine]` logs show `Received auth challenge nonce (15 bytes)`, `Authentication succeeded (status=0x00)`, and `Synchronizing clock (unix=..., tzHalfHours=...)`.
- Key survives force-quit/relaunch via Keychain and re-authenticates cleanly.

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; - [ ] N/A *(used TC-HW-02B)* &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-HW-02B (Factory-Reset Ring): Packet `0x24` Provisioning + Auth + Keychain Survival
> [!WARNING]
> Only run TC-HW-02B on a **factory-reset** Oura Ring Gen 3 (or a ring you intentionally reset). Sending Packet `0x24` sets the ring's shared AES-128 key.

**Preconditions:** Physical Oura Ring Gen 3 is in factory-reset state.

**Steps:**
1. In **Settings → My Oura Ring → Ring Connection**, tap **Scan for Oura Ring** → tap **Connect** on your factory-reset ring. *(Initial auth challenge may fail or remain unauthenticated until `0x24` is provisioned — note exact behavior in Part 4.)*
2. Navigate to **Settings → Advanced Options → Cryptographic Handshake (AES-128)**, tap **Factory-Reset: Generate & Provision Key (0x24)** *(or import/generate a specific key first and tap **Provision Key to Ring (0x24)**)*.
3. Record the newly provisioned 32-char hex key shown in **Active 16-Byte Secret Key**.
4. Open **Local Diagnostics → BLEEngine** and check for `Sent Packet 0x24 key provisioning command`, **`Key provisioning response (0x25): status=0x00`**, and **`Key provisioning (0x25) succeeded; re-triggering auth handshake (0x2F/0x2B)`**.
5. Verify **Status** transitions directly to **`Connected (Authenticated)`** without needing a manual reconnect.
6. Tap **Disconnect Ring**, **force-quit** OpenRing, relaunch OpenRing, confirm the key persisted in **Active 16-Byte Secret Key**, then **Scan for Oura Ring** → **Connect** to verify re-authentication with the Keychain-persisted key.

**Expected Results:**
- Packet `0x24` is acknowledged on odd response tag **`0x25`** (`status=0x00`) and automatically re-triggers `0x2F/0x2B` authentication to **`Connected (Authenticated)`**.
- Newly provisioned 16-byte key survives force-quit/relaunch in Keychain.
- Subsequent connection completes AES-128 challenge-response auth to **`Connected (Authenticated)`**.

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; - [ ] N/A *(used TC-HW-02A)* &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-HW-03: Paginated History Sync (`0x10` → `0x11`), Incremental Cursor, Auto-Reconnect & Battery / Firmware Readout
**Preconditions:** Physical Oura Ring Gen 3 is `Connected (Authenticated)` (worn 15–30+ minutes for daytime triage, or overnight for sleep verification).

**Steps:**
1. Upon connecting from disconnected status, confirm **`autoSyncOnConnect`** automatically populates **Ring Battery** (`0x0D`), **Firmware** (`0x09`), and starts incremental history sync (`0x10`→`0x11`).
2. Verify **Ring Battery** and **Firmware** appear in **Settings → My Oura Ring → Ring Connection** (with the compact status + battery badge shown on the top-level **My Oura Ring** row and beside `Oura Ring Connected` in **Readiness**).
3. Tap **Sync History (0x10)** (or the 1-tap Sync pill on **Readiness**, invoking unified `syncDataAndTelemetry()`) and observe live **`Syncing XX%`** progress and button disabled state until syncing completes.
4. Tap **Sync History (0x10)** a second time immediately afterward to confirm incremental cursor resume finishes quickly (only new events since `lastSyncedRingTimestamp + 1`).
5. *(Optional)* Navigate to **Settings → Advanced Options → Sync Maintenance** and tap **Full Re-Sync from Start (0x10)** to verify resetting the cursor to `0` re-drains stored history cleanly (with `v3_storage_hardening` deduplicating raw rows), or tap **Reprocess Stored Raw Packets** under **Local Database (SQLite WAL)** to verify lossless sleep/evaluation regeneration from `raw_ingestion_log`.
6. **Idle Disconnect & Foreground Auto-Reconnect:** Background OpenRing long enough for an idle BLE disconnect (or briefly move out of range and return), then bring OpenRing back to the foreground. Confirm no red error banner appears and `BLEEngine.reconnectLastRing()` reconnects automatically.
7. Open **Settings → Advanced Options → View Local Diagnostic Logs & Raw Packets** (`BLEEngine` and `SyncCoordinator` filters) and inspect:
   - `Battery response (0x0D): <percent>% (charging=0xXX)` and `Firmware response (0x09): ...` (verifying 18-byte `bytes[3..<6]` firmware version alongside API/bootloader/BT versions).
   - `TimeSync ACK (0x13)` carrying ring uptime deciseconds.
   - How many `0x10` pages were requested (`History sync page X/512 requested (startTs=..., maxEvents=64)` / `History sync summary (0x11): eventsReceived=..., bytesLeft=...`), total events received, and whether any MTU truncation, frame parse warnings, or pagination timeouts occurred.
   - Confirm **Settings → Advanced Options → Local Database (SQLite WAL)** shows non-zero **Biometric Samples Stored** (from `0x80` daytime IBI or `0x5D` nocturnal HRV) and **Temperature Samples Stored** (from `0x46`), and **Readiness** displays the **Live Daytime Vitals** card (Latest HR, Avg HR + range, Skin Temp).

**Expected Results:**
- Battery % (`0x0D`) and firmware version (`0x09`, `bytes[3..<6]`) display accurately (matching your ring's known charge and firmware).
- `0x10`→`0x11` drains history at 64 events/page driven by `bytesLeft` without crashing or hanging; **Last Sync**, **Biometric Samples Stored**, and **Temperature Samples Stored** update automatically.
- Second sync resumes incrementally from the persisted cursor; idle timeout logs `Ring disconnected (idle/timeout): ...` cleanly (`.disconnected`, not `.error`) and auto-reconnects on foreground return.
- Any pagination stalls, unexpected status bytes, or disconnects are captured in `[BLEEngine]` logs and recorded in Part 4.

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-HW-04: Raw Event Tag Inventory & Unknown Payload Capture (Critical Discovery)
**Preconditions:** TC-HW-03 completed with events synced from the physical ring.

**Steps:**
1. Open **Settings → Advanced Options → View Local Diagnostic Logs & Raw Packets**.
2. Switch the segmented picker to **Raw Event Tag Inspector**.
3. Scroll through every entry under **Observed Packet Tags** and **Recent Raw Packets**.
4. Compare all observed tags against the reference table below and use **Copy Report** or **Share** (`openring-raw-tags.txt`) in the Raw Event Tag Inspector toolbar to capture counts + hex previews in the Part 4 Triage Template.
5. Switch back to **Subsystem Logs**, select **All**, and tap **Share** to save a full local copy of the diagnostic log for **`v1.0`** analysis.

#### Reference Table: Currently Recognized vs Labeled `.raw` Tags (`RawTagSummary`, `v0.3.1.1`)

| Hex Tag | Inspector Name | Current Status | Notes / Observed on Gen 3 (`fw 2.10.4`) |
| :--- | :--- | :--- | :--- |
| `0x41` | `ring_start` | **Recognized** | Boot reason & firmware version |
| `0x42` | `time_sync` | **Recognized** | 8B payload (`ringDeciseconds` + `unixSeconds`) — verify anchor accuracy |
| `0x46`, `0x69`, `0x75` | `temp_event`, `temp_period`, `sleep_temp` | **Recognized** | Series of `i16` LE centi-°C (`~30–38 °C`); `0x75` steps every **30s** (7×30s = 3.5 min/packet) |
| `0x5D` | `hrv_event` | **Recognized** | `(avgHR: u8, avgRMSSD: u8)` 5-min nocturnal pairs (6 pairs = 30 min/packet) |
| `0x76` | `bedtime_period` | **Recognized (`v0.3.1.1`)** | 8B `[u32 LE startRingDeciseconds][u32 LE endRingDeciseconds]` — anchors `0x5A` hardware stages to real bedtime/wake window |
| `0x5A` | `sleep_phase_data` | **Recognized (`v0.3.1.1`, Hardware Priority)** | 14B Gen 3 post-wake chunk: `b[0]` chunk index + `b[1...13]` 52× **30s** epochs packed **MSB-first** (final-chunk `0xFF` stripped, 10×30s→5m majority downsample) |
| `0x4B`, `0x4E` | `sleep_phase_info`, `sleep_phase_details` | **Recognized (Legacy Hardware Priority)** | 2-bit hypnogram stages (4/byte @ 5 min); emitted by legacy Gen 2 / `MockRunner` |
| `0x6A` | `sleep_period_info` | **Recognized (`v0.3.1`)** | 10B per 30s nocturnal window: HR/2, trend, mzci, dzci, breath/8, breathVar/8, motionCount, sleepState, cv (`u16 LE`) |
| `0x72` | `sleep_acm_period` | **Recognized (`v0.3.1`)** | 12B per 30s nocturnal window: `6× u16 LE` MAD/angle stats (`normalizedMotionIntensity = madTmean / 200.0`) |
| `0x60` | `ibi_and_amplitude` | **Recognized (`v0.3.1`)** | 14B nocturnal PPG beats (6× 10-bit IBIs @ 2 ms ticks + shifted amplitude quality; raw-archived) |
| `0x80` | `green_ibi_quality` | **Recognized (Ingested, `|diff| <= 300 ms`)** | Packed daytime optical IBI ms + quality bits — filtered (`300...2000 ms` + `|diff| <= 300 ms`) and ingested directly into `biometric_samples` |
| `0x47`, `0x6B` | `motion_event`, `motion_period` | **Recognized** | Daytime/general accelerometer motion events |
| `0x49`, `0x4C`, `0x4F`, `0x58` | `sleep_summary_1..4 (raw)` | **Unrecognized (`.raw`, Labeled)** | Post-wake Gen 3 summaries (`0x49` asleep/awake 30s totals, `0x4C` stage totals + lowest HR/efficiency/avg rMSSD, `0x4F` flags, `0x58` 7× Sleep Score contributors) |
| `0x67`, `0x68` | `raw_ppg_summary (raw)`, `raw_ppg_data (raw)` | **Unrecognized (`.raw`, Labeled)** | Observed overnight on Gen 3 (`fw 2.10.4`); archived losslessly |
| `0x4A`, `0x50`, `0x5C`, `0x6C`, `0x6D` | `ppg_amplitude (raw)`, `activity_info (raw)`, `sleep_session_meta (raw)`, `meas_quality (raw)`, `spo2_ibi_and_amplitude (raw)` | **Unrecognized (`.raw`, Labeled)** | Observed overnight on physical Gen 3 (`fw 2.10.4`); archived losslessly (`0x50` MET bins inform `v2.0` Daily Steps) |
| `0x43`, `0x45`, `0x5B`, `0x61` | `debug_log (raw)`, `debug_state (raw)`, `ble_connection (raw)`, `debug_data (raw)` | **Unrecognized (`.raw`, Labeled)** | Observed on physical Gen 3 (`fw 2.10.4`); archived losslessly (non-biometric firmware/BLE telemetry) |
| `0x44`, `0x6F`, `0x70` | Legacy `ibi_event`, `spo2_event*` | **Unrecognized (`.raw`)** | Not emitted by Gen 3 `fw 2.10.4`; archived losslessly if present on other firmware |
| Any other `0xXX` | `unknown_0xXX` | **Unrecognized (`.raw`)** | Export via **Copy Report** / **Share** for future triage |

**Expected Results:**
- `raw_ingestion_log` losslessly captures 100% of synced packets (both recognized and unrecognized tags).
- All observed tags, counts, and hex previews are recorded in Part 4.

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-HW-05: Timestamp Alignment (`0x42` Anchor) & Vitals / Hypnogram Sanity Check
**Preconditions:** TC-HW-03 and TC-HW-04 completed after at least one overnight wear session.

**Steps:**
1. In **Local Diagnostics → Subsystem Logs** (`SyncCoordinator` filter), inspect whether timestamps were anchored via a ring **`0x42` `time_sync`** packet or fell back to the host wall-clock anchor, and note any logged drift.
2. Open **Readiness** tab:
   - Verify `Evaluation Date:` matches today's wake-up date (NOT 1970/1975).
   - Compare **Resting HR**, **HRV (rMSSD)**, **Temperature**, and **Sleep Efficiency** against your expected physiological range (or official Oura app readout).
3. Open **Sleep** tab:
   - Check whether the indicator shows **`Hardware Hypnogram (Ring Firmware 0x4B/0x4E/0x5A)`** (Mock / Gen 2 / Gen 3 `fw 2.10.4` after post-wake `0x5A`+`0x76` arrives) or **`Heuristic Sleep Staging (Gen 3 Sensors: 0x5D / 0x6A / 0x72)`** (prior to `0x5A`+`0x76` arrival).
   - Scrub the start and end of the hypnogram and compare timestamps against your actual bedtime and wake time.
   - Check **Stage Breakdown** total duration and Deep/REM/Light/Awake proportions.
4. Open **Recovery** tab and tap **Synthesize Morning Recovery** to verify simulated coaching generates cleanly on real ring data.

**Expected Results:**
- Dates and sleep start/end timestamps align with your actual local bedtime and wake time (no 1970/1975 dates, no timezone shift), and overnight `0x5D`/`0x75` readings are excluded from **Live Daytime Vitals**.
- Readiness vitals and Sleep stage durations are physiologically plausible; any discrepancy (e.g. skewed temperature offset or timestamp drift) is logged in Part 4 for **`v1.0`** polish.

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

## 6. Part 4 — Hardware & Mock Triage Reporting Template

Copy the template below after completing your test run and fill in observed values, `.raw` firmware tags, and diagnostic log excerpts to feed directly into future firmware & **`v1.0`** scoping.

```markdown
# OpenRing v0.3.1.1 Validation & Hardware Triage Report

## Environment
- **Date:** YYYY-MM-DD
- **macOS Version:** 
- **Xcode / Swift Version:** (e.g. Xcode 16 / Swift 6.1.2 or Xcode 27.3 / Swift 6.4.4 per `.swift-version`)
- **iPhone Model & iOS Version:** (e.g. iPhone 16 Pro / iOS 18.x)
- **Physical Oura Ring Model & Firmware (Part 3):** (e.g. Gen 3 Horizon / FW 2.10.4, or N/A)
- **Physical Ring Advertised Name & RSSI:** 
- **Auth Flow Tested on Physical Ring:** [ ] Pre-Paired Hex Import (`TC-HW-02A`)  [ ] Factory-Reset `0x24`→`0x25` (`TC-HW-02B`)

## Test Execution Summary

| Test ID | Description | Status (Pass / Fail / N/A) | Key Metric / Notes |
| :--- | :--- | :---: | :--- |
| TC-AUTO-01 | SwiftPM `swift build` & `swift test` (131 tests / 9 suites: `59/10/33/10/19`, Swift `6.1.2` & `6.4.4`) | | |
| TC-AUTO-02 | Standalone `Tests/TestRunner/main.swift` (58 tests, 30d query < 10 ms) | | |
| TC-AUTO-03 | `OpenRing.xcodeproj` lint, scheme XML, iOS build w/o `.gguf` | | |
| TC-MOCK-01 | Bluetooth permission, `MockRunner` discovery, RSSI & 15s timeout | | |
| TC-MOCK-02 | Hex key validation/import, Auth `0x00`, Clock `0x12`→`0x13`, `autoSyncOnConnect` (`0x0D` `87%` / `0x09` `3.0.1`) | | |
| TC-MOCK-03 | Paginated `0x10`→`0x11` sync (`Syncing XX%`, 190 events / 3 pages @ 64, temp `84`), incremental & Full Re-Sync | | |
| TC-MOCK-04 | Readiness Dashboard single-row battery/sync bar & non-zero vitals | | |
| TC-MOCK-05 | Sleep Architecture hardware hypnogram (84 epochs = 7h 0m) & scrubbing | | |
| TC-MOCK-06 | Recovery Coach simulated AI banner, streaming, persistence & honest labels | | |
| TC-MOCK-07 | Factory-reset `0x24`→`0x25` provisioning, auto-reauth & Keychain survival | | |
| TC-MOCK-08 | Diagnostic Logs, Raw Event Tag Inspector Copy/Share `.txt` (4 tags), About (`0.3.1.1`/`v0.3.1.1`), CSV/JSON export | | |
| TC-MOCK-09 | Disconnect, foreground auto-reconnect, wrong-key auth failure & `scenePhase` gate | | |
| TC-HW-01 | Physical iPhone deploy (no `.gguf`) & physical ring discovery | | |
| TC-HW-02A | Physical ring pre-paired hex import, auth & Keychain survival | | |
| TC-HW-02B | Physical ring factory-reset `0x24`→`0x25` provisioning, auto-reauth & Keychain survival | | |
| TC-HW-03 | Physical ring `autoSyncOnConnect`, `0x10`→`0x11` (`Syncing XX%`), incremental cursor, reprocess, `0x0D`/`0x09` | | |
| TC-HW-04 | Physical ring Raw Event Tag Inventory & Copy/Share `.txt` capture | | |
| TC-HW-05 | Physical ring `0x42` timestamp alignment, Gen 3 heuristic hypnogram & vitals sanity check | | |

## Observed Raw Event Tag Inventory (Physical Ring — `TC-HW-04`)

| Tag (Hex) | Inspector Name | Recognized vs `.raw` | Count | Sample Hex Preview (from Raw Event Tag Inspector) | Notes |
| :--- | :--- | :---: | :---: | :--- | :--- |
| `0x42` | `time_sync` | Recognized | | | |
| `0x46` / `0x69` / `0x75` | temp tags (`0x75` @ 30s) | Recognized | | | |
| `0x5D` | `hrv_event` | Recognized | | | |
| `0x5A` / `0x76` | `sleep_phase_data` (MSB 30s) & `bedtime_period` | Recognized | | | |
| `0x6A` | `sleep_period_info` | Recognized | | | |
| `0x72` | `sleep_acm_period` | Recognized | | | |
| `0x60` | `ibi_and_amplitude` | Recognized | | | |
| `0x80` | `green_ibi_quality` | Recognized (Ingested, `|diff|<=300ms`) | | | |
| `0x47` / `0x6B` | motion tags | Recognized | | | |
| `0x49` / `0x4C` / `0x4F` / `0x58` | `sleep_summary_1..4` | `.raw` (Labeled) | | | |
| `0x67` / `0x68` | `raw_ppg_summary` / `raw_ppg_data` | `.raw` (Labeled) | | | |
| `0x4A` / `0x50` / `0x5C` / `0x6C` / `0x6D` | Gen 3 auxiliary tags | `.raw` (Labeled) | | | |
| `0x43` / `0x45` / `0x5B` / `0x61` | Gen 3 debug/BLE tags | `.raw` (Labeled) | | | |
| `0x__` | `unknown_0x__` | `.raw` | | | |

## Diagnostic Log Excerpts (`[BLEEngine]` / `[SyncCoordinator]` / `[DatabaseService]` / `[LLMInferenceService]`)
```text
<Paste exported entries from Settings -> View Local Diagnostic Logs & Raw Packets -> Share / Copy Logs>
```

## Discrepancies & `v1.0` Action Items
- **BLE / Pagination / MTU Issues:**
- **Timestamp Anchor / Timezone Drift (`0x42` vs Actual Bedtime/Wake):**
- **Vitals / Hypnogram Discrepancies (vs Actual / Oura App):**
- **New Firmware Tags Observed:**
```
