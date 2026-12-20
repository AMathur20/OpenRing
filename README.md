# OpenRing

> **An offline-first, zero-telemetry, local-first iOS client for Oura Ring hardware (primarily Gen 3).**

OpenRing restores device sovereignty by establishing an offline BLE bridge directly between your Oura Ring’s flash memory and your iPhone. It bypasses cloud accounts and recurring subscription paywalls — running natively in Swift 6 & SwiftUI with local SQLite WAL persistence, deterministic digital signal processing (DSP), and real on-device Metal GPU Edge AI coaching with zero biometric egress.

> [!NOTE]
> **Current Release ([`v0.4`](https://github.com/AMathur20/OpenRing/releases/tag/v0.4) / `0.4.0`, build `9` — Phase 6B Edge AI):** Links official `ggml-org/llama.cpp` **`b13556`** Metal GPU inference (`llama.xcframework`) with an explicit, user-triggered, SHA-256-verified in-app downloader (`EdgeAIManagerView`) for Apache 2.0 **Qwen3-1.7B-Q4_K_M (`~1.11 GB`, Compact)** and **Qwen3-4B-Q4_K_M (`~2.50 GB`, Standard)** in `/no_think` mode — plus structured 3-section coaching cards, horizontal 4-tab swipe navigation, and zero-restart automatic `MockInferenceBackend` fallback (`DEC-025`). Verified with **152 Swift Testing tests (`64/10/36/16/26`) + 58 `TestRunner` tests** (0 warnings on Swift `6.1.2` & `6.4.4`). **No `.gguf` download is required to build or run.** See [`docs/releases/RELEASE_v0.4.md`](docs/releases/RELEASE_v0.4.md).

---

## Core Highlights

* **Zero-Telemetry Biometric Air-Gap:** Zero analytics, cloud accounts, or biometric network egress ever (`DEC-006` amended by `DEC-021`). The sole network capability is the explicit, user-triggered HTTPS `.gguf` model download with pinned SHA-256 verification.
* **Real On-Device Metal GPU Edge AI (`llama.cpp` `b13556` + Qwen3):** Run **Qwen3 1.7B** (4–6 GB RAM) or **Qwen3 4B** (8 GB+ RAM) 100% offline on Apple Metal GPU with foreground-only Jetsam protection (`DEC-007`), or stay on automatic `MockInferenceBackend` fallback without downloading weights (`DEC-025`).
* **Direct Gen 3 BLE Protocol & Lossless SQLite WAL Storage:** Native CoreBluetooth (`0x98ED`), AES-128-ECB-PKCS#7 auth persisted in Keychain, `bytesLeft`-driven incremental sync (`autoSyncOnConnect`, foreground auto-reconnect), lossless `raw_ingestion_log` archival, Gen 3 `0x5A`+`0x76` hardware hypnograms, `0x58` contributors, `0x80` artifact-filtered daytime vitals, and **`DEC-024`** 7-contributor Sleep & 3-pillar dual-window (14d/60d) Readiness scoring.
* **Native 4-Tab SwiftUI Experience (with Horizontal Swipe Navigation):** **Readiness** (`ScoreTier` & `Raw Sensors`/`Ring Burst` pills, `Readiness Contributors`, Live Daytime Vitals, interactive 7d/14d/30d trends), **Sleep** (60 FPS floating `RectangleMark` hypnogram, all-4-stage `%` breakdown & `Sleep Contributors`), **Recovery** (decluttered live `Metal GPU · Offline` streaming coaching rendered into icon-headed sections), and **Settings** (`RingConnectionView`, `EdgeAIManagerView` with visible `SHA-256 Verified` digests, `°F`/`°C`, CSV/JSON exports, and offline Raw Event Tag Inspector).

---

## Roadmap Snapshot

| Milestone | Status | Focus |
| :--- | :--- | :--- |
| **`v0.1` – `v0.3.3`** | Completed | Core BLE/Crypto, Gen 3 fast sync, SQLite WAL `v1`–`v4`, `0x5A`+`0x76` hardware hypnograms, `DEC-024` scoring calibration, Readiness/Sleep UI polish & CI |
| **`v0.4`** | **Current Release** | Phase 6B real on-device `llama.cpp` (`b13556`) + Metal GPU, RAM-recommended SHA-256 Qwen3-1.7B/4B (`/no_think`) in-app downloader (`EdgeAIManagerView`), and automatic Mock fallback (`DEC-025`) |
| **`v1.0`** | Planned *(Next)* | Background `willRestoreState` BLE sync, native `completeUnlessOpen` SQLite encryption, `AppIcon`, `increased-memory-limit` entitlement & sideload release |
| **`v2.0` / `v3.0`** | Future | Opt-in model updater, custom GGUF import, Daily Steps Counter, Workouts, iPad/macOS & Android (`v2.0`); opt-in Write to Apple Health (`v3.0`) |

See [`docs/ROADMAP.md`](docs/ROADMAP.md) for the full milestone tracker and release gates.

---

## Quick Start

### Prerequisites
* macOS 14.0+ with Swift 6.0+ (Xcode 16+ / Swift `6.1.2` or Xcode 27.3 / Swift `6.4.4`)
* **No `.gguf` model download required** to build or launch `v0.4` (download Qwen3 anytime inside **Settings → Edge AI Engine**).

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

* [**`docs/releases/RELEASE_v0.4.md`**](docs/releases/RELEASE_v0.4.md) — Current `v0.4` Edge AI release notes *(earlier releases in [`docs/releases/`](docs/releases))*
* [**`docs/ROADMAP.md`**](docs/ROADMAP.md) — Live `v0.4 → v1.0 → v2.0 → v3.0` milestone tracker
* [**`docs/TESTING.md`**](docs/TESTING.md) — Automated test suites (`152 + 58`), `MockRunner`, local verification, and physical iPhone + Gen 3 pairing runbook
* [**`docs/Math_Logic.md`**](docs/Math_Logic.md) — Shipped `DEC-024` scoring formulas, curves, and legacy `v0.3.1.1` reference
* [**`docs/Decisions Log.md`**](docs/Decisions%20Log.md) — Architecture Decision Records (`DEC-001` – `DEC-025`)
* [**`docs/Implementation Plan.md`**](docs/Implementation%20Plan.md) — Detailed phased execution plan and completed T1–T5 / Phase 6B tracks
* [**`docs/OpenRing App Engineering Docs.md`**](docs/OpenRing%20App%20Engineering%20Docs.md) — Unified PRD, Technical Design Document, and Gen 3 BLE tag catalog

---

## License & Credits

OpenRing is licensed under the **GNU General Public License Version 3 (GPLv3)** with an explicit **Section 7 Additional Permission (Apple App Store & Google Play Store Exception)** — keeping all derivative works permanently free and open-source while permitting mobile store distribution. See [**`LICENSE`**](LICENSE).

Acknowledgments: [`Th0rgal/open_oura`](https://github.com/Th0rgal/open_oura) (Oura BLE protocol research), [`ggml-org/llama.cpp`](https://github.com/ggml-org/llama.cpp) (on-device Metal GPU LLM runtime), and **Qwen3** (Apache 2.0 quantized weights).
