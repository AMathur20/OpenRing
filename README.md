# OpenRing

> **An offline-first, zero-telemetry, local-first iOS client for Oura Ring hardware (primarily Gen 3).**

OpenRing restores device sovereignty by establishing an offline BLE bridge directly between your Oura Ring’s flash memory and your iPhone. It bypasses cloud accounts and recurring subscription paywalls — running natively in Swift 6 & SwiftUI with local SQLite WAL persistence, deterministic digital signal processing (DSP), and real on-device Metal GPU Edge AI coaching with zero biometric egress.

> [!NOTE]
> **Current Release ([`v1.0`](https://github.com/AMathur20/OpenRing/releases/tag/v1.0) / `1.0.0`, build `18`):** **Production Sideload Release** (`DEC-034`) — ships full CoreBluetooth `willRestoreState` background BLE sync (`OpenRingAppDelegate` + bounded 25 s drain & WAL checkpoint), native Apple hardware AES-256 SQLite Data Protection (`SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION`) + verified 100,000-sample on-disk WAL scale benchmark (`< 250 MB/yr`, `< 50 ms` 30d queries), automated Zero-Telemetry Biometric Air-Gap & `DEC-005`/`DEC-014` audit ([`SECURITY_AND_PRIVACY_AUDIT.md`](docs/SECURITY_AND_PRIVACY_AUDIT.md)), custom `1024×1024` App Icon + `#0D1117` Launch Screen, and clean `Config/OpenRing.xcconfig` local signing — with **234 Swift Testing tests (`91/12/56/27/48`) + 58 `TestRunner` tests** (0 warnings). **No `.gguf` download is required to build or run.** See [`docs/releases/RELEASE_v1.0.md`](docs/releases/RELEASE_v1.0.md).

---

## Core Highlights

* **Zero-Telemetry Biometric Air-Gap:** Zero analytics, cloud accounts, or biometric network egress ever (`DEC-006` amended by `DEC-021`). The sole network capability is the explicit, user-triggered HTTPS `.gguf` model download with pinned SHA-256 verification.
* **Real On-Device Metal GPU Edge AI (`llama.cpp` `b13556` + Qwen3):** Run Apache 2.0 **Qwen3 1.7B** (`~1.11 GB`, 4–6 GB RAM) or **Qwen3 4B** (`~2.50 GB`, 8 GB+ RAM) 100% offline on Apple Metal GPU with live latency/memory telemetry, foreground-only Jetsam protection (`DEC-007`), pre-night EMA prompt accuracy, and a live **Active Model** dropdown with automatic `MockInferenceBackend` fallback (`DEC-025`, `DEC-026`).
* **Direct Gen 3 BLE Protocol & Lossless SQLite WAL Storage:** Native CoreBluetooth (`0x98ED`), AES-128-ECB-PKCS#7 auth persisted in Keychain, `0x25`-gated provisioning, live `0x0D` charging telemetry, opt-in `0x22` feature queries & Overnight SpO2 (`0x04`) control, bounded `4096 B` TLV reassembly, `bytesLeft`-driven incremental sync (`autoSyncOnConnect`, foreground auto-reconnect), persistent `0x42` clock anchor, lossless `raw_ingestion_log` archival (`v1`–`v10` WAL), Gen 3 `0x5A`+`0x76` hardware hypnograms, `0x50`/`0x47`/`0x6B` activity/step decoders, `0x6F`/`0x70`/`0x77` SpO2 & optical DC decoders, `0x43`/`0x45`/`0x4A`/`0x5C`/`0x61`/`0x6C`/`0x6D` telemetry/diagnostic decoders, `0x6A` nocturnal respiratory rate, and **`DEC-024`/`DEC-030`** 7-contributor Sleep & 3-pillar dual-window (14d/60d) Readiness scoring.
* **Native 5-Tab SwiftUI Experience (with Horizontal Swipe Navigation):** **Readiness** (`ScoreTier`, `Raw Sensors`/`Ring Burst` & live Charging pills, `Readiness Contributors`, `DailyStepsCard` with 24h bar chart & goal progress, stillness-gated `DaytimeStressCard`, Live Daytime Vitals, interactive 7d/14d/30d trends incl. multi-day Daytime Stress), **Sleep** (flicker-free atomic hypnogram with scroll-safe scrubbing, all-4-stage `%` breakdown, `OvernightSpO2Card` & `Sleep Contributors`), **Workouts** (ring-gated live Gen 3 `0x22`/`0x73` Exercise HR streaming with dropdown picker, 5 HR zones, opt-in screen awake, crash recovery & `WorkoutDetailSheet`), **Recovery** (decluttered `Metal GPU · Offline` streaming coaching rendered into icon-headed sections + 3-step Load/Prefill/Decode telemetry strip), and **Settings** (`RingConnectionView` with opt-in Overnight SpO2 Sensing, `EdgeAIManagerView`, `Temperature Units`, `Distance Units`, `Daily Step Goal`, inline `Age` & `HeartRateZonesView`, `AboutOpenRingView`, `AdvancedSettingsView`).

---

## Roadmap Snapshot

| Milestone | Status | Focus |
| :--- | :--- | :--- |
| **`v0.1` – `v0.6`** | Completed | Core BLE/Crypto, Gen 3 fast sync, SQLite WAL `v1`–`v6`, `0x5A`+`0x76` hypnograms, `DEC-024` scoring, Phase 6B `llama.cpp` (`b13556`) Metal GPU + Qwen3-1.7B/4B + `increased-memory-limit`, morning-to-burst alignment, `0x6A` respiratory rate, live `0x0D` charging & stale-coaching detection |
| **`v0.7` – `v0.7.6`** | Completed | Daily Steps Counter (`v0.7`), Sleep & Readiness Firmware Calibration + Mini Calendar (`v0.7.5`, `DEC-030`), and Edge AI Latency Optimization (`v0.7.6`, `DEC-031`: conditional morning preload, KV-cache prefix reuse, compact prompt, Flash Attention + `n_ctx=1024`, 3-step telemetry strip) |
| **`v0.8`** | Completed | **5th Tab — Workout Tracking** (`DEC-032`: hardware-verified Gen 3 `0x22`/`0x73`/`0x74` live Exercise HR streaming, motion/harmonic rejection, `v9_workout_sessions` crash recovery, Age + 5 HR Zones in Settings, compact AI workout context & CSV/JSON exports) |
| **`v0.9`** | Completed | **Gen 3 Decoders, Overnight SpO2 & Daytime Stress** (`DEC-033`: multi-sample `0x6F`/`0x70` SpO2 & `0x77`/`0x6C`/`0x43`/`0x45`/`0x61`/`0x4A`/`0x5C`/`0x6D` decoders, opt-in `0x04` SpO2 toggle, `v10_spo2_and_stress`, `OvernightSpO2Card`, stillness-gated `DaytimeStressCard` & multi-day chart, KV-safe AI context & CSV/JSON exports) |
| **`v1.0`** | **Current Release** | **Production Sideload Release** (`DEC-034`: `willRestoreState` background BLE sync, native Apple AES-256 SQLite Data Protection + 100k WAL scale benchmark, verified Zero-Telemetry Biometric Air-Gap audit, custom `1024×1024` App Icon + Launch Screen & `.xcconfig` local signing) |
| **`v2.0` / `v3.0`** | Planned *(Next)* | Opt-in model updater, custom GGUF import, App Store, iPad/macOS & Android (`v2.0`); opt-in Write to Apple Health & Oura Ring Gen 4/5 support (`v3.0`) |

See [`docs/ROADMAP.md`](docs/ROADMAP.md) for the full milestone tracker and release gates.

---

## Quick Start

### Prerequisites
* macOS 14.0+ with Swift 6.0+ (Xcode 16+ / Swift `6.1.2` or Xcode 27.3 / Swift `6.4.4`)
* **No `.gguf` model download required** to build or launch `v1.0` (download Qwen3 anytime inside **Settings → Edge AI Engine**).

### Run on iPhone (Xcode)
1. Copy [`Config/LocalSigning.xcconfig.example`](Config/LocalSigning.xcconfig.example) to `Config/LocalSigning.xcconfig` (gitignored) and set `DEVELOPMENT_TEAM = <YOUR_TEAM_ID>`.
2. Open [`OpenRing.xcodeproj`](OpenRing.xcodeproj) in Xcode *(SwiftPM resolves the official `llama.xcframework` `b13556` `ios-arm64` + `macos-arm64_x86_64` binary automatically)*.
3. Select your physical iPhone (`ios-arm64`) and press **`Cmd+R`**. Follow [`docs/TESTING.md`](docs/TESTING.md#5-physical-iphone-sideload--oura-ring-gen-3-pairing) for pairing, sync, and optional on-device Qwen3 download.

### Run Automated Tests & Virtual Mock Ring
```bash
swift test
```
For full dual-toolchain CLI verification, the 58-test standalone `TestRunner`, `MockRunner` virtual BLE ring instructions, and local hygiene checks, see [**`docs/TESTING.md`**](docs/TESTING.md). You can also pre-download Qwen3 weights from the CLI with [`scripts/download_model.sh`](scripts/download_model.sh) (`--compact` or `--standard`).

---

## Documentation

* [**`docs/releases/RELEASE_v1.0.md`**](docs/releases/RELEASE_v1.0.md) — Current `v1.0` release notes *(earlier releases incl. [`RELEASE_v0.9.md`](docs/releases/RELEASE_v0.9.md) and [`RELEASE_v0.8.md`](docs/releases/RELEASE_v0.8.md) in [`docs/releases/`](docs/releases))*
* [**`docs/SECURITY_AND_PRIVACY_AUDIT.md`**](docs/SECURITY_AND_PRIVACY_AUDIT.md) — Verified `v1.0` Zero-Telemetry Biometric Air-Gap, SQLite AES-256 Data Protection & `DEC-005` wellness audit
* [**`docs/ROADMAP.md`**](docs/ROADMAP.md) — Live `v1.0 → v2.0 → v3.0` milestone tracker
* [**`docs/TESTING.md`**](docs/TESTING.md) — Automated test suites (`234 + 58`), `MockRunner`, local verification, and physical iPhone + Gen 3 pairing runbook
* [**`docs/Math_Logic.md`**](docs/Math_Logic.md) — Shipped `DEC-030` / `DEC-024` / `DEC-026` scoring formulas (`0x58`/`0x4C` parity, `0x6A` respiratory rate) & legacy reference
* [**`docs/Decisions Log.md`**](docs/Decisions%20Log.md) — Architecture Decision Records (`DEC-001` – `DEC-034`)
* [**`docs/Implementation Plan.md`**](docs/Implementation%20Plan.md) — Detailed phased execution plan and completed tracks through `v0.5.5`
* [**`docs/OpenRing App Engineering Docs.md`**](docs/OpenRing%20App%20Engineering%20Docs.md) — Unified PRD, Technical Design Document, and Gen 3 BLE tag catalog

---

## License & Credits

OpenRing is licensed under the **GNU General Public License Version 3 (GPLv3)** with an explicit **Section 7 Additional Permission (Apple App Store & Google Play Store Exception)** — keeping all derivative works permanently free and open-source while permitting mobile store distribution. See [**`LICENSE`**](LICENSE).

Acknowledgments: [`Th0rgal/open_oura`](https://github.com/Th0rgal/open_oura) (Oura BLE protocol research), [`ggml-org/llama.cpp`](https://github.com/ggml-org/llama.cpp) (on-device Metal GPU LLM runtime), and **Qwen3** (Apache 2.0 quantized weights).
