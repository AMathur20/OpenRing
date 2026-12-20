# OpenRing `v0.3.1.1` (`0.3.1.1`) Release Notes

> [!NOTE]
> Superseded by **[`v0.3.2`](RELEASE_v0.3.2.md)** (`0.3.2`, build `7`), which ships the `DEC-024` scoring calibration (7-contributor Sleep Score, 3-pillar multi-window Readiness with 6-Hour Recovery Index, `±2.5 bpm` RHR deadband, two-sided `±0.50 °C` temp symmetry, 14d/60d slow EMA baselines, `0x58` decoder, `v4` SQLite migration, and Readiness/Sleep contributor UI). The historical `v0.3.1.1` release notes are preserved below.

**Release Version:** `v0.3.1.1` (`0.3.1.1`, build `6`)  
**Release Tag:** [`v0.3.1.1`](https://github.com/AMathur20/OpenRing/releases/tag/v0.3.1.1)  
**Builds On:** [`v0.3.1`](RELEASE_v0.3.1.md) (`36ab9d4`), [`v0.3`](RELEASE_v0.3.md) (`689b76c`), [`v0.2-testable`](RELEASE_v0.2.md) (`e3f3a7a`), & [`v0.1-testable`](RELEASE_v0.1.md) (`c3b9226`)  
**Target Platforms:** iOS 17.0+ (iPhone & iPad), macOS 14.0+  
**Toolchain:** Swift 6 (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`; verified with 0 errors / 0 warnings on **both** Apple CLT Swift `6.1.2` / Xcode 16 and Xcode 27.3 / Swift `6.4.4`)  
**License:** GNU General Public License v3.0 (with Apple App Store & Google Play Exception)  
**Hardware Validated:** Physical Oura Ring Gen 3 (`oura_A038F8A7331B`, firmware `2.10.4` / API `1.18.0` / bootloader `1.0.1` / BT stack `5.0.12`) + macOS `OuraRingMock` Virtual Ring  

---

## Executive Summary

**OpenRing `v0.3.1.1` (`0.3.1.1`, build `6`)** cracks the real Oura Ring Gen 3 (`fw 2.10.4`) post-wake hardware hypnogram stream (`0x5A` + `0x76`) captured live on hardware, eliminates two real-world telemetry bugs discovered in overnight/daytime captures (`88h 40m` noon-anchored sleep duration explosion and `589 ms` daytime HRV artifact spike), ships a lossless `v2` automatic launch heal for existing local SQLite databases, and moves ring hardware controls into a clean dedicated **`RingConnectionView`** sub-page in Settings (`DEC-023`).

> [!NOTE]
> **Scope Transparency (`v0.3.1.1` vs. Upcoming Milestones — see [`ROADMAP.md`](../ROADMAP.md)):**
> - **Edge AI:** Continues running the offline simulated backend (`MockInferenceBackend`, tag `simulated-mock-v0.1`), explicitly labeled in the UI as `"Simulated AI (Mock Backend — On-Device llama.cpp Deferred)"`. No `.gguf` download is required to build or deploy in Xcode. Real on-device `llama.cpp` + Metal GPU inference with an opt-in, RAM-recommended in-app `.gguf` downloader is **next up in `v0.4` (Phase 6B)**.
> - **`v1.0` Hardening & Future Milestones:** Background `willRestoreState` BLE sync, native Apple `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` encryption, and `Assets.xcassets`/`AppIcon` follow in **`v1.0`**, with **Daily Steps Counter** in **`v2.0`** and opt-in **Write to Apple Health (HealthKit)** in **`v3.0`**.

---

## What's New Since `v0.3.1` (`36ab9d4`)

### 1. Real Gen 3 `fw 2.10.4` Hardware Hypnogram Decoder (`0x5A` + `0x76`, `DEC-023`)
* **Cracked `0x5A` (`sleep_phase_data`, 14B chunks) MSB-First 30-Second Format (`OpenRingCore`):**
  * Verified from real Gen 3 `fw 2.10.4` captures (`19` packets) that `b[0]` is a **0-based chunk index** (`0...18`) and `b[1...13]` carries **13 bytes × 4 = `52` × 30-second epochs per chunk (`26 min/packet`)** packed **MSB-first** (`(b >> 6) & 3`, `(b >> 4) & 3`, `(b >> 2) & 3`, `b & 3`; `0 = Deep`, `1 = Light`, `2 = REM`, `3 = Awake`), with trailing `0xFF` padding stripped only on the final chunk (preserving genuine mid-night `0xFF` Awake bursts).
  * Keeps legacy `0x4B` / `0x4E` 5-minute decoding intact for `MockRunner` and Gen 2 backwards compatibility.
* **Cracked `0x76` (`bedtime_period`, 8B) Bedtime Anchor & Assembly (`OpenRingCore`, `OpenRingStorage`):**
  * Decodes `[u32 LE startRingDeciseconds][u32 LE endRingDeciseconds]` (`BedtimePeriod`), anchoring assembled `0x5A` chunks to the actual bedtime-to-wake window (instead of `0x5A`'s noon summary-generation timestamp) and downsampling 10× 30-second epochs into 5-minute hypnogram epochs via majority vote.
  * Eliminates the **`88h 40m`** noon-anchored duration explosion (`19 × 14 × 4 × 5m`) and restores accurate ~8-hour hardware hypnograms (`Hardware Hypnogram (Ring Firmware 0x4B/0x4E/0x5A)`) directly on physical Gen 3 `fw 2.10.4`!
* **Additional Captured Gen 3 Overnight Tags Labeled (`RawTagSummary`):**
  * Cataloged `0x76` (`bedtime_period`, recognized) and newly observed Gen 3 overnight PPG/summary tags `0x67` (`raw_ppg_summary (raw)`), `0x68` (`raw_ppg_data (raw)`), alongside verified layouts for `0x49`/`0x4C`/`0x4F`/`0x58` (`sleep_summary_1..4 (raw)`).

### 2. Daytime `0x80` HRV Artifact Filter (`|diff| <= 300 ms`)
* Added the standard physiological adjacent-beat jump filter (`|next - current| <= 300 ms`) to `SyncCoordinator.makeBiometricSampleFromIBI` for `0x80` (`green_ibi_quality`) optical IBI bursts, matching `SignalProcessor.computeRmssd`.
* Eliminates motion/missed-beat jumps that previously produced unrealistic **`589 ms`** daytime HRV spikes.

### 3. Lossless `v2` Automatic Launch Heal Reprocess (`org.openring.rawReprocessVersion = 2`)
* Bumped `org.openring.rawReprocessVersion` from `1` → **`2`** in `OpenRingApp.swift` (`reprocessStoredRawPackets(resetDerivedData: true)`), clearing stale bogus `sleep_episodes` and corrupted `daily_evaluations` from prior runs while preserving each day's existing `aiSynthesisMarkdown` and `aiModelTag` and cleanly rebuilding accurate bedtime-anchored sleep episodes and evaluations from lossless `raw_ingestion_log`.

### 4. Dedicated `RingConnectionView` Sub-Page in Settings (`OpenRingUI`)
* Extracted ring hardware actions into a dedicated **`RingConnectionView`** sub-screen navigated from **Settings → My Oura Ring** (`Ring Connection`), housing **Ring Status**, **Scan for Oura Ring** + discovered ring picker, **Sync History (0x10)** with `%` progress, **Pairing & Setup Guide...**, and **Disconnect Ring**, keeping the top-level **Settings** list even calmer and cleaner.

---

## Automated Test Suite Verification

Verified with **0 errors and 0 compiler warnings** on **both** **Apple CLT / Swift `6.1.2` (Xcode 16)** and **Xcode 27.3 / Swift `6.4.4`** (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`):

### 1. SwiftPM Swift Testing Targets (`131 tests in 9 suites — 0 failed`)
| Test Target | Suites | Tests | Delta vs `v0.3.1` | Coverage Highlights |
| :--- | :---: | :---: | :---: | :--- |
| `OpenRingCoreTests` | 5 | 59 | +3 | `0x5A` MSB-first 30s chunk decoding & final-chunk `0xFF` stripping, `0x76` `bedtime_period` decoding, `0x6A`/`0x72`/`0x60`/`0x75`, FIFO BLE pump, GATT error forwarding, `autoSyncOnConnect`, `%` sync progress, `computeRmssd`, `InMemoryAuthKeyStore` |
| `OpenRingMockTests` | 1 | 10 | — | Deterministic clock-anchored 190-event stream, MTU chunking, odd response tags, multi-page `bytesLeft` sync |
| `OpenRingStorageTests` | 1 | 33 | +3 | `0x5A` + `0x76` bedtime-anchored assembly & 10×30s→5m majority downsample (no `88h 40m` explosion), `0x80` `|diff| <= 300 ms` artifact rejection (no `589 ms` HRV spike), lossless v2 `reprocessStoredRawPackets()` preserving AI markdown, `0x67`/`0x68`/`0x76` tag metadata, 30-day `<10 ms` benchmark |
| `OpenRingAITests` | 1 | 10 | — | `PromptBuilder`, simulated backend metadata, foreground Jetsam gate, `isBusy` error recovery, pre-`finish()` persistence |
| `OpenRingUITests` | 1 | 19 | — | `OpenRingVersion` (`0.3.1.1`/`v0.3.1.1`), `syncDataAndTelemetry()`, `%` sync progress, Raw Event Tag Inspector `.txt` Copy/Share export, `°F`/`°C`, daytime vitals & trends, file-based exports |
| **Total** | **9** | **131** | **+6** | **131 Passed, 0 Failed** |

### 2. Standalone Consolidated `TestRunner` (`58 Passed, 0 Failed`)
* All **58** consolidated tests pass using throwing `expect()`/`fail()` and `InMemoryAuthKeyStore()` with **0 errors, 0 warnings**; 30-day SQLite range query benchmark (8,640 samples) completes in **`< 1.0 ms`** (target `< 10.0 ms`).

---

## Upcoming Milestones (`ROADMAP.md`)

* **`v0.4` — On-Device Edge AI (Phase 6B — Next Up):** Real `llama.cpp` + Apple Metal GPU inference with an explicit, user-triggered, SHA-256-verified in-app `.gguf` downloader recommending Standard (`~2.02 GB` Llama-3.2-3B) vs. Compact (`~0.80 GB` Llama-3.2-1B) by device RAM (`DEC-021`).
* **`v1.0` — Production Sideload Release (Phase 8):** Background `willRestoreState` BLE sync (`<30 s`, `30–60 MB` RAM), native Apple `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` encryption at rest, `Assets.xcassets` + 1024×1024 `AppIcon`, and biometric zero-egress audit.
* **`v2.0` — Future:** Opt-in similar-size model updater, custom `.gguf` model swapping via Files, **Daily Steps Counter**, 5th Workout Tracking tab, iPad/macOS adaptive layouts, and Android client.
* **`v3.0` — Apple Health Integration:** Opt-in **Write to Apple Health (HealthKit)** — local on-device write of sleep stages, RHR, HRV, skin temperature, and steps with zero cloud egress.
