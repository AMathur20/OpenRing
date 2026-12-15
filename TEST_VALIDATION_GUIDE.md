# OpenRing Testing & Validation Guide (`v0.1-testable`)

This runbook provides step-by-step validation procedures for the **`v0.1-testable`** milestone of OpenRing across three environments:

1. **Part 1 — Automated Build & Test Validation (macOS):** Swift 6 strict-concurrency compilation, SwiftPM Swift Testing suites (66 tests across 9 suites), standalone `TestRunner` (58 tests + `< 10 ms` SQLite benchmark), and `OpenRing.xcodeproj` validation.
2. **Part 2 — End-to-End Virtual Ring Validation (`MockRunner` on macOS + OpenRing on iPhone):** Full BLE discovery, pre-paired hex key import, factory-reset `0x24` key provisioning, Keychain persistence, MTU-chunked `0x10` sync, Readiness/Sleep/Recovery UI verification, diagnostic log & raw tag inspection, and CSV/JSON export.
3. **Part 3 — Physical Oura Ring Gen 3 Hardware Triage (iPhone):** Real-hardware BLE discovery, authentication, paginated history sync, battery/firmware readouts, timestamp alignment, and raw firmware event tag capture to scope Phase 8.
4. **Part 4 — Triage Reporting Template:** Copy-pasteable report template to record test outcomes, observed `.raw` firmware tags, and diagnostic logs for Phase 8.

See [Implementation Plan.md](Implementation%20Plan.md) for the T1–T5 engineering scope and [README.md](README.md) for project architecture details.

---

## 1. Overview & Scope (`v0.1-testable`)

### What This Guide Validates (T1–T5)
- **T1 (Green Builds & Honest Tests):** Clean Swift 6 (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`) compilation across all 5 library targets, 2 executables, and 5 Swift Testing targets; `OpenRing.xcodeproj` builds and deploys to iPhone without a `.gguf` model file.
- **T2 (End-to-End BLE, Dual Key Flows & Diagnostics):** `BLEEngine.start()` on launch, 15-second scan timeout, discovered ring picker with RSSI, AES-128-ECB-PKCS#7 challenge-response auth (`0x2F`), pre-paired 16-byte hex import, factory-reset `0x24` key provisioning, Keychain persistence (`KeychainAuthKeyStore`), local timezone clock sync (`0x12`), paginated `0x10` sync, battery (`0x0C` / GATT `0x180F`) and firmware (`0x08` / GATT `0x180A`) readouts, MTU-chunked `OuraRingMock`, and the in-app Local Diagnostics & Raw Event Tag Inspector.
- **T3 (Sync, Evaluation & UI Bindings):** `0x42` time-sync decisecond-to-Unix timestamp anchoring (with host wall-clock fallback — never 1970/1975), 4-stage-per-byte hardware sleep stage unpacking (`0x4B`/`0x4E`/`0x5A`), transactional SQLite WAL batching, rolling 14-day thermal EMA baseline, daily AI isolation (never copying yesterday's coaching onto today), reactive `SyncCoordinator.syncCompletions` UI auto-refresh, and live Readiness vitals + hardware Hypnogram rendering.
- **T4 (Honest Simulated AI & Safe Lifecycle):** Explicit simulated AI labeling (`MockInferenceBackend`, model tag `simulated-mock-v0.1`), zero inaccurate `"Llama-3.2-3B INT4"` / `"Apple Metal GPU"` claims, `isBusy` error recovery, date-matched SQLite persistence before stream termination, and `@Environment(\.scenePhase)` + memory warning lifecycle hooks.
- **T5 (Hardware & Mock Triage):** Repeatable verification against `MockRunner` and physical Oura Ring Gen 3 hardware to inventory firmware tags and BLE/sync edge cases.

> [!IMPORTANT]
> ### What Is Intentionally Deferred (Not a Bug in `v0.1-testable`)
> Do **not** file defects for the following items — they are explicitly out of scope for `v0.1-testable` and scheduled for later phases:
> - **Real On-Device LLM (`llama.cpp` + Metal GPU + GGUF) — Deferred to Phase 6B:** `v0.1-testable` intentionally runs `MockInferenceBackend` (`simulated-mock-v0.1`) and displays `"Simulated AI (Mock Backend — On-Device llama.cpp Deferred)"` in the UI. No `.gguf` file is bundled or required.
> - **Production Hardening — Deferred to Phase 8:** Background BLE `willRestoreState` reconnection/sync, pointer-safe ring flash ACK protocol, SQLite encryption at rest (`NSFileProtectionComplete` / SQLCipher), and formal App Store / `.entitlements` network sandbox verification (`Settings` honestly states `"Offline-First Architecture (No Network APIs in Code; Sandbox Audit Pending Phase 8)"`).
> - **Unimplemented Firmware Decoders — Deferred to Phase 8 (Pending Part 3 Captures):** IBI (`0x44`, `0x60`), SpO2 (`0x6F`, `0x70`), sleep summaries (`0x49`, `0x4C`, `0x4F`, `0x58`), and true 3-axis/MAD motion layout refinement (`0x47`, `0x6B`, `0x72`). Seeing these tags marked `Unrecognized (.raw)` in the Raw Event Tag Inspector during physical ring testing is **expected** and is the primary data-gathering goal of Part 3.

---

## 2. Prerequisites & Environment Setup

### macOS Host (Required for Parts 1 & 2, and Xcode Deployment)
- **OS:** macOS 14.0+ (Apple Silicon recommended).
- **Toolchain:** Xcode 16+ or Swift 6.0+ Command Line Tools (baseline verified on **Swift 6.4.2**). Confirm with:
  ```bash
  swift --version
  ```
- **Bluetooth (for `MockRunner`):** Enable Bluetooth in macOS Control Center and grant Bluetooth permission to your terminal app (Terminal / iTerm2 / Warp) or Xcode under **System Settings → Privacy & Security → Bluetooth**.

### Physical iPhone (Required for Parts 2 & 3)
- **OS:** iOS 17.0+.
- **Developer Mode:** Enabled under **Settings → Privacy & Security → Developer Mode** (device must reboot after enabling).
- **Code Signing:** Connect iPhone via USB (or Wi-Fi debugging), open [OpenRing.xcodeproj](OpenRing.xcodeproj) in Xcode, select the **OpenRing** target → **Signing & Capabilities**, and choose your Apple Developer Team (and a unique Bundle Identifier if needed).
- **No `.gguf` Model Required:** You do **not** need to run `scripts/download_model.sh` or place any `.gguf` file in `Models/` to build, install, or test `v0.1-testable`.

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
   swiftc -typecheck -swift-version 6 -package-description-version 6.0.0 Package.swift
   ```
2. Build all targets and run the Swift Testing suites:
   ```bash
   swift build
   swift test
   ```

**macOS Santa / Sandbox Caveat & Fallback:**
On managed macOS machines with Google Santa binary allowlisting or restricted clang module caches, `swift test` / `swift package` may be blocked when executing the freshly compiled unsigned `openring-manifest` helper (exit code `137` / `Reason: No matching rule`). If that occurs, verify full Swift 6 compilation of all 5 library targets and `OpenRingApp` using the manual `swiftc -swift-version 6` build steps in [README.md](README.md) (reproduced in TC-AUTO-02 below), and run the 5 test targets directly in Xcode via **`Cmd+U`** on the `OpenRing` scheme (see TC-AUTO-03).

**Expected Results:**
- `Package.swift` typechecks with exit `0`, 0 errors, 0 warnings.
- All **5 library targets** (`OpenRingCore`, `OpenRingStorage`, `OpenRingMock`, `OpenRingAI`, `OpenRingUI`), **2 executables** (`OpenRingApp`, `MockRunner` / product `openring-mock`), and **5 test targets** (`OpenRingCoreTests`, `OpenRingStorageTests`, `OpenRingMockTests`, `OpenRingAITests`, `OpenRingUITests`) compile cleanly under Swift 6 with **0 errors and 0 warnings**.
- **66 Swift Testing tests across 9 suites pass, 0 failed.**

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
- *(If running `Cmd+U`)* All 5 test targets are discovered and pass (**66 tests across 9 suites, 0 failed**).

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
4. Switch to the **Settings** tab (bottom bar: **Readiness**, **Sleep**, **Recovery**, **Settings**).
5. Under **Ring Hardware & Connectivity**, tap **Scan for Oura Ring**.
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
1. Under **Cryptographic Handshake (AES-128)**, tap **Import 16-Byte Hex Key...** (opens the **Import Key** sheet).
2. **Invalid Hex Check:** In **Enter 16-Byte Hexadecimal Key** (`32 hex characters (e.g. 01020304...)`), enter `1234abcd` (too short) and tap **Save Key to BLE Engine & Keychain**. Dismiss the alert.
3. Repeat with 32 non-hex characters (`zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz`) and tap **Save Key to BLE Engine & Keychain**. Dismiss the alert.
4. **Valid Hex Import:** Clear the field, enter the exact 32-character mock key:
   ```text
   0102030405060708090a0b0c0d0e0f10
   ```
   Tap **Save Key to BLE Engine & Keychain**.
5. Dismiss the confirmation alert and verify **Active 16-Byte Secret Key** displays `0102030405060708090a0b0c0d0e0f10`.
6. Under **Ring Hardware & Connectivity**, tap **Scan for Oura Ring**, then tap **Connect** next to **`Oura Ring Gen3 Mock`**.
7. Once authenticated, tap **Read Battery (0x0C) & Firmware (0x08)**.

**Expected Results:**
- Both invalid inputs are rejected with the alert: `Invalid key: must be exactly 32 hex characters (16 bytes).` and the sheet stays open.
- Valid key import shows alert: `16-byte cryptographic key imported successfully and saved to Keychain.` and closes the sheet.
- After tapping **Connect**, **Status** transitions `Connecting...` → `Discovering...` → `Authenticating...` → **`Connected (Authenticated)`**, and **Selected Ring** displays **`Oura Ring Gen3 Mock`**.
- `MockRunner` terminal logs:
  - `Central <UUID> subscribed to 98ED0003-...`
  - `Generated 15-byte challenge nonce. Emitting notify challenge (0x2F/0x2C)...`
  - `Handshake SUCCESS! Auth result: 0x00 (authenticated=true)`
  - `TimeSync (0x12) acknowledged: hostUnix=... (...), tz=<N> half-hours (UTC±HH:MM)` matching your iPhone's local timezone offset.
- After tapping **Read Battery (0x0C) & Firmware (0x08)**, **Settings** displays:
  - **Ring Battery:** **`87%`**
  - **Firmware:** **`3.0.1`**

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-MOCK-03: MTU-Chunked History Sync (`0x10`) & Auto-Refresh Across All Tabs
**Preconditions:** TC-MOCK-02 passed; ring status is `Connected (Authenticated)`.

**Steps:**
1. In **Settings → Ring Hardware & Connectivity**, tap **Sync History (0x10)**.
2. Observe the `MockRunner` terminal output while the stream drains.
3. Wait 1–2 seconds for the sync debounce flush to complete and observe **Last Sync** and **Data Sovereignty & Local Storage** in **Settings**.
4. Without pulling to refresh, tap through the **Readiness**, **Sleep**, and **Recovery** tabs.

**Expected Results:**
- `MockRunner` logs:
  - `Received GetEvents (0x10) from authenticated central (startTimestamp=0). Streaming <N> bytes in MTU-safe chunks...`
  - `Enqueued <N> bytes as <K> MTU chunks (mtu=<negotiatedMTU>, ...)`
  - `Drained <K> notification chunks cleanly (queue empty).`
- **Settings → Last Sync** updates to **`190 events synced (YYYY-MM-DD)`**, where `YYYY-MM-DD` is **today's local date** (confirm it is **NOT** `1970-01-01` or `1975-06-XX`).
- **Settings → Data Sovereignty & Local Storage** auto-updates to:
  - **Biometric Samples Stored:** `84`
  - **Sleep Episodes Stored:** `1`
  - **Daily Evaluations Stored:** `1`
  - **Database File Size:** `> 0 KB`
- **Readiness**, **Sleep**, and **Recovery** tabs automatically display synced data without manual pull-to-refresh.

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-MOCK-04: Readiness Dashboard Vitals & Telemetry Validation
**Preconditions:** TC-MOCK-03 completed (190-event mock night synced, battery read).

**Steps:**
1. Open the **Readiness** tab.
2. Inspect the top BLE status bar, `Evaluation Date:` label, radial **Readiness** gauge, all four metric cards, and the **Autonomic Balance** card.

**Expected Results:**
- Top status bar shows a green indicator dot, **`Oura Ring Connected`**, and battery badge **`87%`**.
- `Evaluation Date: YYYY-MM-DD` matches **today's local date**.
- Central **Readiness** radial gauge renders a non-zero score (`0–100`) with a tier subtitle (e.g. `Optimal Recovery` / `Good Recovery`).
- All 4 metric cards show real synced values (no zeroed-out placeholders):
  - **Resting HR:** `50 bpm` (lowest HR from mock range `50–57 bpm`) with populated `14d Base:`
  - **HRV (rMSSD):** `~62–63 ms` (average from mock range `57–68 ms`) with populated `14d Base:`
  - **Temperature:** `±X.XX °C` (first synced night initializes the 14-day thermal EMA baseline, so expect `~+0.00 °C`) with `Baseline: 0.00 °C`
  - **Sleep Efficiency:** **`94%`** (79 asleep epochs / 84 total epochs) with `Target: >= 85%`
- **Autonomic Balance** card displays a non-empty descriptive summary.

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
  **`Hardware Hypnogram (Ring Firmware 0x4B/0x4E/0x5A)`** *(must NOT say `Heuristic Sleep Staging (Biometric Fallback)`)*.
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
1. In **Settings → Cryptographic Handshake (AES-128)**, tap **Factory-Reset: Generate & Provision Key (0x24)**.
2. Dismiss the confirmation alert and record the new 32-character hex key shown under **Active 16-Byte Secret Key**.
3. Check the `MockRunner` terminal output to verify the new key was received and activated.
4. Tap **Disconnect Ring**.
5. **Force-quit** OpenRing from the iOS App Switcher (keep `MockRunner` running so it retains the newly provisioned key in memory).
6. Relaunch OpenRing and open the **Settings** tab.
7. Confirm **Active 16-Byte Secret Key** matches the newly provisioned key from Step 2.
8. Tap **Scan for Oura Ring** → **Connect** next to **`Oura Ring Gen3 Mock`**.

**Expected Results:**
- Alert reads: `Provisioned 16-byte key to ring via Packet 0x24 and saved to Keychain.`
- `MockRunner` logs:
  `[OuraRingMock] Provisioned new 16-byte AES-128 auth key (0x24): <exact 32-char hex shown in iOS Settings>`
- After force-quit and relaunch, **Active 16-Byte Secret Key** still shows the exact newly provisioned key (verifying `KeychainAuthKeyStore` `SecItem*` persistence).
- Reconnecting to `Oura Ring Gen3 Mock` automatically authenticates to **`Connected (Authenticated)`** with `MockRunner` logging `Handshake SUCCESS! Auth result: 0x00 (authenticated=true)` using the Keychain-persisted key.

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-MOCK-08: Diagnostic Logs, Raw Event Tag Inspector & CSV/JSON Data Export
**Preconditions:** TC-MOCK-03 and TC-MOCK-06 completed (telemetry synced and AI synthesis generated).

**Steps:**
1. In **Settings → Diagnostics & Hardware Triage**, tap **View Local Diagnostic Logs & Raw Packets** (opens **Local Diagnostics** sheet).
2. On the **Subsystem Logs** tab:
   - Tap through the filter pills: **All**, **BLEEngine**, **SyncCoordinator**, **DatabaseService**, **LLMInferenceService**, **OpenRingApp**.
   - Tap **Copy Logs** (verify label toggles to **Copied**) and tap **Share** to verify the iOS share sheet opens.
3. Switch the segmented picker at the top to **Raw Event Tag Inspector**.
4. Inspect **Observed Packet Tags** and **Recent Raw Packets**.
5. Tap **Done** to dismiss **Local Diagnostics**.
6. In **Settings → Data Sovereignty & Local Storage**, verify the offline posture card text and **Local Database Engine**.
7. In **Settings → Data Portability & Raw Export**:
   - Tap **Export Biometric Samples (CSV)** → inspect the preview and tap **Share / Save CSV** → tap **Done**.
   - Tap **Export Daily Evaluations (JSON)** → inspect the preview and tap **Share / Save JSON** → tap **Done**.

**Expected Results:**
- **Subsystem Logs** contains timestamped entries across subsystems:
  - `BLEEngine`: scanning, connection, auth `0x00`, `0x12` clock sync, `0x0C`/`0x08` telemetry, `0x10` pagination.
  - `SyncCoordinator`: `0x42` time-sync anchor mapping and batch SQLite commit.
  - `DatabaseService`: WAL initialization/migrations.
  - `LLMInferenceService`: simulated synthesis start/completion.
  - `OpenRingApp`: launch Keychain load and `v0.1-testable` initialization.
- **Raw Event Tag Inspector** displays **`Observed Packet Tags (4)`**, all with green **`Recognized`** badges and counts proportional to sync runs (for 1 sync):
  - `0x42` `time_sync` — `1x`
  - `0x46` `temp_event` — `84x`
  - `0x4B` `sleep_phase_info` — `21x`
  - `0x5D` `hrv_event` — `84x`
- **Recent Raw Packets** lists packet tags, sequence numbers, current dates/times, and hex payloads.
- **Data Sovereignty & Local Storage** shows headline `Offline-First Architecture`, detail `Offline-First Architecture (No Network APIs in Code; Sandbox Audit Pending Phase 8)`, and engine `SQLite 3 (WAL Mode)`.
- **CSV export** starts with `timestamp_ms,heart_rate_bpm,rmssd_ms,motion_intensity,signal_quality` followed by 84 rows with current epoch-ms timestamps (`17...`, not `1970`/`1975`), and **Share / Save CSV** opens the iOS share sheet.
- **JSON export** is pretty-printed JSON containing today's `"evaluationDate"`, `"readinessScore"`, `"sleepScore"`, `"temperatureBaseline"`, and `"aiModelTag" : "simulated-mock-v0.1"`, and **Share / Save JSON** opens the iOS share sheet.

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-MOCK-09: Disconnect, Auth Error Recovery & Background/Foreground `scenePhase` Gate
**Preconditions:** `MockRunner` is running; OpenRing is connected to `Oura Ring Gen3 Mock`.

**Steps:**
1. **Clean Disconnect:** In **Settings**, tap **Disconnect Ring**. Verify UI state and `MockRunner` logs.
2. **Wrong Key Auth Failure:** Under **Cryptographic Handshake (AES-128)**, tap **Generate Random 16-Byte Key** (do **NOT** tap Provision `0x24`). Dismiss the alert.
3. Tap **Scan for Oura Ring** → **Connect** to `Oura Ring Gen3 Mock`. Observe the auth failure in **Settings** and `MockRunner`.
4. Tap **Disconnect Ring**. *(Optional: Re-import `MockRunner`'s active key afterward to leave the app paired.)*
5. **Background/Foreground `scenePhase` Gate:** Swipe up to send OpenRing to the background for 3 seconds, then return OpenRing to the foreground.
6. Open **Settings → View Local Diagnostic Logs & Raw Packets**, filter by **OpenRingApp** and **LLMInferenceService**.

**Expected Results:**
- After **Disconnect Ring**, Settings **Status** becomes `Disconnected`, **Sync History (0x10)** and **Read Battery (0x0C) & Firmware (0x08)** become disabled, **Readiness** banner reads `Ring Disconnected`, and `MockRunner` logs `Central ... unsubscribed ... Reset authentication state.`
- Connecting with a mismatched key causes `MockRunner` to log `Handshake FAILED: Nonce mismatch (check active AES-128 key)` and Settings **Status** to display `Error: Authentication failed with code: ...` without crashing or hanging; **Sync History (0x10)** remains disabled.
- Returning from background logs `ScenePhase changed to inactive (isForeground=false)` / `ScenePhase changed to background (isForeground=false)` and `ScenePhase changed to active (isForeground=true)` under `OpenRingApp` (and foreground state updates under `LLMInferenceService`), confirming the Jetsam foreground gate is wired.

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

## 5. Part 3 — Physical Oura Ring Gen 3 Hardware Triage (iPhone)

> [!NOTE]
> **Goal of Part 3:** Validate what works on real Oura Ring Gen 3 hardware and systematically capture every unknown `.raw` firmware event tag, byte layout, pagination quirk, or timestamp offset to drive Phase 8 decoders and reliability work.
>
> Stop `MockRunner` on macOS before starting Part 3 so it does not appear alongside your physical ring.

### TC-HW-01: Xcode Device Deployment (No `.gguf`) & Physical Ring Discovery
**Preconditions:** `MockRunner` stopped; physical Oura Ring Gen 3 charged and awake (wear it or briefly place on/off charger); iPhone Bluetooth enabled.

**Steps:**
1. Deploy OpenRing to your physical iPhone from [OpenRing.xcodeproj](OpenRing.xcodeproj) via Xcode **`Cmd+R`** (verify no `.gguf` file exists in the workspace).
2. Open **Settings → Ring Hardware & Connectivity** and tap **Scan for Oura Ring**.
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
1. In **Settings → Cryptographic Handshake (AES-128)**, tap **Import 16-Byte Hex Key...**, paste your ring's 32-char hex key, and tap **Save Key to BLE Engine & Keychain**.
2. Tap **Scan for Oura Ring** → tap **Connect** on your physical ring.
3. Open **Settings → View Local Diagnostic Logs & Raw Packets** (`BLEEngine` filter) and verify auth `0x00` and clock sync `0x12`.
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
1. In **Settings → Ring Hardware & Connectivity**, tap **Scan for Oura Ring** → tap **Connect** on your factory-reset ring. *(Initial auth challenge may fail or remain unauthenticated until `0x24` is provisioned — note exact behavior in Part 4.)*
2. Under **Cryptographic Handshake (AES-128)**, tap **Factory-Reset: Generate & Provision Key (0x24)** *(or import/generate a specific key first and tap **Provision Key to Ring (0x24)**)*.
3. Record the newly provisioned 32-char hex key shown in **Active 16-Byte Secret Key**.
4. Open **Local Diagnostics → BLEEngine** and check for `Sent Packet 0x24 key provisioning command` and `Key provisioning response (0x24): status=0x00`.
5. Tap **Disconnect Ring**, **force-quit** OpenRing, relaunch OpenRing, confirm the key persisted in **Active 16-Byte Secret Key**, then **Scan for Oura Ring** → **Connect** to authenticate with the newly provisioned key.

**Expected Results:**
- Packet `0x24` is written and acknowledged (`status=0x00` or logged response).
- Newly provisioned 16-byte key survives force-quit/relaunch in Keychain.
- Subsequent connection completes AES-128 challenge-response auth to **`Connected (Authenticated)`**.

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; - [ ] N/A *(used TC-HW-02A)* &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-HW-03: Paginated History Sync (`0x10`), MTU Stability & Battery / Firmware Readout
**Preconditions:** Physical Oura Ring Gen 3 is `Connected (Authenticated)` (preferably worn overnight so history events are stored on the ring).

**Steps:**
1. In **Settings → Ring Hardware & Connectivity**, tap **Read Battery (0x0C) & Firmware (0x08)**.
2. Verify **Ring Battery** and **Firmware** appear in **Settings** (and battery appears in **Readiness**).
3. Tap **Sync History (0x10)** and wait until syncing settles (watch **Last Sync** update and give pagination a few seconds to complete).
4. Open **Settings → View Local Diagnostic Logs & Raw Packets** (`BLEEngine` and `SyncCoordinator` filters) and inspect:
   - Whether battery/firmware came from Oura opcodes (`0x0C`/`0x08`) or standard GATT (`0x2A19` / `0x2A26`).
   - How many `0x10` pages were requested (`History sync page X/32...`), total events received, and whether any MTU truncation, frame parse warnings, or pagination timeouts occurred.

**Expected Results:**
- Battery % and firmware version display accurately (matching your ring's known charge and firmware).
- `0x10` drains available history events across pages without crashing or hanging; **Last Sync** updates with event count and date.
- Any pagination stalls, unexpected `0x10` status bytes, or disconnects are captured in `[BLEEngine]` logs and recorded in Part 4.

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

### TC-HW-04: Raw Event Tag Inventory & Unknown Payload Capture (Critical Discovery)
**Preconditions:** TC-HW-03 completed with events synced from the physical ring.

**Steps:**
1. Open **Settings → View Local Diagnostic Logs & Raw Packets**.
2. Switch the segmented picker to **Raw Event Tag Inspector**.
3. Scroll through every entry under **Observed Packet Tags** and **Recent Raw Packets**.
4. Compare all observed tags against the reference table below and record counts + hex previews in the Part 4 Triage Template.
5. Switch back to **Subsystem Logs**, select **All**, and tap **Share** to save a full local copy of the diagnostic log for Phase 8 analysis.

#### Reference Table: Currently Recognized vs Target `.raw` Tags (`RawTagSummary`)

| Hex Tag | Inspector Name | Current Status | Notes / What to Capture on Gen 3 |
| :--- | :--- | :--- | :--- |
| `0x41` | `ring_start` | **Recognized** | Boot reason & firmware version |
| `0x42` | `time_sync` | **Recognized** | 8B payload (`ringDeciseconds` + `unixSeconds`) — verify anchor accuracy |
| `0x46`, `0x69`, `0x75` | `temp_event`, `temp_period`, `sleep_temp` | **Recognized** | Series of `i16` LE centi-°C — verify actual values are realistic (~30–38 °C) |
| `0x4B`, `0x4E`, `0x5A` | `sleep_phase_info`, `sleep_phase_details`, `sleep_phase_data` | **Recognized** | 2-bit hypnogram stages (4/byte) — confirm which tag(s) Gen 3 emits |
| `0x5D` | `hrv_event` | **Recognized** | `(avgHR: u8, avgRMSSD: u8)` pairs |
| `0x80` | `green_ibi_quality` | **Recognized** | Packed IBI ms + quality bits |
| `0x47`, `0x6B`, `0x72` | `motion_event`, `motion_period`, `sleep_acm_period` | **Recognized (Layout Triage)** | Currently decoded byte-by-byte (`0..255`); capture hex payloads to verify true 3-axis/MAD layout for Phase 8 |
| `0x44`, `0x60` | `ibi_event (raw)`, `ibi_and_amplitude (raw)` | **Unrecognized (`.raw`)** | **Phase 8 target:** capture payload length & sample hex |
| `0x6F`, `0x70` | `spo2_event (raw)`, `spo2_event_alt (raw)` | **Unrecognized (`.raw`)** | **Phase 8 target:** capture payload length & sample hex |
| `0x49`, `0x4C`, `0x4F`, `0x58` | `sleep_summary_1..4 (raw)` | **Unrecognized (`.raw`)** | **Phase 8 target:** capture bedtime, stage durations & lowest HR bytes |
| Any other `0xXX` | `unknown_0xXX` | **Unrecognized (`.raw`)** | Record tag, count, and full hex preview for Phase 8 |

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
   - Check whether the indicator shows **`Hardware Hypnogram (Ring Firmware 0x4B/0x4E/0x5A)`** or fell back to **`Heuristic Sleep Staging (Biometric Fallback)`**.
   - Scrub the start and end of the hypnogram and compare timestamps against your actual bedtime and wake time.
   - Check **Stage Breakdown** total duration and Deep/REM/Light/Awake proportions.
4. Open **Recovery** tab and tap **Synthesize Morning Recovery** to verify simulated coaching generates cleanly on real ring data.

**Expected Results:**
- Dates and sleep start/end timestamps align with your actual local bedtime and wake time (no 1970/1975 dates, no timezone shift).
- Readiness vitals and Sleep stage durations are physiologically plausible; any discrepancy (e.g. missing `0x4B` stages, skewed temperature offset, or timestamp drift) is logged in Part 4 for Phase 8.

- [ ] Pass &nbsp;&nbsp; - [ ] Fail &nbsp;&nbsp; *(Notes: __________________________)*

---

## 6. Part 4 — Hardware & Mock Triage Reporting Template

Copy the template below after completing your test run and fill in observed values, `.raw` firmware tags, and diagnostic log excerpts to feed directly into Phase 8 scoping.

```markdown
# OpenRing v0.1-testable Validation & Hardware Triage Report

## Environment
- **Date:** YYYY-MM-DD
- **macOS Version:** 
- **Xcode / Swift Version:** (e.g. Xcode 16.x / Swift 6.4.2)
- **iPhone Model & iOS Version:** (e.g. iPhone 16 Pro / iOS 18.x)
- **Physical Oura Ring Model & Firmware (Part 3):** (e.g. Gen 3 Horizon / FW X.Y.Z, or N/A)
- **Physical Ring Advertised Name & RSSI:** 
- **Auth Flow Tested on Physical Ring:** [ ] Pre-Paired Hex Import (`TC-HW-02A`)  [ ] Factory-Reset `0x24` (`TC-HW-02B`)

## Test Execution Summary

| Test ID | Description | Status (Pass / Fail / N/A) | Key Metric / Notes |
| :--- | :--- | :---: | :--- |
| TC-AUTO-01 | SwiftPM `swift build` & `swift test` (66 tests / 9 suites) | | |
| TC-AUTO-02 | Standalone `Tests/TestRunner/main.swift` (58 tests, 30d query < 10 ms) | | |
| TC-AUTO-03 | `OpenRing.xcodeproj` lint, scheme XML, iOS build w/o `.gguf` | | |
| TC-MOCK-01 | Bluetooth permission, `MockRunner` discovery, RSSI & 15s timeout | | |
| TC-MOCK-02 | Hex key validation/import, Auth `0x00`, Clock `0x12`, Battery `87%` / FW `3.0.1` | | |
| TC-MOCK-03 | MTU-chunked `0x10` sync (190 events, today's date) & UI auto-refresh | | |
| TC-MOCK-04 | Readiness Dashboard non-zero vitals & live BLE banner | | |
| TC-MOCK-05 | Sleep Architecture hardware hypnogram (84 epochs = 7h 0m) & scrubbing | | |
| TC-MOCK-06 | Recovery Coach simulated AI banner, streaming, persistence & honest labels | | |
| TC-MOCK-07 | Factory-reset `0x24` provisioning & Keychain survival across force-quit | | |
| TC-MOCK-08 | Diagnostic Logs, Raw Event Tag Inspector (4 tags) & CSV/JSON export | | |
| TC-MOCK-09 | Disconnect, wrong-key auth failure & `scenePhase` foreground gate | | |
| TC-HW-01 | Physical iPhone deploy (no `.gguf`) & physical ring discovery | | |
| TC-HW-02A | Physical ring pre-paired hex import, auth & Keychain survival | | |
| TC-HW-02B | Physical ring factory-reset `0x24` provisioning, auth & Keychain survival | | |
| TC-HW-03 | Physical ring `0x10` pagination, MTU stability, battery & firmware | | |
| TC-HW-04 | Physical ring Raw Event Tag Inventory & `.raw` payload capture | | |
| TC-HW-05 | Physical ring `0x42` timestamp alignment & vitals/hypnogram sanity check | | |

## Observed Raw Event Tag Inventory (Physical Ring — `TC-HW-04`)

| Tag (Hex) | Inspector Name | Recognized vs `.raw` | Count | Sample Hex Preview (from Raw Event Tag Inspector) | Notes |
| :--- | :--- | :---: | :---: | :--- | :--- |
| `0x42` | `time_sync` | Recognized | | | |
| `0x46` | `temp_event` | Recognized | | | |
| `0x4B` | `sleep_phase_info` | Recognized | | | |
| `0x5D` | `hrv_event` | Recognized | | | |
| `0x47` / `0x6B` / `0x72` | motion tags | Recognized (layout check) | | | |
| `0x44` / `0x60` | IBI tags | `.raw` | | | |
| `0x6F` / `0x70` | SpO2 tags | `.raw` | | | |
| `0x49` / `0x4C` / `0x4F` / `0x58` | sleep summary tags | `.raw` | | | |
| `0x__` | `unknown_0x__` | `.raw` | | | |

## Diagnostic Log Excerpts (`[BLEEngine]` / `[SyncCoordinator]` / `[DatabaseService]` / `[LLMInferenceService]`)
```text
<Paste exported entries from Settings -> View Local Diagnostic Logs & Raw Packets -> Share / Copy Logs>
```

## Discrepancies & Phase 8 Action Items
- **BLE / Pagination / MTU Issues:**
- **Timestamp Anchor / Timezone Drift (`0x42` vs Actual Bedtime/Wake):**
- **Vitals / Hypnogram Discrepancies (vs Actual / Oura App):**
- **New Firmware Decoders Needed for Phase 8:**
```
