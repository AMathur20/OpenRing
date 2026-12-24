# OpenRing `v0.7.6` Release Notes

**Release Tag:** [`v0.7.6`](https://github.com/AMathur20/OpenRing/releases/tag/v0.7.6)  
**App Version:** `0.7.6` (Build `15`)  
**Previous Release:** [`v0.7.5`](RELEASE_v0.7.5.md) (`1432140`)  
**Decision Record:** [`DEC-031`](../Decisions%20Log.md#dec-031-edge-ai-latency-optimization-conditional-morning-preload-system-prompt-kv-cache-reuse-compact-prompt--metal-flash-attention)  
**Hardware Validated:** Physical iPhone (`ios-arm64`, Apple Metal GPU) running `Qwen3-4B-Q4_K_M` (`llama.cpp` `b13556`)  

---

## Executive Summary

**OpenRing `v0.7.6` (`0.7.6`, build `15`, `DEC-031`)** cuts on-device Edge AI Recovery synthesis latency in half (**`13.14s` → `6.48s`** warm on `Qwen3-4B-Q4_K_M`, **`-31%` Peak RAM**) via conditional morning launch/sync model preloading, system-prompt KV-cache pre-warming & prefix reuse (`llama_memory_seq_rm`), a compact token-efficient prompt format, explicit Metal Flash Attention + `n_ctx = 1024`, and a 3-step **Load · Prefill · Decode** performance strip in the Recovery card.

---

## Measured Physical iPhone Benchmarks (`Qwen3-4B-Q4_K_M`)

| Stage | `v0.7.5` (Cold) | `v0.7.6` (Warm / Cached) | Improvement |
| :--- | :---: | :---: | :--- |
| **Total Latency** | `13.14s` | **`6.48s`** | **-6.66s (2.0× faster)** |
| **Load** | ~`4.0s` (hidden in TTFT) | **`Warm` (`0.00s`)** | Eliminated off tap during morning sync |
| **Prefill** | ~`3.4s` (`696` tok) | **`0.07s`** (`KV 521/522` regen) / ~`1.2s` (new day) | **-98%** regen, **~-65%** new day |
| **Decode** | `5.70s` (`103 tok` @ `18.1 tok/s`) | **`6.39s`** (`118 tok` @ **`18.5 tok/s`**) | At unified-memory bandwidth floor for 2.5 GB weights |
| **Peak Physical RSS** | `474.7 MB` | **`329.1 MB`** | **-145.6 MB (-31%)** from `n_ctx = 1024` + Flash Attention |

> For sub-5-second total synthesis, `Qwen3-1.7B-Q4_K_M` (~1.11 GB) remains selectable anytime under **Settings → Advanced Options → Edge AI Engine**.

---

## Highlights

### 1. Conditional Morning Launch/Sync Preload (`LLMInferenceService`, `OpenRingApp`)
* **Overnight-Pending Guard (`preloadModelIfAwaitingOvernightData`):** Warms the configured on-device GGUF model on Metal GPU in parallel with morning BLE reconnect/auto-sync **only** when today (`yyyy-MM-dd` local) has **neither** a `DailyEvaluationRecord` **nor** a `SleepEpisodeRecord` yet — so routine daytime app opens never load multi-gigabyte weights unnecessarily.
* **Jetsam & Lifecycle Safety (`DEC-007`):** Strictly foreground-only; cancels and unloads cleanly if the app backgrounds or switches models mid-preload; coalesces seamlessly if the user taps Synthesize while preload is still in flight; suppresses preloading after `didReceiveMemoryWarning` until the user switches models.

### 2. System-Prompt KV-Cache Pre-Warm & Prefix Reuse (`LlamaCppBackend`, `InferenceBackend`, `PromptBuilder`)
* **KV Pre-Warm During Preload (`prewarmPromptPrefix`):** Immediately after loading weights during morning preload, `LlamaCppBackend` pre-evaluates `PromptBuilder.systemPromptPrefix(format: .qwen3NoThink)` into sequence 0's Metal KV cache (also warming Metal compute shaders and faulting mmap pages off the user-tap critical path).
* **Token-Level Prefix Reuse (`llama_memory_seq_rm`):** On every `generate()` call, `LlamaCppBackend` computes `reusablePrefixTokenCount(cached:prompt:)` (leaving at least 1 trailing prompt token for logits), validates `llama_memory_seq_pos_min`/`max`, trims only suffix positions `>= reused`, and prefills only the uncached dynamic tokens.

### 3. Compact Prompt Format & Metal Flash Attention (`PromptBuilder`, `LlamaCppBackend`)
* **Compact `Key: Value` Biometrics Block:** Moved static target definitions (`Sleep >=7h, Efficiency >=85%, Deep >=90m, REM >=90m, Recovery Index >=6.0h, Scores >=85/100`) into the KV-cached `systemPrompt` and replaced verbose 4-column Markdown pipes with concise `Key: Value` lines carrying the exact same metrics, pre-night EMA baselines, deltas, and daily activity load.
* **Metal Flash Attention + `n_ctx = 1024`:** Explicitly set `ctxParams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED` and trimmed default `contextLength` from `2048` → `1024`, cutting peak physical footprint by **~145 MB**.

### 4. Step-by-Step Recovery Performance Strip (`InferencePerformanceMetrics`, `TypewriterTextCard`)
* Upgraded the Recovery card's live telemetry card into 3 distinct step tiles (**Load** `Warm / Preloaded` vs `Xs / Cold start`, **Prefill** `Xs` with **`KV <reused>/<total>`** hit counter, and **Decode** `Xs` with true autoregressive `tok/s` excluding load & prefill), plus header `Warm` pill and `Now <RSS>` / `Peak <RSS>` memory indicators.

---

## Automated Verification

| Target / Runner | Suites | Tests | Delta vs `v0.7.5` | Key Coverage Added in `v0.7.6` |
| :--- | :-: | :-: | :-: | :--- |
| `OpenRingCoreTests` | 5 | **78** | — | `DEC-030` 5/5 exact firmware parity, calibrated `0x50`/`0x47`/`0x6B` activity, BLE/crypto/DSP |
| `OpenRingMockTests` | 1 | **10** | — | MTU chunking, odd Gen 3 opcodes, today-anchored `0x42`, 4-stage packing |
| `OpenRingStorageTests` | 1 | **52** | — | SQLite WAL `v1`–`v8`, `SleepFirmwareAuditBuilder`, `0x80` isolation, `v7` activity |
| `OpenRingAITests` | 1 | **24** | **+3** | Conditional morning preload guards (missing vs. present eval/sleep, background, `memoryWarning`), cold vs. preloaded step timings & KV cache stats, `PromptBuilder.systemPromptPrefix` & `reusablePrefixTokenCount` boundary checks |
| `OpenRingUITests` | 1 | **38** | — | `OpenRingVersion` (`0.7.6`/`v0.7.6`), mini calendar, activity/sleep exports, chart alignment |
| **SwiftPM Total (`swift test`)** | **9** | **202** | **+3** | **0 errors, 0 warnings** on Apple CLT Swift `6.1.2` and Xcode 27.3 / Swift `6.4.4` |
| Standalone `TestRunner` | 11 | **58** | — | Updated compact `PromptBuilder` assertions |
