# OpenRing

> **An offline-first, zero-telemetry, local-first iOS client for Oura Ring hardware (primarily Gen 3).**

OpenRing restores device sovereignty by establishing an offline BLE bridge directly between your Oura Ring’s flash memory and your iPhone. It bypasses cloud accounts and recurring subscription paywalls — running natively in Swift 6 & SwiftUI with local SQLite WAL persistence, deterministic digital signal processing (DSP), and real on-device Metal GPU Edge AI coaching with zero biometric egress.

> [!NOTE]
> **Current Release ([`v0.7.5`](https://github.com/AMathur20/OpenRing/releases/tag/v0.7.5) / `0.7.5`, build `14`):** Adds **Sleep & Readiness Firmware Calibration & UI Polish** (`DEC-030`) on top of [`v0.7`](docs/releases/RELEASE_v0.7.md) — exact Gen 3 Ring Burst `0x58`/`0x4C` Sleep Score & 7-contributor parity (`MAE = 0.17 pts`, 5/5 exact matches), recalibrated morning `Raw Sensors` fallback curves (`MAE = 3.0 pts`), SQLite `v8_sleep_firmware_calibration` raw 30-second `0x5A`/`0x72`/`0x6A` fidelity, `0x80` nocturnal `lowestHR` isolation (`rawReprocessVersion = 9`), **Sleep Firmware Audit (.txt)** export, reusable graphical mini-calendar `DateNavigationHeader` across Readiness/Sleep/Recovery, and aligned `+1 day` X-axis padding across all 4 Readiness trend charts — with **199 Swift Testing tests (`78/10/52/21/38`) + 58 `TestRunner` tests** (0 warnings). **No `.gguf` download is required to build or run.** See [`docs/releases/RELEASE_v0.7.5.md`](docs/releases/RELEASE_v0.7.5.md).

---

## Core Highlights

* **Zero-Telemetry Biometric Air-Gap:** Zero analytics, cloud accounts, or biometric network egress ever (`DEC-006` amended by `DEC-021`). The sole network capability is the explicit, user-triggered HTTPS `.gguf` model download with pinned SHA-256 verification.
* **Real On-Device Metal GPU Edge AI (`llama.cpp` `b13556` + Qwen3):** Run Apache 2.0 **Qwen3 1.7B** (`~1.11 GB`, 4–6 GB RAM) or **Qwen3 4B** (`~2.50 GB`, 8 GB+ RAM) 100% offline on Apple Metal GPU with live latency/memory telemetry, foreground-only Jetsam protection (`DEC-007`), pre-night EMA prompt accuracy, and a live **Active Model** dropdown with automatic `MockInferenceBackend` fallback (`DEC-025`, `DEC-026`).
* **Direct Gen 3 BLE Protocol & Lossless SQLite WAL Storage:** Native CoreBluetooth (`0x98ED`), AES-128-ECB-PKCS#7 auth persisted in Keychain, `0x25`-gated provisioning, live `0x0D` charging telemetry, bounded `4096 B` TLV reassembly, `bytesLeft`-driven incremental sync (`autoSyncOnConnect`, foreground auto-reconnect), persistent `0x42` clock anchor, lossless `raw_ingestion_log` archival (`v1`–`v7` WAL), Gen 3 `0x5A`+`0x76` hardware hypnograms, `0x50`/`0x47`/`0x6B` activity/step decoders, structural `0x49`/`0x4C`/`0x4F`/`0x58`/`0x44`/`0x6F`/`0x70` decoders, `0x6A` nocturnal respiratory rate, and **`DEC-024`** 7-contributor Sleep & 3-pillar dual-window (14d/60d) Readiness scoring.
* **Native 4-Tab SwiftUI Experience (with Horizontal Swipe Navigation):** **Readiness** (`ScoreTier`, `Raw Sensors`/`Ring Burst` & live Charging pills, `Readiness Contributors`, `DailyStepsCard` with 24h bar chart & goal progress, Live Daytime Vitals, interactive 7d/14d/30d trends), **Sleep** (flicker-free atomic hypnogram with scroll-safe scrubbing, all-4-stage `%` breakdown & `Sleep Contributors`), **Recovery** (decluttered `Metal GPU · Offline` streaming coaching rendered into icon-headed sections + live performance/memory strip), and **Settings** (`RingConnectionView`, `EdgeAIManagerView`, `Temperature Units` & `Daily Step Goal`, `AboutOpenRingView`, `AdvancedSettingsView`).

---

## Roadmap Snapshot

| Milestone | Status | Focus |
| :--- | :--- | :--- |
| **`v0.1` – `v0.6`** | Completed | Core BLE/Crypto, Gen 3 fast sync, SQLite WAL `v1`–`v6`, `0x5A`+`0x76` hypnograms, `DEC-024` scoring, Phase 6B `llama.cpp` (`b13556`) Metal GPU + Qwen3-1.7B/4B + `increased-memory-limit`, morning-to-burst alignment, `0x6A` respiratory rate, live `0x0D` charging & stale-coaching detection |
| **`v0.7` – `v0.7.5`** | **Current Release** | Daily Steps Counter (`v0.7`, `0x50` active-pair, `v7_activity_steps`, `DailyStepsCard`, Distance `mi`/`km`, Recovery activity load) + Sleep & Readiness Firmware Calibration (`v0.7.5`, `0x58`/`0x4C` exact parity, `v8` raw 30s metrics, `0x80` nocturnal HR isolation, Sleep Audit export, graphical mini-calendar picker & aligned Readiness charts) |
| **`v0.8` – `v0.9`** | Planned *(Next)* | 5th Tab: Workout Tracking (`v0.8`, `0x22` live HR zones) → Remaining Gen 3 `.raw` Decoders, Overnight SpO2 & Daytime Stress (`v0.9`) |
| **`v1.0`** | Planned | Background `willRestoreState` BLE sync, native `completeUnlessOpen` SQLite encryption, `AppIcon` & sideload release |
| **`v2.0` / `v3.0`** | Future | Opt-in model updater, custom GGUF import, App Store, iPad/macOS & Android (`v2.0`); opt-in Write to Apple Health & Oura Ring Gen 4/5 support (`v3.0`) |

See [`docs/ROADMAP.md`](docs/ROADMAP.md) for the full milestone tracker and release gates.

---

## Quick Start

### Prerequisites
* macOS 14.0+ with Swift 6.0+ (Xcode 16+ / Swift `6.1.2` or Xcode 27.3 / Swift `6.4.4`)
* **No `.gguf` model download required** to build or launch `v0.7.5` (download Qwen3 anytime inside **Settings → Edge AI Engine**).

### Run on iPhone (Xcode)
1. Open [`OpenRing.xcodeproj`](OpenRing.xcodeproj) in Xcode *(SwiftPM resolves the official `llama.xcframework` `b13556` `ios-arm64` + `macos-arm64_x86_64` binary automatically)*.
2. Select your Apple Development signing team under **Signing & Capabilities** (do not commit personal `DEVELOPMENT_TEAM` changes).
3. Select your physical iPhone (`ios-arm64`) and press **`Cmd+R`**. Follow [`docs/TESTING.md`](docs/TESTING.md#5-physical-iphone-sideload--oura-ring-gen-3-pairing) for pairing, sync, and optional on-device Qwen3 download.

### Run Automated Tests & Virtual Mock Ring
```bash
swift test
```
For full dual-toolchain CLI verification, the 58-test standalone `TestRunner`, `MockRunner` virtual BLE ring instructions, and local hygiene checks, see [**`docs/TESTING.md`**](docs/TESTING.md). You can also pre-download Qwen3 weights from the CLI with [`scripts/download_model.sh`](scripts/download_model.sh) (`--compact` or `--standard`).

---

## Documentation

* [**`docs/releases/RELEASE_v0.7.5.md`**](docs/releases/RELEASE_v0.7.5.md) — Current `v0.7.5` release notes *(earlier releases incl. [`RELEASE_v0.7.md`](docs/releases/RELEASE_v0.7.md) and [`RELEASE_v0.6.md`](docs/releases/RELEASE_v0.6.md) in [`docs/releases/`](docs/releases))*
* [**`docs/ROADMAP.md`**](docs/ROADMAP.md) — Live `v0.7.5 → v0.8 → v0.9 → v1.0 → v2.0 → v3.0` milestone tracker
* [**`docs/TESTING.md`**](docs/TESTING.md) — Automated test suites (`199 + 58`), `MockRunner`, local verification, and physical iPhone + Gen 3 pairing runbook
* [**`docs/Math_Logic.md`**](docs/Math_Logic.md) — Shipped `DEC-030` / `DEC-024` / `DEC-026` scoring formulas (`0x58`/`0x4C` parity, `0x6A` respiratory rate) & legacy reference
* [**`docs/Decisions Log.md`**](docs/Decisions%20Log.md) — Architecture Decision Records (`DEC-001` – `DEC-030`)
* [**`docs/Implementation Plan.md`**](docs/Implementation%20Plan.md) — Detailed phased execution plan and completed tracks through `v0.5.5`
* [**`docs/OpenRing App Engineering Docs.md`**](docs/OpenRing%20App%20Engineering%20Docs.md) — Unified PRD, Technical Design Document, and Gen 3 BLE tag catalog

---

## License & Credits

OpenRing is licensed under the **GNU General Public License Version 3 (GPLv3)** with an explicit **Section 7 Additional Permission (Apple App Store & Google Play Store Exception)** — keeping all derivative works permanently free and open-source while permitting mobile store distribution. See [**`LICENSE`**](LICENSE).

Acknowledgments: [`Th0rgal/open_oura`](https://github.com/Th0rgal/open_oura) (Oura BLE protocol research), [`ggml-org/llama.cpp`](https://github.com/ggml-org/llama.cpp) (on-device Metal GPU LLM runtime), and **Qwen3** (Apache 2.0 quantized weights).
