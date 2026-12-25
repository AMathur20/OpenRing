# OpenRing `v1.0` Release Notes

**Release Tag:** [`v1.0`](https://github.com/AMathur20/OpenRing/releases/tag/v1.0)  
**App Version:** `1.0.0` (Build `18`)  
**Previous Release:** [`v0.9`](RELEASE_v0.9.md) (`1fb8db9`)  
**Decision Record:** [`DEC-034`](../Decisions%20Log.md#dec-034-v10--production-sideload-release-willrestorestate-background-ble-native-apple-sqlite-encryption-zero-egress-audit--branded-packaging)  
**Security & Privacy Audit:** [`SECURITY_AND_PRIVACY_AUDIT.md`](../SECURITY_AND_PRIVACY_AUDIT.md)  

---

## Executive Summary

**OpenRing `v1.0` (`1.0.0`, build `18`, `DEC-034`)** is the first **Production Sideload Release** of OpenRing. Building on `v0.1`–`v0.9`'s complete Oura Ring Gen 3 offline stack (Readiness, Sleep, Live Workouts, Overnight SpO2, Daytime Stress, and Apple Metal GPU Qwen3 coaching), `v1.0` closes the remaining production hardening gates: full CoreBluetooth **`willRestoreState` background BLE sync**, native Apple hardware **AES-256 SQLite Data Protection** + 100,000-sample on-disk WAL scale verification, an automated **Zero-Telemetry Biometric Air-Gap & `DEC-005`/`DEC-014` audit**, a custom **1024×1024 App Icon + obsidian Launch Screen**, and clean untracked **`.xcconfig` local signing**.

---

## Highlights

### 1. Full `willRestoreState` Background BLE Sync (`FR-BLE-02`, `OpenRingCore`, `OpenRingApp`)
* **UIKit Background Launch Bridge ([`OpenRingApp.swift`](../../Sources/OpenRingApp/OpenRingApp.swift)):**
  * Added `OpenRingAppDelegate` (`@UIApplicationDelegateAdaptor`) detecting `UIApplication.LaunchOptionsKey.bluetoothCentrals` cold-launches, initializing `LLMInferenceService` with true foreground state (`UIApplication.shared.applicationState == .active`) so Metal GPU weights never preload in background (`30–60 MB` RAM budget), and starting `BLEEngine(restoreIdentifier: "OpenRingCentralRestoreID")` immediately on launch.
  * Guards background wakes with a bounded `UIBackgroundTaskIdentifier` + expiration handler that checkpoints SQLite WAL cleanly before iOS suspends the app.
* **Complete CoreBluetooth State Restoration ([`BLEEngine.swift`](../../Sources/OpenRingCore/Engine/BLEEngine.swift)):**
  * Forwards restored peripherals (`RestoredPeripheralDescriptor`: `.connected(hasServices:)`, `.connecting`, `.disconnected`) from `BLECentralBridge.willRestoreState` into `BLEEngine.handleWillRestoreState(...)`.
  * Re-attaches restored connected peripherals (reusing cached GATT characteristics when available or rediscovering services), re-authenticates via Keychain `AfterFirstUnlockThisDeviceOnly`, runs a **bounded `< 30 s` incremental drain** (`25 s` internal deadline, `maxPages = 64`, non-destructive client-side cursor), and exposes `BackgroundSyncTelemetry` in **Settings → Advanced Options**.

### 2. Native Apple Encryption at Rest & 100,000-Sample WAL Scale Verification (`FR-DAT-01`, `DEC-021`)
* **Hardware AES-256 Data Protection ([`DatabaseService.swift`](../../Sources/OpenRingStorage/DatabaseService.swift)):**
  * Opens on-disk iOS SQLite databases with `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION` and applies `FileProtectionType.completeUntilFirstUserAuthentication` to `Application Support/openring/`, `openring.sqlite`, `-wal`, and `-shm` (seamlessly upgrading pre-`v1.0` databases with zero external dependencies per `DEC-015`).
  * Aligns with `KeychainAuthKeyStore`'s `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` so cold-relaunch background BLE sync works reliably while the iPhone is locked overnight.
  * Surfaces live **Encryption at Rest** status and formatted **Database Size** (`KB` / `MB`) in **Settings → Advanced Options → Local Database**.
* **100,000-Sample On-Disk WAL Benchmark ([`DatabaseServiceTests.swift`](../../Tests/OpenRingStorageTests/DatabaseServiceTests.swift)):**
  * Automated on-disk WAL scale test inserts `100,000` 5-minute biometric samples (~1 full year) + `3,000` rolling raw packets, checkpoints WAL, and proves total disk footprint stays well below **`< 250 MB/yr`** with 30-day range queries completing in **`< 50 ms`**.

### 3. Complete Biometric Zero-Egress & Wellness Copy Audit (`DEC-005`, `DEC-006`, `DEC-014`, `DEC-021`)
* **Automated Static Air-Gap Audit ([`OpenRingUITests.swift`](../../Tests/OpenRingUITests/OpenRingUITests.swift), [`SECURITY_AND_PRIVACY_AUDIT.md`](../SECURITY_AND_PRIVACY_AUDIT.md)):**
  * Scans every `.swift` file under `Sources/` to prove zero `URLSession`, `NWConnection`, `CFNetwork`, or `WKWebView` APIs outside [`ModelDownloadManager.swift`](../../Sources/OpenRingAI/Model/ModelDownloadManager.swift) (`URLSessionConfiguration.ephemeral`), zero biometric storage references in the downloader, pinned HuggingFace URLs only, zero `DEC-005` clinical/diagnostic terms, and GPLv3 + Section 7 Mobile Store Exception attribution (`DEC-014`).
  * Updates `SettingsViewModel.zeroNetworkVerified = true` and `networkPostureDetail` to reflect the verified `v1.0` audit.

### 4. Sideload `v1.0` Packaging, Custom App Icon & Clean `.xcconfig` Signing (`OpenRing.xcodeproj`, `Config/`)
* **Branded App Icon & Launch Screen ([`Assets.xcassets`](../../Sources/OpenRingApp/Assets.xcassets), [`Info.plist`](../../Sources/OpenRingApp/Info.plist)):**
  * Packaged a custom `1024×1024` precision-machined brushed titanium ring App Icon with contained emerald-teal-to-ice-blue biometric pulse wave on matte obsidian (`#0D1117`) plus matching `LaunchBackground` + `LaunchIcon` `UILaunchScreen`.
* **Single-Source Versioning & Clean `.xcconfig` ([`Config/OpenRing.xcconfig`](../../Config/OpenRing.xcconfig), [`Config/LocalSigning.xcconfig.example`](../../Config/LocalSigning.xcconfig.example)):**
  * Switched `Info.plist` to `$(MARKETING_VERSION)` / `$(CURRENT_PROJECT_VERSION)` driven by `OpenRing.xcodeproj` (`1.0.0`, build `18`).
  * Removed hardcoded personal `DEVELOPMENT_TEAM` from `project.pbxproj` in favor of gitignored `Config/LocalSigning.xcconfig` included optionally via `#include? "LocalSigning.xcconfig"`.

---

## Automated Verification

| Target / Runner | Suites | Tests | Delta vs `v0.9` | Key Coverage Added in `v1.0` |
| :--- | :-: | :-: | :-: | :--- |
| `OpenRingCoreTests` | 5 | **91** | **+1** | `willRestoreState` across `.connected`/`.connecting`/`.disconnected`, bounded `< 30 s` deadline cutoff, non-destructive cursor preservation & completion callback |
| `OpenRingMockTests` | 1 | **12** | — | End-to-end `OuraRingMock` protocol, SpO2 & Exercise HR suites |
| `OpenRingStorageTests` | 1 | **56** | **+1** | Native Apple SQLite open flags, `protectionLevel` metadata, and **100,000-sample on-disk WAL scale benchmark** (`< 250 MB/yr`, `< 50 ms` 30d range query) |
| `OpenRingAITests` | 1 | **27** | — | Real `llama.xcframework` `b13556`, KV-cache pre-warm, SpO2/Stress/Workout prompts & `DEC-005` denylist |
| `OpenRingUITests` | 1 | **48** | **+1** | `OpenRingVersion` (`1.0.0`/`v1.0`), `zeroNetworkVerified == true`, and automated static **Zero-Telemetry Biometric Air-Gap + `DEC-014` GPLv3 audit** across all `Sources/` |
| **SwiftPM Total (`swift test`)** | **9** | **234** | **+3** | **0 errors, 0 warnings** on Apple CLT Swift `6.1.2` and Xcode 27.3 / Swift `6.4.4` |
| Standalone `TestRunner` | 11 | **58** | — | Updated `zeroNetworkVerified` assertion + full consolidated Swift 6 suite |
| iOS Archive/Compile Check | — | **PASS** | — | `xcodebuild -project OpenRing.xcodeproj -scheme OpenRing -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build` |
