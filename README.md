# OpenRing

> **An offline-first, zero-telemetry, local-first iOS client for Oura Ring hardware (primarily Gen 3).**

OpenRing restores device sovereignty by establishing an offline BLE bridge directly between your Oura Ring’s flash memory and your iPhone. It bypasses cloud accounts and recurring subscription paywalls — running natively in Swift 6 & SwiftUI with zero network APIs in code, local SQLite WAL persistence, deterministic digital signal processing (DSP), and a local-first Edge AI coaching architecture.

> [!NOTE]
> **Current Release ([`v0.3.2`](https://github.com/AMathur20/OpenRing/releases/tag/v0.3.2) / `0.3.2`, build `7`):** Ships the **`DEC-024`** scoring calibration across DSP, SQLite (`v4_dec024_scoring_v2`), AI prompts, and SwiftUI — adding a **7-contributor Sleep Score**, **3-pillar multi-window Readiness** (6-Hour Recovery Index, `±2.5 bpm` RHR deadband, two-sided `±0.50 °C` temperature symmetry, 14d/60d slow EMA baselines), `85/70/60` qualitative `ScoreTier` labels, Gen 3 **`0x58`** contributor decoding, Readiness/Sleep contributor cards, and lossless `v3` launch auto-recompute. Verified with **141 Swift Testing tests (`64/10/36/11/20`) + 58 `TestRunner` tests** (0 warnings on Swift `6.1.2` & `6.4.4`). **No `.gguf` download is required to build or run.** See [`docs/releases/RELEASE_v0.3.2.md`](docs/releases/RELEASE_v0.3.2.md).

---

## Core Highlights

* **Zero-Telemetry Biometric Air-Gap:** Zero analytics, cloud accounts, or biometric network egress ever (`DEC-006` amended by `DEC-021`). All BLE sync, SQLite storage, scoring, and inference run locally on-device.
* **Direct Gen 3 BLE Protocol & Keychain Security:** Native CoreBluetooth (`0x98ED`), AES-128-ECB-PKCS#7 challenge-response auth (`0x2F`), pre-paired hex key import & factory-reset `0x24`→`0x25` provisioning persisted in Apple Keychain, fast `bytesLeft`-driven incremental pagination (`64` events/page), `autoSyncOnConnect`, and automatic foreground reconnect.
* **Lossless Raw Archival, Hardware Hypnograms & `DEC-024` Scoring:** Every BLE frame persists losslessly in native `libsqlite3` WAL (`raw_ingestion_log`, zero external dependencies) with chunked reprocessing. Decodes Gen 3 `0x5A`+`0x76` hardware hypnograms, `0x58` sleep contributors, `0x5D` nocturnal HRV, `0x46`/`0x75` skin temperature, `0x6A`/`0x72`/`0x60` overnight streams, and `0x80` daytime vitals (`|diff| <= 300 ms`), powering 7-contributor Sleep and 3-pillar dual-window (14d/60d) Readiness scoring.
* **Native 4-Tab SwiftUI Experience:** **Readiness** (radial gauge, `ScoreTier` badge, 14d/60d deltas, `Readiness Contributors`, Live Daytime Vitals, 7d/14d/30d trends), **Sleep** (interactive 60 FPS floating `RectangleMark` hypnogram & 7-factor `Sleep Contributors`), **Recovery** (foreground-gated Markdown coaching; `MockInferenceBackend` active today, real `llama.cpp` + Metal GPU in `v0.4`), and **Settings** (`RingConnectionView`, `°F`/`°C` preference, file-based CSV/JSON export, and offline Raw Event Tag Inspector).

---

## Roadmap Snapshot

| Milestone | Status | Focus |
| :--- | :--- | :--- |
| **`v0.1` – `v0.3.1.1`** | Completed | Core BLE/Crypto, Gen 3 odd opcodes & fast incremental sync, SQLite WAL hardening, Core UX, CI, overnight Gen 3 decoders, `0x5A`+`0x76` hardware hypnograms, `0x80` filter, `RingConnectionView` |
| **`v0.3.2`** | **Current Release** | `DEC-024` Scoring Calibration (7-contributor Sleep Score, Recovery Index 6-hour rule, `±2.5 bpm` RHR deadband, two-sided `±0.50 °C` temp, 14d/60d baselines, `85/70/60` tiers, `0x58` decoder, `v4` SQLite migration & contributor cards) |
| **`v0.4`** | Planned *(Next)* | Phase 6B real on-device `llama.cpp` + Metal GPU with opt-in, RAM-recommended, SHA-256-verified `.gguf` downloader |
| **`v1.0`** | Planned | Background `willRestoreState` BLE sync, native `completeUnlessOpen` SQLite encryption, App Icon & sideload release |
| **`v2.0` / `v3.0`** | Future | Opt-in model updater, custom GGUF import, Daily Steps Counter, Workouts, iPad/macOS & Android (`v2.0`); opt-in Write to Apple Health (`v3.0`) |

See [`docs/ROADMAP.md`](docs/ROADMAP.md) for the full milestone tracker and release gates.

---

## Quick Start

### Prerequisites
* macOS 14.0+ with Swift 6.0+ (Xcode 16+ / Swift `6.1.2` or Xcode 27.3 / Swift `6.4.4`)
* **No `.gguf` model download required** for building, testing, or deploying `v0.3.2`.

### Run on iPhone (Xcode)
1. Open [`OpenRing.xcodeproj`](OpenRing.xcodeproj) in Xcode.
2. Select your Apple Development signing team under **Signing & Capabilities** (do not commit personal `DEVELOPMENT_TEAM` changes).
3. Select your iPhone and press **`Cmd+R`**. Follow [`docs/TESTING.md`](docs/TESTING.md#5-physical-iphone-sideload--oura-ring-gen-3-pairing) for first-time pairing and sync.

### Run Automated Tests & Virtual Mock Ring
```bash
swift test
```
For full dual-toolchain CLI verification, the 58-test standalone `TestRunner`, `MockRunner` virtual BLE ring instructions, and CI checks, see [**`docs/TESTING.md`**](docs/TESTING.md).

*(Optional, for future `v0.4` / Phase 6B)*: Pre-download `Llama-3.2-3B-Instruct-Q4_K_M.gguf` (`~2.02 GB`) with [`scripts/download_model.sh`](scripts/download_model.sh).

---

## Documentation

* [**`docs/releases/RELEASE_v0.3.2.md`**](docs/releases/RELEASE_v0.3.2.md) — Current `v0.3.2` release notes *(earlier releases in [`docs/releases/`](docs/releases))*
* [**`docs/ROADMAP.md`**](docs/ROADMAP.md) — Live `v0.3.2 → v0.4 → v1.0 → v2.0 → v3.0` milestone tracker
* [**`docs/TESTING.md`**](docs/TESTING.md) — Automated test suites (`141 + 58`), `MockRunner`, CI, and physical iPhone + Gen 3 pairing runbook
* [**`docs/Math_Logic.md`**](docs/Math_Logic.md) — Shipped `v0.3.2` (`DEC-024`) scoring formulas, curves, and legacy `v0.3.1.1` reference
* [**`docs/Decisions Log.md`**](docs/Decisions%20Log.md) — Architecture Decision Records (`DEC-001` – `DEC-024`)
* [**`docs/Implementation Plan.md`**](docs/Implementation%20Plan.md) — Detailed phased execution plan and completed T1–T5 tracks
* [**`docs/OpenRing App Engineering Docs.md`**](docs/OpenRing%20App%20Engineering%20Docs.md) — Unified PRD, Technical Design Document, and Gen 3 BLE tag catalog

---

## License & Credits

OpenRing is licensed under the **GNU General Public License Version 3 (GPLv3)** with an explicit **Section 7 Additional Permission (Apple App Store & Google Play Store Exception)** — keeping all derivative works permanently free and open-source while permitting mobile store distribution. See [**`LICENSE`**](LICENSE).

Acknowledgments: [`Th0rgal/open_oura`](https://github.com/Th0rgal/open_oura) (Oura BLE protocol research) and [`ggml-org/llama.cpp`](https://github.com/ggml-org/llama.cpp) (target on-device edge LLM runtime).
