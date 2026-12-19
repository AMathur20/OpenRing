# OpenRing `v0.3.1` (`0.3.1`) Release Notes

> [!NOTE]
> **Historical Release Snapshot:** Git tag `v0.3.1` (`36ab9d4`) has been superseded by **`v0.3.1.1` (`0.3.1.1`, build `6`)** — see [**`RELEASE_v0.3.1.1.md`**](RELEASE_v0.3.1.1.md) for current release notes.

**Release Version:** `v0.3.1` (`0.3.1`, build `5`)  
**Release Tag:** [`v0.3.1`](https://github.com/AMathur20/OpenRing/releases/tag/v0.3.1)  
**Builds On:** [`v0.3`](RELEASE_v0.3.md) (`689b76c`), [`v0.2-testable`](RELEASE_v0.2.md) (`e3f3a7a`), & [`v0.1-testable`](RELEASE_v0.1.md) (`c3b9226`)  
**Target Platforms:** iOS 17.0+ (iPhone & iPad), macOS 14.0+  
**Toolchain:** Swift 6 (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`; verified with 0 errors / 0 warnings on **both** Apple CLT Swift `6.1.2` / Xcode 16 and Xcode 27.3 / Swift `6.4.4`)  
**License:** GNU General Public License v3.0 (with Apple App Store & Google Play Exception)  
**Hardware Validated:** Physical Oura Ring Gen 3 (`oura_A038F8A7331B`, firmware `2.10.4` / API `1.18.0` / bootloader `1.0.1` / BT stack `5.0.12`) + macOS `OuraRingMock` Virtual Ring  

---

## Executive Summary

**OpenRing `v0.3.1` (`0.3.1`, build `5`)** completes **overnight physical Oura Ring Gen 3 (`fw 2.10.4`) sleep triage (`DEC-022`)** and streamlines the sync & battery UX. Real overnight captures revealed that Gen 3 `fw 2.10.4` streams raw nocturnal biometric, accelerometer, and sleep-period telemetry (`0x6A`, `0x72`, `0x60`, `0x5D`, `0x75`) rather than pre-staged `0x4B`/`0x4E`/`0x5A` hypnograms. `v0.3.1` decodes these live Gen 3 overnight packets, synthesizes calibrated 4-stage heuristic sleep episodes directly on-device (while keeping hardware `0x4B`/`0x4E`/`0x5A` first priority whenever emitted), unlocks already-synced history via chunked lossless `reprocessStoredRawPackets()`, adds automatic sync on connect with `%` sync progress (`Syncing XX%`), unifies data + battery refresh, and adds `.txt` Copy/Share export to the Raw Event Tag Inspector.

> [!NOTE]
> **Scope Transparency (`v0.3.1` vs. Upcoming Milestones — see [`ROADMAP.md`](../ROADMAP.md)):**
> - **Edge AI:** Continues running the offline simulated backend (`MockInferenceBackend`, tag `simulated-mock-v0.1`), explicitly labeled in the UI as `"Simulated AI (Mock Backend — On-Device llama.cpp Deferred)"`. No `.gguf` download is required to build or deploy in Xcode. Real on-device `llama.cpp` + Metal GPU inference with an opt-in, RAM-recommended in-app `.gguf` downloader is **next up in `v0.4` (Phase 6B)**.
> - **`v1.0` Hardening & Future Milestones:** Background `willRestoreState` BLE sync, native Apple `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` encryption, and `Assets.xcassets`/`AppIcon` follow in **`v1.0`**, with **Daily Steps Counter** in **`v2.0`** and opt-in **Write to Apple Health (HealthKit)** in **`v3.0`**.

---

## What's New Since `v0.3` (`689b76c`)

### 1. Real Gen 3 `fw 2.10.4` Overnight Binary Decoders & Heuristic Sleep Synthesis (`DEC-022`)
* **New Gen 3 Overnight Decoders (`OpenRingCore`):**
  * **`0x6A` (`sleep_period_info`):** Decodes Gen 3 nocturnal sleep-period biometric packets.
  * **`0x72` (`sleep_acm_period`):** Decodes true 6× `UInt16 LE` nocturnal accelerometer motion payloads (fixing byte-level assumptions and aligning motion scale with heuristic staging).
  * **`0x60` (`ibi_and_amplitude`):** Decodes nocturnal inter-beat interval and optical amplitude packets.
  * **`0x75` (`sleep_temp`) 30-Second Spacing Fix:** Aligned multi-sample `0x75` nocturnal temperature timestamps to their real 30-second sampling cadence.
  * **Newly Labeled Gen 3 Raw Tags (`RawTagSummary`):** Added human-readable labels (`isRecognized: false`) for overnight firmware tags observed on `fw 2.10.4`: `0x4A`, `0x50`, `0x5C`, `0x6C`, and `0x6D`.
* **On-Device Gen 3 Heuristic 4-Stage Sleep Synthesis (`OpenRingStorage`, `OpenRingUI`):**
  * Synthesizes `heuristic_sleep_...` episodes directly from decoded Gen 3 nocturnal telemetry (`0x6A`/`0x72`/`0x5D`/`0x75`) using nocturnal median HR calibration when hardware hypnogram packets are absent.
  * Hardware `0x4B`/`0x4E`/`0x5A` hypnogram packets retain strict first-priority override whenever emitted.
  * Displays an honest heuristic staging badge on Tab 2 (**Sleep**) so users always know whether stages came from ring firmware or OpenRing's on-device heuristic classifier.
* **Chunked Lossless Raw-Packet Reprocessing (`reprocessStoredRawPackets()`):**
  * Added chunked reprocessing of already-stored `raw_ingestion_log` records in `SyncCoordinator` / `DatabaseService` so previously captured overnight packets are unlocked immediately without re-downloading from the ring.
  * Runs automatically once on launch to upgrade existing local databases, and is also available on demand via a manual button under **Settings → Advanced Options**.

### 2. Streamlined Sync, Battery UX & Auto-Sync on Connect (`OpenRingCore`, `OpenRingUI`, `OpenRingApp`)
* **Unified Data & Battery Sync (`syncDataAndTelemetry()`):** Tapping Sync refreshes both ring history (`0x10`→`0x11`) and battery telemetry (`0x0C`→`0x0D`) in one flow.
* **Auto-Sync on Connect (`autoSyncOnConnect`):** Connecting from a disconnected state automatically triggers battery + firmware readouts and incremental history sync without manual taps.
* **Cleaner Settings & Readiness Status Bar:**
  * Removed the redundant separate Battery/Firmware button from Settings (Battery & Firmware info rows stay automatically populated).
  * Readiness tab status bar displays the battery percentage badge right next to `Oura Ring Connected`.
  * Live sync progress now shows `%` completion (**`Syncing XX%`**) computed from `0x11` `bytesLeft`.
* **Raw Event Tag Inspector Export:** Added **Copy** and file-based **Share (`.txt`)** export directly inside **Settings → Advanced Options → View Local Diagnostic Logs & Raw Packets → Raw Event Tag Inspector** (originally introduced in `0.3.0.1`).

### 3. Expanded Product Roadmap (`v2.0` & `v3.0`)
* **`v2.0`:** Added **Daily Steps Counter** alongside the opt-in similar-size model updater, custom GGUF via Files, 5th Workout Tracking tab, and iPad/macOS & Android support.
* **`v3.0`:** Added **Write to Apple Health (HealthKit)** — opt-in local on-device write of sleep stages, RHR, HRV, skin temperature, and steps with zero cloud egress.

---

## Automated Test Suite Verification

Verified with **0 errors and 0 compiler warnings** on **both** **Apple CLT / Swift `6.1.2` (Xcode 16)** and **Xcode 27.3 / Swift `6.4.4`** (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`):

### 1. SwiftPM Swift Testing Targets (`125 tests in 9 suites — 0 failed`)
| Test Target | Suites | Tests | Delta vs `v0.3` | Coverage Highlights |
| :--- | :---: | :---: | :---: | :--- |
| `OpenRingCoreTests` | 5 | 56 | +6 | Gen 3 overnight decoders (`0x6A`, `0x72` 6× `UInt16 LE`, `0x60`), `0x75` 30s spacing, FIFO BLE pump, GATT error forwarding, `autoSyncOnConnect`, `%` sync progress, adjacent-pair `computeRmssd`, `InMemoryAuthKeyStore` |
| `OpenRingMockTests` | 1 | 10 | — | Deterministic clock-anchored 190-event stream, MTU chunking, odd response tags, multi-page `bytesLeft` sync |
| `OpenRingStorageTests` | 1 | 30 | +3 | Gen 3 heuristic 4-stage sleep synthesis (`heuristic_sleep_...`, median HR calibration, hardware priority override), chunked `reprocessStoredRawPackets()`, `0x4A`/`0x50`/`0x5C`/`0x6C`/`0x6D` tag labels, `v3_storage_hardening`, 30-day `<10 ms` benchmark |
| `OpenRingAITests` | 1 | 10 | — | `PromptBuilder`, simulated backend metadata, foreground Jetsam gate, `isBusy` error recovery, pre-`finish()` persistence |
| `OpenRingUITests` | 1 | 19 | +3 | `syncDataAndTelemetry()`, `%` sync progress formatting, Raw Event Tag Inspector `.txt` Copy/Share export, `OpenRingVersion` (`0.3.1`/`v0.3.1`), `°F`/`°C`, daytime vitals & trends, file-based exports |
| **Total** | **9** | **125** | **+12** | **125 Passed, 0 Failed** |

### 2. Standalone Consolidated `TestRunner` (`58 Passed, 0 Failed`)
* All **58** consolidated tests pass using throwing `expect()`/`fail()` and `InMemoryAuthKeyStore()` with **0 errors, 0 warnings**; 30-day SQLite range query benchmark (8,640 samples) completes in **`< 1.0 ms`** (target `< 10.0 ms`).

---

## Upcoming Milestones (`ROADMAP.md`)

* **`v0.4` — On-Device Edge AI (Phase 6B — Next Up):** Real `llama.cpp` + Apple Metal GPU inference with an explicit, user-triggered, SHA-256-verified in-app `.gguf` downloader recommending Standard (`~2.02 GB` Llama-3.2-3B) vs. Compact (`~0.80 GB` Llama-3.2-1B) by device RAM (`DEC-021`).
* **`v1.0` — Production Sideload Release (Phase 8):** Background `willRestoreState` BLE sync (`<30 s`, `30–60 MB` RAM), native Apple `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` encryption at rest, `Assets.xcassets` + 1024×1024 `AppIcon`, and biometric zero-egress audit.
* **`v2.0` — Future:** Opt-in similar-size model updater, custom `.gguf` model swapping via Files, **Daily Steps Counter**, 5th Workout Tracking tab, iPad/macOS adaptive layouts, and Android client.
* **`v3.0` — Apple Health Integration:** Opt-in **Write to Apple Health (HealthKit)** — local on-device write of sleep stages, RHR, HRV, skin temperature, and steps with zero cloud egress.
