# Testing & Verification Guide

OpenRing ships with **144 Swift Testing tests across 5 SwiftPM test targets (9 suites)** plus a **58-test standalone `TestRunner`** — all hermetic, zero-network, and Keychain-isolated (`InMemoryAuthKeyStore`). Every build and test suite compiles and passes with **0 errors and 0 warnings** on **both** Apple Command Line Tools (`Swift 6.1.2` / Xcode 16) and Xcode 27.3 (`Swift 6.4.4`).

This guide covers automated tests, virtual BLE mock testing (`MockRunner`), CI verification, and physical iPhone + Oura Ring Gen 3 sideloading & pairing.

---

## Prerequisites

* macOS 14.0+
* Swift 6.0+ (**verified on Apple CLT Swift `6.1.2` and Xcode 27.3 / Swift `6.4.4`**)
* **No `.gguf` download required** to build, test, or deploy OpenRing on macOS or iOS.

---

## Automated Test Suite Overview (`v0.3.3`)

| Target / Runner | Suites | Tests | Coverage Highlights |
| :--- | :-: | :-: | :--- |
| [`OpenRingCoreTests`](../Tests/OpenRingCoreTests) | 5 | **64** | Packet framing, FIFO BLE notification pump & GATT error handling, AES-128-ECB PKCS#7, `0x5A` MSB-first 30s & `0x76` bedtime decoding, `0x58` 7-byte sleep contributors, `0x6A`/`0x72`/`0x60`/`0x75`, adjacent-pair rMSSD, `DEC-024` `ScoreTier`/`SleepContributors`/`ReadinessContributors`/`updateEMA60d` |
| [`OpenRingMockTests`](../Tests/OpenRingMockTests) | 1 | **10** | MTU-chunked FIFO notifications, odd Gen 3 response opcodes (`0x0D`/`0x09`/`0x11`/`0x13`/`0x25`), today-anchored `0x42` stream, 4-stage packing |
| [`OpenRingStorageTests`](../Tests/OpenRingStorageTests) | 1 | **36** | SQLite WAL `v1`/`v2`/`v3`/`v4_dec024_scoring_v2` migrations, contributor JSON persistence, Recovery Index hammock vs. downward-slope, 14d vs. 60d EMA cascade, `0x58` metadata, `0x5A`+`0x76` bedtime-anchored hypnograms, `0x80` `|diff| <= 300 ms` filter, lossless reprocess, 30-day query benchmark (`< 1 ms`) |
| [`OpenRingAITests`](../Tests/OpenRingAITests) | 1 | **11** | Foreground Jetsam gate, `isBusy` throw/cancel recovery, `DEC-024` prompt enrichment & `v4` column preservation on AI commit |
| [`OpenRingUITests`](../Tests/OpenRingUITests) | 1 | **23** | `OpenRingVersion` (`0.3.3` / `v0.3.3`), `TrendRange` date domains (`7d`/`14d`/`30d`), all-4-stage sleep percentages, `OvernightDataSource` (`Raw Sensors` vs. `Ring Burst`), `ScoreTier` & contributor ViewModel hydration, unified sync+battery, `.txt` Raw Inspector export, `°F`/`°C` |
| **SwiftPM Total (`swift test`)** | **9** | **144** | **0 errors, 0 warnings** on Swift `6.1.2` & Swift `6.4.4` |
| [`TestRunner`](../Tests/TestRunner/main.swift) | 11 sections | **58** | Consolidated end-to-end Swift 6 runner (`expect()`/`fail()`, `DEC-024` contributors & `ScoreTier`, `InMemoryAuthKeyStore`) |

---

## 1. Run SwiftPM Tests (`swift test` — 144 Tests)

Run the full Swift Testing suite from the repository root:

```bash
swift test
```

### Dual-Toolchain Verification (Swift `6.1.2` & Swift `6.4.4`)

```bash
# Default toolchain (e.g. Apple CLT Swift 6.1.2)
swift --version
swift test

# Xcode toolchain (e.g. Xcode 27.3 / Swift 6.4.4)
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift --version
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test
```

You can also run all 5 SwiftPM test targets inside Xcode (`Cmd+U`) using [`OpenRing.xcodeproj`](../OpenRing.xcodeproj).

---

## 2. Run Standalone Consolidated `TestRunner` (58 Tests)

The standalone [`Tests/TestRunner/main.swift`](../Tests/TestRunner/main.swift) exercises every module sequentially via direct `swiftc` compilation (useful for verifying zero-dependency builds outside SwiftPM):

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

Expected summary: `Test Results: 58 Passed, 0 Failed` with 30-day SQLite WAL query (8,640 samples) completing in `< 1 ms` (`~0.72–0.88 ms`, budget `< 10.0 ms`).

---

## 3. Run the Virtual BLE Ring Peripheral (`MockRunner`)

Advertise your Mac as an Oura Ring Gen 3 (`Oura Ring Gen3 Mock`, default AES-128 key `0102030405060708090a0b0c0d0e0f10`) to test BLE discovery, authentication, `0x24` provisioning, MTU-chunked `0x10`→`0x11` paginated sync, and battery/firmware telemetry without physical hardware:

```bash
# Build CLI executable (after building OpenRingCore & OpenRingMock above, or via `swift run openring-mock`)
swiftc -swift-version 6 -module-cache-path .build/cache -I .build -L .build \
  -lOpenRingCore -lOpenRingMock Sources/MockRunner/main.swift \
  -o .build/openring-mock

# Launch virtual peripheral
DYLD_LIBRARY_PATH=.build .build/openring-mock
```

---

## 4. Continuous Integration & Project Hygiene

GitHub Actions CI ([`.github/workflows/ci.yml`](../.github/workflows/ci.yml)) runs on `macos-15` for every push and PR:
1. **Repo Hygiene Guards:** Rejects committed personal `DEVELOPMENT_TEAM` values, `*.gguf` model weights, and `*.pkg` installers.
2. **Manifest & Project Lint:** Validates [`Package.swift`](../Package.swift), [`Sources/OpenRingApp/Info.plist`](../Sources/OpenRingApp/Info.plist), `OpenRing.xcodeproj/project.pbxproj` (`plutil -lint`), and `OpenRing.xcscheme` (`xmllint --noout`).
3. **Full Swift Testing Suite:** Executes `swift test` (**144/144**).
4. **iOS Simulator Build:** Runs `xcodebuild` (`CODE_SIGNING_ALLOWED=NO`) to verify clean iOS app compilation.

---

## 5. Physical iPhone Sideload & Oura Ring Gen 3 Pairing

### 5.1 Build & Deploy to iPhone (Xcode Sideload)
1. **Enable iOS Developer Mode:** On your iPhone, go to **Settings → Privacy & Security → Developer Mode**, toggle it ON, and restart if prompted.
2. **Sign & Run in Xcode:** Open [`OpenRing.xcodeproj`](../OpenRing.xcodeproj), select the **`OpenRing`** target → **Signing & Capabilities**, check **Automatically manage signing**, and select your Apple ID / Personal Team *(keep personal `DEVELOPMENT_TEAM` changes uncommitted; CI rejects committed team IDs)*.
3. Connect your iPhone via USB, select it as the run destination, and press **`Cmd+R`**. **No `.gguf` download is required** to build or launch `v0.3.3`. *(If prompted on first launch, trust your developer certificate under iPhone **Settings → General → VPN & Device Management**.)*

### 5.2 Re-Pairing a Ring Previously Used with the Official Oura App
If your Gen 3 ring is still bonded to the official Oura app, iOS CoreBluetooth can reject reads/writes with **`CBError 14` (`peerRemovedPairingInformation`)** or auth failures (`inFactoryReset`):
1. Open the official Oura app → **Ring Settings → Factory Reset** (back up any data you care about first), then force-quit or uninstall the official Oura app so it does not auto-reconnect in the background.
2. On your iPhone, open **Settings → Bluetooth**, tap the **`(i)`** icon next to your Oura Ring, and tap **Forget This Device**.
3. Place the ring on its USB charger for 10–15 seconds until its LED shows it is awake and advertising.

### 5.3 Pairing, Key Provisioning & First Sync
* **First-Run Wizard or Ring Connection:** Walk through the 3-step **`PairingOnboardingSheet`** on first launch, or open **Tab 4: Settings → My Oura Ring → Ring Connection** (`RingConnectionView`) anytime (which also exposes **Pairing & Setup Guide...**).
* **Factory-Reset / Unbonded Ring (`0x24` Provisioning):**
  1. Keep the ring on its charger, open **Settings → My Oura Ring → Ring Connection**, tap **Scan for Oura Ring**, and tap **Connect** next to your ring.
  2. Navigate to **Settings → Advanced Options → Cryptographic Handshake (AES-128)** and tap **Factory-Reset: Generate & Provision Key (0x24)**. OpenRing writes a fresh 16-byte key (`0x24` → `0x25` ACK), saves it to Apple Keychain, and automatically completes `0x2F/0x2B` authentication.
* **Pre-Paired Ring (Existing Key):** Under **Settings → Advanced Options → Cryptographic Handshake (AES-128)**, tap **Import 16-Byte Hex Key...**, paste your 32-character hex key, save it to Keychain, then connect from **Settings → My Oura Ring → Ring Connection**.
* **Automatic & On-Demand Sync:** Once authenticated, `autoSyncOnConnect` automatically reads battery (`0x0C`→`0x0D`), firmware (`0x08`→`0x09`), and incremental history (`0x10`→`0x11` with live **`Syncing XX%`** progress). You can also trigger unified `syncDataAndTelemetry()` anytime from the **Readiness** Sync pill or **Ring Connection → Sync History (0x10)**.

### 5.4 Offline Diagnostics & Raw Tag Inspection
Open **Settings → Advanced Options → Diagnostics → View Local Diagnostic Logs & Raw Packets** to troubleshoot BLE connections or inspect firmware payloads completely offline:
* **Subsystem Logs:** Filter timestamped entries by `BLEEngine`, `SyncCoordinator`, `DatabaseService`, `LLMInferenceService`, or `OpenRingApp`, with one-tap **Copy Logs** / **Share**.
* **Raw Event Tag Inspector:** Lists every observed firmware packet tag (decoded vs. `.raw` archival tags) with counts and **Copy Report** / **Share** (`.txt`) export for hardware triage.
