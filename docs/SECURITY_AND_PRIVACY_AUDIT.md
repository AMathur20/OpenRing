# OpenRing `v1.0` Security, Privacy & Zero-Telemetry Audit Report

**Audit Date:** 2026-12-24  
**Target Release:** OpenRing `v1.0` (`1.0.0`, build `18`)  
**Decision Records Verified:** `DEC-005`, `DEC-006` (amended by `DEC-021`), `DEC-007`, `DEC-014`, `DEC-015`, `DEC-021`, `DEC-025`, `DEC-034`

---

## 1. Zero-Telemetry Biometric Air-Gap Verification (`DEC-006` / `DEC-021`)

OpenRing enforces a strict biometric air-gap verified both manually and automatically by [`testV10ZeroTelemetryBiometricAirGapAndLicenseAudit`](../Tests/OpenRingUITests/OpenRingUITests.swift):

| Module | Network APIs (`URLSession` / `NWConnection` / `CFNetwork` / `WKWebView`) | External URLs | Audit Result |
| :--- | :--- | :--- | :---: |
| `OpenRingCore` | **None (0)** | **None (0)** | **PASS** |
| `OpenRingStorage` | **None (0)** | **None (0)** | **PASS** |
| `OpenRingMock` | **None (0)** | **None (0)** | **PASS** |
| `OpenRingUI` | **None (0)** | Informational GitHub repo/release links in `Theme.swift` (opened only by explicit user tap on `Link`) | **PASS** |
| `OpenRingApp` | **None (0)** | **None (0)** | **PASS** |
| `OpenRingAI` | Strictly confined to `URLSessionModelDownloader` in [`ModelDownloadManager.swift`](../Sources/OpenRingAI/Model/ModelDownloadManager.swift) (`URLSessionConfiguration.ephemeral`, zero cookies/cache, explicit user tap only) | Pinned commit-immutable `https://huggingface.co/...` `.gguf` URLs with streaming 1 MB-chunked `CryptoKit.SHA256` verification in [`EdgeModelCatalog.swift`](../Sources/OpenRingAI/Model/EdgeModelCatalog.swift) | **PASS** |

* **Biometric Isolation:** `ModelDownloadManager.swift` does not import `OpenRingStorage` and contains zero references to `DatabaseService`, `BiometricSampleRecord`, `SleepEpisodeRecord`, `DailyEvaluationRecord`, `WorkoutSessionRecord`, `SpO2SampleRecord`, or `TemperatureTelemetryRecord`.
* **No Third-Party Telemetry or Cloud SDKs:** Zero analytics, crash reporters, ad SDKs, or cloud authentication SDKs exist in `Package.swift` or `OpenRing.xcodeproj`. The sole external binary dependency is `ggml-org/llama.cpp` (`b13556` `llama.xcframework`), compiled strictly for local Apple Metal GPU inference.
* **iCloud Backup Exclusion:** Downloaded `.gguf` weights under `Application Support/openring/models/` explicitly set `URLResourceValues.isExcludedFromBackup = true`.

---

## 2. Encryption at Rest & Keychain Hardening (`FR-DAT-01`, `DEC-015`, `DEC-021`)

* **SQLite Database Encryption at Rest ([`DatabaseService.swift`](../Sources/OpenRingStorage/DatabaseService.swift)):**
  * Uses Apple's native hardware-backed AES-256 Data Protection via `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION` in `sqlite3_open_v2` plus `FileProtectionType.completeUntilFirstUserAuthentication` applied to `Application Support/openring/` and to `openring.sqlite`, `openring.sqlite-wal`, and `openring.sqlite-shm` (upgrading pre-`v1.0` databases transparently on startup with zero external encryption dependencies per `DEC-015`).
  * Aligns with Keychain `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` so hardware-encrypted local storage remains safely accessible during iOS locked-screen CoreBluetooth `willRestoreState` background syncs after first unlock, while staying encrypted at rest prior to first unlock.
* **AES-128 Ring Auth Key Storage ([`KeychainAuthKeyStore.swift`](../Sources/OpenRingCore/Crypto/KeychainAuthKeyStore.swift)):**
  * Stored exclusively in Apple Keychain (`kSecClassGenericPassword`, `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) — never written to `UserDefaults`, SQLite, or logs, and never synced via iCloud Keychain.

---

## 3. Background Memory & Scale Compliance (`FR-BLE-02`, `DEC-007`)

* **Background CoreBluetooth `willRestoreState` Budget (`< 30 s`, `30–60 MB` RAM):**
  * [`OpenRingAppDelegate`](../Sources/OpenRingApp/OpenRingApp.swift) detects `UIApplication.LaunchOptionsKey.bluetoothCentrals` launches, initializes `LLMInferenceService` with `isForeground = (UIApplication.shared.applicationState == .active)`, and guards background wakes with a bounded `UIBackgroundTaskIdentifier` + 25-second `BLEEngine` deadline + `checkpointWAL()`.
  * On-device Metal GPU weights (`Qwen3-1.7B` / `Qwen3-4B`) are strictly foreground-only and immediately unloaded on background transitions or `didReceiveMemoryWarningNotification` (`DEC-007`).
* **On-Disk WAL Scale Verification (`100,000` Samples):**
  * Automated test [`testV10NativeEncryptionFlagsAnd100kOnDiskWALScaleBenchmark`](../Tests/OpenRingStorageTests/DatabaseServiceTests.swift) inserts `100,000` 5-minute biometric samples (~1 year) + `3,000` rolling raw packets into an on-disk SQLite WAL file, checkpoints WAL, and verifies total on-disk footprint stays well below `< 250 MB/yr` and 30-day range queries execute in `< 50 ms`.

---

## 4. Non-Diagnostic Wellness Copy & License Hygiene (`DEC-005`, `DEC-014`)

* **Non-Diagnostic Posture (`DEC-005`):**
  * Automated clinical-term denylist tests in [`OpenRingAITests.swift`](../Tests/OpenRingAITests/OpenRingAITests.swift) and [`OpenRingUITests.swift`](../Tests/OpenRingUITests/OpenRingUITests.swift) confirm zero diagnostic/medical claims (`apnea`, `hypoxia`, `desaturation`, `anxiety`, `disorder`, `diagnos*`, `clinical`, `arrhythmia`, etc.) across `PromptBuilder`, `OvernightSpO2Card`, `DaytimeStressCard`, and all tier/state display names.
  * Persistent wellness disclaimer is displayed in [`RecoveryCoachView.swift`](../Sources/OpenRingUI/Views/RecoveryCoachView.swift).
* **Open-Source License (`DEC-014`):**
  * [`LICENSE`](../LICENSE) and [`AboutOpenRingView.swift`](../Sources/OpenRingUI/Views/AboutOpenRingView.swift) carry the GNU GPLv3 license with the Section 7 Mobile Store Distribution Exception and third-party attributions (`Th0rgal/open_oura`, `llama.cpp`, `Qwen3`, Apple Accelerate, Apple SQLite3).
