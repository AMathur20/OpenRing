# OpenRing `v0.4` (`0.4.0`) Release Notes

> [!NOTE]
> Superseded by **[`v0.5`](RELEASE_v0.5.md)** (`0.5.0`, build `10`), which adds live Edge AI performance/memory profiling (`phys_footprint`, TTFT, tok/s, `< 5 s` indicator), pre-night `priorEvaluation` EMA prompt alignment, `0x6A` nocturnal respiratory rate in Readiness Body Balance (`v5_respiratory_rate`), structural decoders (`0x49`/`0x4C`/`0x4F`/`0x44`/`0x6F`/`0x70`), persistent `0x42` clock anchor, `PacketReassemblyEngine` cap & `0x25`-gated provisioning, and `AboutOpenRingView` (`DEC-026`). The historical `v0.4` release notes are preserved below.

**Release Version:** `v0.4` (`0.4.0`, build `9`)  
**Release Tag:** [`v0.4`](https://github.com/AMathur20/OpenRing/releases/tag/v0.4)  
**Builds On:** [`v0.3.3`](RELEASE_v0.3.3.md) (`1eaf8f8`), [`v0.3.2`](RELEASE_v0.3.2.md) (`8e1ca28`), [`v0.3.1.1`](RELEASE_v0.3.1.1.md) (`88c3a95`), [`v0.3.1`](RELEASE_v0.3.1.md) (`36ab9d4`), [`v0.3`](RELEASE_v0.3.md) (`689b76c`), [`v0.2-testable`](RELEASE_v0.2.md) (`e3f3a7a`), & [`v0.1-testable`](RELEASE_v0.1.md) (`c3b9226`)  
**Target Platforms:** iOS 17.0+ (`ios-arm64`), macOS 14.0+ (`macos-arm64_x86_64`)  
**Toolchain:** Swift 6 (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`; verified with 0 errors / 0 warnings on **both** Apple CLT Swift `6.1.2` / Xcode 16 and Xcode 27.3 / Swift `6.4.4`)  
**License:** GNU General Public License v3.0 (with Apple App Store & Google Play Exception)  
**Hardware Validated:** Physical Oura Ring Gen 3 (`oura_A038F8A7331B`, firmware `2.10.4` / API `1.18.0` / bootloader `1.0.1` / BT stack `5.0.12`) + macOS `OuraRingMock` Virtual Ring  

---

## Executive Summary

**OpenRing `v0.4` (`0.4.0`, build `9`)** completes **Phase 6B — Real On-Device Edge AI** (`DEC-025`). OpenRing now links the official `ggml-org/llama.cpp` **`b13556`** Metal GPU `llama.xcframework`, pairs it with an explicit, user-triggered, SHA-256-verified in-app model downloader for **Apache 2.0 Qwen3** models (**`Qwen3-1.7B-Q4_K_M` ~1.11 GB Compact** for 4–6 GB RAM iPhones and **`Qwen3-4B-Q4_K_M` ~2.50 GB Standard** for 8 GB+ RAM iPhones) running in low-latency `/no_think` ChatML mode, and falls back seamlessly to `MockInferenceBackend` whenever no `.gguf` weight file is downloaded or selected — with zero app restart required and **zero biometric data egress**.

> [!NOTE]
> **Scope Transparency (`v0.4` vs. Upcoming Milestones — see [`ROADMAP.md`](../ROADMAP.md)):**
> - **Biometric Air-Gap Preserved (`DEC-006` / `DEC-021` / `DEC-025`):** No `.gguf` model is bundled in git or required to build/run in Xcode. The sole network capability in OpenRing is the explicit, user-triggered HTTPS model download with pinned SHA-256 verification; biometric data never leaves your device.
> - **Next Up (`v1.0` — Production Sideload Release, Phase 8):** Full `willRestoreState` background BLE sync, native Apple `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` SQLite encryption at rest, `Assets.xcassets` + 1024×1024 `AppIcon`, and formal biometric zero-egress audit.

---

## What's New Since `v0.3.3` (`1eaf8f8`)

### 1. Real `llama.cpp` (`b13556`) + Apple Metal GPU Runtime (`OpenRingAI`, `Package.swift`)
* **Official `llama.xcframework` Binary Target:** Added `.binaryTarget(name: "llama", ...)` in [`Package.swift`](../../Package.swift) pointing to `ggml-org/llama.cpp` release **`b13556`** (`ios-arm64` + `macos-arm64_x86_64`, SHA-256 `69cd0d4adffb062a25022afb906d685096f6025b3b28eecf74ec611d58970c63`, linking `Metal`, `Accelerate`, `c++`, and `Foundation`).
* **Real Metal GPU C-API Backend (`LlamaCppBackend.swift`):** Wrapped behind `#if canImport(llama)` so SwiftPM/Xcode link real Metal GPU inference (`isSimulated == false`) while standalone `swiftc` builds continue compiling cleanly with 0 warnings:
  * Loads GGUF weights via `LLAMA_LOAD_MODE_MMAP` with `n_gpu_layers = 99`, `n_ctx = 2048`, `n_batch = 512`, GGUF magic-byte validation (`0x47 0x47 0x55 0x46`), and non-deprecated `b13556` `llama_batch_ext_*` + `llama_process(..., LLAMA_PROCESS_TYPE_DECODE, ...)`.
  * Uses Qwen3 non-thinking sampling (`temp = 0.6`, `top_p = 0.9`, `top_k = 40`, `min_p = 0.05`), UTF-8-safe `llama_token_to_piece` detokenization, streaming `ThinkingTagStreamFilter`, cooperative `Task.isCancelled` termination, and deterministic `llama_free`/`llama_model_free` unload on background transition or iOS memory warnings (`DEC-007`).

### 2. Curated Apache 2.0 Qwen3 Catalog & Explicit In-App Downloader (`DEC-025`)
* **RAM-Matched Model Catalog (`EdgeModelCatalog.swift`, `scripts/download_model.sh`):**
  * **Compact (`4–6 GB` RAM):** `Qwen3-1.7B-Q4_K_M.gguf` (`1,107,409,472` bytes / `~1.11 GB`, Apache 2.0, `/no_think`, immutable `unsloth/Qwen3-1.7B-GGUF` commit `d7f544ee...`, SHA-256 `b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897`).
  * **Standard (`8 GB+` RAM, `>= 7.5 GB`):** `Qwen3-4B-Q4_K_M.gguf` (`2,497,281,312` bytes / `~2.50 GB`, Apache 2.0, `/no_think`, immutable `unsloth/Qwen3-4B-GGUF` commit `22c9fc8a...`, SHA-256 `f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a`).
* **Streaming SHA-256 Downloader (`ModelDownloadManager.swift`):** `@MainActor ObservableObject` performing explicit user-triggered `URLSessionDownloadDelegate` downloads into `Application Support/openring/models/` with `isExcludedFromBackup = true`, streaming 1 MB-chunked `CryptoKit.SHA256` verification (never loading 2.5 GB into RAM), cancel/retry/delete controls, and `UserDefaults` active-model persistence.
* **Qwen3 `/no_think` ChatML Prompting & Dynamic Fallback (`PromptBuilder.swift`, `LLMInferenceService.swift`):**
  * Defaults to `.qwen3NoThink` ChatML format (`<|im_start|>... /no_think` with pre-closed `<think>\n\n</think>`) plus `stripThinkingTags(_:)`, while preserving `.llama3` legacy formatting.
  * `LLMInferenceService.configureActiveModel(descriptor:fileURL:)` and `subscribeRuntimeSnapshots()` switch seamlessly between real on-device Qwen3 (`LlamaCppBackend`, lazy-loaded on foreground synthesis) and `MockInferenceBackend` fallback with zero app restart, while preserving all 7 `v4` `DailyEvaluationRecord` columns on SQLite commit.

### 3. Edge AI Manager UI, Structured Recovery Coaching, Swipe Navigation & Repo Cleanup (`OpenRingUI`, `OpenRingApp`, `scripts`)
* **Dedicated `EdgeAIManagerView.swift` with Visible SHA-256 Verification:** Navigated from **Settings → Edge AI Engine**, displaying device RAM (`EdgeModelCatalog.devicePhysicalMemoryGB`), the `"Recommended"` tier badge, zero-telemetry privacy notice, live Download / Progress / Cancel / `"Verifying SHA-256..."` / Active / Use Model / Delete / Retry states, an instant **Simulated Fallback** toggle, and a **SHA-256 Integrity block** on every model card (green **`SHA-256 Verified`** badge when downloaded, copyable 64-character monospaced pinned digest, and 1-tap **Copy SHA-256** button).
* **Decluttered Live `RecoveryCoachView` & Structured `TypewriterTextCard`:** Removed the redundant second engine box on Tab 3 — showing either a single compact simulated fallback card with a 1-tap **"Download On-Device Model"** CTA, or straight into the coaching card carrying an emerald **`Metal GPU · Offline`** badge when Qwen3 is active (with `.padding(.bottom, 36)` clearance above iOS 26's Liquid Glass tab bar). Added `TypewriterTextCard.parseCoachingSections(from:)` to split inline or multi-line **`Autonomic Load`**, **`Sleep Architecture`**, and **`Actionable Recovery Protocol`** headings into icon-headed sections (complemented by blank-line formatting in `PromptBuilder`), and updated `MockInferenceBackend.backendDisplayName` to `"Simulated AI (Offline Fallback)"`.
* **Horizontal 4-Tab Swipe Navigation (`MainTabView.swift`):** Added horizontal drag-gesture switching across `Readiness ↔ Sleep ↔ Recovery ↔ Settings` with light haptics while preserving the native tab bar and guarding against accidental switches during `HypnogramChartView` scrubbing.
* **CLI Download Script & Workflow Cleanup:** Updated [`scripts/download_model.sh`](../../scripts/download_model.sh) with `--compact` / `--standard` + pinned SHA-256 verification, and removed GitHub Actions workflow automation (`.github/workflows/ci.yml`) in favor of local dual-toolchain & Xcode `ios-arm64` verification (see [`docs/TESTING.md`](../TESTING.md#4-local-verification--project-hygiene)).

---

## Automated Test Suite Verification

Verified with **0 errors and 0 compiler warnings** on **both** **Apple CLT / Swift `6.1.2` (Xcode 16)** and **Xcode 27.3 / Swift `6.4.4`** (`-swift-version 6`, `SWIFT_STRICT_CONCURRENCY = complete`):

### 1. SwiftPM Swift Testing Targets (`152 tests in 9 suites — 0 failed`)
| Test Target | Suites | Tests | Delta vs `v0.3.3` | Coverage Highlights |
| :--- | :---: | :---: | :---: | :--- |
| `OpenRingCoreTests` | 5 | **64** | — | `DEC-024` `ScoreTier` / `SleepContributors` / `ReadinessContributors` / `updateEMA60d`, `0x58` 7-byte decoder, `0x5A`+`0x76`, `0x6A`/`0x72`/`0x60`/`0x75`, FIFO BLE pump, DSP |
| `OpenRingMockTests` | 1 | **10** | — | Deterministic clock-anchored 190-event stream, MTU chunking, odd response tags, multi-page `bytesLeft` sync |
| `OpenRingStorageTests` | 1 | **36** | — | `v3` → `v4` SQLite migration & contributor JSON persistence, Recovery Index, 14d vs. 60d EMA cascade, `0x58` metadata, `0x5A`+`0x76` assembly, `0x80` filter, 30-day `<10 ms` benchmark |
| `OpenRingAITests` | 1 | **16** | +5 | Linked with real `llama.xcframework` `b13556`; `EdgeModelCatalog` RAM recommendation & pinned metadata, `ModelDownloadManager` streaming SHA-256 pass/tamper-reject + `isExcludedFromBackup` + delete/selection, `PromptBuilder` Qwen3 `/no_think`, blank-line section prompts & `stripThinkingTags`, `LLMInferenceService` dynamic Mock fallback & backend switching |
| `OpenRingUITests` | 1 | **26** | +3 | `OpenRingVersion` (`0.4.0`/`v0.4`), `testCoachingSectionParserInlineAndMultiline`, `testSettingsLiveEdgeAIRuntimeSnapshotObservation`, `testEdgeModelCatalogRecommendationIntegration`, `TrendRange` domains, all-4-stage sleep %, `OvernightDataSource`, `ScoreTier` & contributors |
| **Total** | **9** | **152** | **+8** | **152 Passed, 0 Failed** |

### 2. Standalone Consolidated `TestRunner` (`58 Passed, 0 Failed`)
* All **58** consolidated tests pass (updated for default Qwen3 ChatML `/no_think` prompt + `.llama3` legacy compatibility) with **0 errors, 0 warnings**; 30-day SQLite range query benchmark (8,640 samples) completes in **`< 1.0 ms`** (target `< 10.0 ms`).

---

## Upcoming Milestones ([`ROADMAP.md`](../ROADMAP.md))

* **`v1.0` — Production Sideload Release (Phase 8 — Next Up):** Full `willRestoreState` background BLE sync (`<30 s`, `30–60 MB` RAM), native Apple `SQLITE_OPEN_FILEPROTECTION_COMPLETEUNLESSOPEN` encryption at rest, `Assets.xcassets` + 1024×1024 `AppIcon`, `com.apple.developer.kernel.increased-memory-limit` entitlement, and formal biometric zero-egress audit.
* **`v2.0` — Future:** Opt-in similar-size model updater, custom `.gguf` model swapping via Files, **Daily Steps Counter**, 5th Workout Tracking tab, iPad/macOS adaptive layouts, and Android client.
* **`v3.0` — Apple Health Integration:** Opt-in **Write to Apple Health (HealthKit)** — local on-device write of sleep stages, RHR, HRV, skin temperature, and steps with zero cloud egress.
