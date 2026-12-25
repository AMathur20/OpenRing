# Testing & Verification Guide

OpenRing ships with **234 Swift Testing tests across 5 SwiftPM test targets (9 suites)** plus a **58-test standalone `TestRunner`** — all hermetic, zero-network, and Keychain-isolated (`InMemoryAuthKeyStore`). Every build and test suite compiles and passes with **0 errors and 0 warnings** on **both** Apple Command Line Tools (`Swift 6.1.2` / Xcode 16) and Xcode 27.3 (`Swift 6.4.4`).

This guide covers automated tests, virtual BLE mock testing (`MockRunner`), local project hygiene verification, and physical iPhone + Oura Ring Gen 3 sideloading & pairing.

---

## Prerequisites

* macOS 14.0+
* Swift 6.0+ (**verified on Apple CLT Swift `6.1.2` and Xcode 27.3 / Swift `6.4.4`**)
* **No `.gguf` download required** to build, test, or deploy OpenRing on macOS or iOS (`swift test` resolves the official `ggml-org/llama.cpp` `b13556` `llama.xcframework` binary target once via SwiftPM; the runtime ships `ios-arm64` + `macos-arm64_x86_64` slices, so Xcode app runs target a **physical iPhone `ios-arm64`** or macOS).

---

## Automated Test Suite Overview (`v1.0`)

| Target / Runner | Suites | Tests | Coverage Highlights |
| :--- | :-: | :-: | :--- |
| [`OpenRingCoreTests`](../Tests/OpenRingCoreTests) | 5 | **91** | `DEC-034` `willRestoreState` restoration across `.connected`/`.connecting`/`.disconnected`, bounded `< 30 s` deadline & cursor preservation; `DEC-033` multi-sample `0x6F`/`0x70` SpO2, `0x77` DC, `0x6C`, `0x43`/`0x45`/`0x61`, `0x4A`/`0x5C`/`0x6D`, `computeSpO2Summary` & stillness-gated `computeDaytimeStress`, `queryAllFeatureStatuses` & `setFeatureMode`; `DEC-032` `0x73`/`0x74`, `EhrSpectralTracker`, 5-zone Tanaka & Karvonen kcal DSP, `0x22` probe & live stream; `DEC-030` 5/5 exact `0x58` → `0x4C` Sleep Score parity; `0x50`/`0x47`/`0x6B` activity DSP; framing, FIFO BLE pump, `0x25`-gated `provisionAuthKey`, `0x0D` charging, AES-128-ECB, `0x5A`+`0x76`, `0x6A`/`0x72`/`0x60`/`0x75`, adjacent-pair rMSSD |
| [`OpenRingMockTests`](../Tests/OpenRingMockTests) | 1 | **12** | `OuraRingMock` 5-feature tracking + synthetic `0x6F` SpO2 emission when `0x04` enabled, live `0x22 → 0x73` micro-poll workout streaming, MTU-chunked FIFO notifications, odd Gen 3 opcodes (`0x0D`/`0x09`/`0x11`/`0x13`/`0x25`), today-anchored `0x42` stream, 4-stage packing |
| [`OpenRingStorageTests`](../Tests/OpenRingStorageTests) | 1 | **56** | `DEC-034` native Apple SQLite Data Protection flags, `protectionLevel` metadata, and **100,000-sample on-disk WAL scale benchmark** (`< 250 MB/yr`, `< 50 ms` 30d range query); SQLite WAL `v1`–`v10_spo2_and_stress` (`spo2_samples`, `RawTagSummary` promotions & `0x7E`/`0x7F` labeling, single-pass `fetchDaytimeStressSummary`/`Summaries`, `rawReprocessVersion = 10` workout isolation); `v9_workout_sessions`; `v8_sleep_firmware_calibration`; `v7_activity_steps`; `≥ 3h` primary & Ring Burst priority, `0x6A` resp rate inheritance, persistent `0x42` anchor |
| [`OpenRingAITests`](../Tests/OpenRingAITests) | 1 | **27** | Linked with real `llama.xcframework` `b13556`; `DEC-033` compact `SpO2:` & `Yesterday Stress:` prompt lines, byte-identical `DEC-031` `systemPromptPrefix`, and automated `DEC-005` clinical-term denylist; `DEC-032` workout prompt context & `setWorkoutActive(true)` preload suppression; `DEC-031` morning preload, KV-cache pre-warm & 3-step `Load`/`Prefill`/`Decode` metrics; `EdgeModelCatalog`, `ModelDownloadManager` SHA-256, Qwen3 `/no_think`, dynamic Mock fallback |
| [`OpenRingUITests`](../Tests/OpenRingUITests) | 1 | **48** | `DEC-034` `OpenRingVersion` (`1.0.0` / `v1.0`), `zeroNetworkVerified == true`, automated static **Zero-Telemetry Biometric Air-Gap + `DEC-014` GPLv3 audit** across all `Sources/`; `DashboardViewModel` daytime stress & multi-day trends, `SleepViewModel` overnight SpO2 hydration, `SettingsViewModel` `0x04` SpO2 toggle & SpO2/Stress CSV/JSON exports, 5-tab order, `HeartRateZonePreference`, `WorkoutViewModel` lifecycle/recovery/delete, `DateNavigationHeader` mini calendar, `DistanceUnit` & `DailyStepGoalPreference`, Ring Charging, Active Model dropdown |
| **SwiftPM Total (`swift test`)** | **9** | **234** | **0 errors, 0 warnings** on Swift `6.1.2` & Swift `6.4.4` |
| [`TestRunner`](../Tests/TestRunner/main.swift) | 11 sections | **58** | Consolidated end-to-end Swift 6 runner (`expect()`/`fail()`, Qwen3 `/no_think` & `.llama3` prompts, `DEC-024` contributors & `ScoreTier`, `InMemoryAuthKeyStore`) |

---

## 1. Run SwiftPM Tests (`swift test` — 234 Tests)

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

## 4. Local Verification & Project Hygiene

Before tagging a release or pushing changes, run OpenRing's local verification and repository hygiene checks on macOS:
1. **Repo Hygiene Guards:** Keep personal `DEVELOPMENT_TEAM` values, `*.gguf` model weights, and `*.pkg` installers out of git commits.
2. **Manifest & Project Lint:**
   ```bash
   swift package dump-package > /dev/null
   plutil -lint Sources/OpenRingApp/Info.plist
   plutil -lint OpenRing.xcodeproj/project.pbxproj
   xmllint --noout OpenRing.xcodeproj/xcshareddata/xcschemes/OpenRing.xcscheme
   bash -n scripts/download_model.sh
   ```
3. **Full Dual-Toolchain Swift Testing Suite:** Execute `swift test` (**219/219**, linking `llama.xcframework` `b13556`) on both Apple CLT Swift `6.1.2` and Xcode 27.3 / Swift `6.4.4`, plus standalone `Tests/TestRunner/main.swift` (**58/58**).
4. **iOS Device Build (`ios-arm64`):**
   ```bash
   xcodebuild -project OpenRing.xcodeproj -scheme OpenRing \
     -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
   ```
   *(Matches upstream `ggml-org/llama.cpp` `b13556`'s `ios-arm64` + `macos-arm64_x86_64` slices.)*

---

## 5. Physical iPhone Sideload & Oura Ring Gen 3 Pairing

### 5.1 Build & Deploy to iPhone (Xcode Sideload)
1. **Enable iOS Developer Mode:** On your iPhone, go to **Settings → Privacy & Security → Developer Mode**, toggle it ON, and restart if prompted.
2. **Configure Local Signing & Run in Xcode:** Copy [`Config/LocalSigning.xcconfig.example`](../Config/LocalSigning.xcconfig.example) → `Config/LocalSigning.xcconfig` (gitignored) and set `DEVELOPMENT_TEAM = <YOUR_TEAM_ID>` — or open [`OpenRing.xcodeproj`](../OpenRing.xcodeproj) and select your Apple Team under **Signing & Capabilities**.
3. Connect your physical iPhone (`ios-arm64`) via USB, select it as the run destination, and press **`Cmd+R`**. **No `.gguf` download is required** to build or launch `v1.0` (automatic `MockInferenceBackend` fallback is active until you opt in to downloading a Qwen3 model). *(If prompted on first launch, trust your developer certificate under iPhone **Settings → General → VPN & Device Management**.)*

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

### 5.5 Optional On-Device Qwen3 Edge AI & Performance Verification (`v0.4` – `v0.5`)
1. Open **Settings → Edge AI Engine** (`EdgeAIManagerView`) to inspect your device's physical RAM, live memory footprint (`Now: XXX MB`), and recommended Apache 2.0 tier (**Qwen3 4B Standard ~2.50 GB** for 8 GB+ RAM, or **Qwen3 1.7B Compact ~1.11 GB** for 4–6 GB RAM).
2. Tap **Download** to stream the pinned `.gguf` over HTTPS into `Application Support/openring/models/` (`isExcludedFromBackup = true`) with automatic streaming `CryptoKit.SHA256` verification — confirm the model card updates to green **`SHA-256 Verified`** with the copyable 64-character pinned digest.
3. Swipe or tap to **Tab 3: Recovery** (no app restart needed) — confirm the coaching card displays the emerald **`Metal GPU · Offline`** badge and tap **Generate** to verify streamed synthesis rendered into 3 icon-headed sections (`Autonomic Load`, `Sleep Architecture`, `Actionable Recovery Protocol`) plus the live performance indicator strip (`< 5 s` badge, TTFT, tok/s, peak memory, and live `Now XXX MB` footprint). You can switch between downloaded models or **Simulated AI (Fallback)** anytime via the **Active Model** dropdown (or **Delete** a model) in **Settings → Edge AI Engine**.
