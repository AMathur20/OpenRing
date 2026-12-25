# OpenRing `v0.9` Release Notes

**Release Tag:** [`v0.9`](https://github.com/AMathur20/OpenRing/releases/tag/v0.9)  
**App Version:** `0.9.0` (Build `17`)  
**Previous Release:** [`v0.8`](RELEASE_v0.8.md) (`9fef51d`)  
**Decision Record:** [`DEC-033`](../Decisions%20Log.md#dec-033-v09--gen-3-raw-decoders-overnight-spo2-0x6f0x700x77-daytime-stress--opt-in-ring-feature-controls)  
**Hardware Validated:** Physical Oura Ring Gen 3 (`fw 2.10.4` / `api 1.18.0` — `0x04` Overnight SpO2 Automatic activation + `0x0B` Real Steps `0x7E`/`0x7F` capture) + macOS `OuraRingMock` Virtual Ring  

---

## Executive Summary

**OpenRing `v0.9` (`0.9.0`, build `17`, `DEC-033`)** unlocks the remaining Oura Ring Gen 3 hardware telemetry already archived in OpenRing's lossless `raw_ingestion_log` and surfaces **Overnight SpO2** and **Daytime Stress** natively offline. It upgrades the `0x6F`/`0x70` SpO2 decoder, adds 7 new Gen 3 packet decoders (`0x77`, `0x6C`, `0x43`/`0x45`/`0x61`, `0x4A`, `0x5C`, `0x6D`) plus `0x7E`/`0x7F` Real Steps ML tag labeling, adds hardware-verified opt-in **Overnight SpO2 Sensing (`0x04`)** control in **Ring Connection**, ships SQLite WAL migration `v10_spo2_and_stress` (`rawReprocessVersion = 10`), renders non-diagnostic `OvernightSpO2Card` (Sleep) and stillness-gated `DaytimeStressCard` + multi-day **Daytime Stress** trend chart (Readiness), enriches Recovery AI prompts while keeping `DEC-031` KV-cache prefix reuse intact, and adds SpO2 & Daytime Stress CSV/JSON exports.

---

## Highlights

### 1. Remaining Gen 3 `.raw` Decoders & Hardware Feature Queries (`OpenRingCore`, `OpenRingMock`)
* **Upgraded & New Packet Decoders ([`EventPayloads.swift`](../../Sources/OpenRingCore/Decoders/EventPayloads.swift), [`RingEvent.swift`](../../Sources/OpenRingCore/Decoders/RingEvent.swift)):**
  * **`0x6F` / `0x70` (`SpO2Event`):** Supports both Gen 3 multi-sample packed-header payloads (`[headerFlags][1s SpO2 bytes..., 0xFF pad]`) and single-sample legacy payloads while preserving raw bytes.
  * **`0x77` (`SpO2DCEvent`):** Structural 24-bit LE optical DC baseline stream decoder.
  * **`0x6C` (`FeatureSessionEvent`):** Semantic 3-byte & 7-byte hardware feature state transitions (e.g., `0b 01 00` / `02 03 03`).
  * **`0x43` / `0x45` / `0x61` (`RingDebugEvent`):** Structured firmware diagnostic packets with lossless printable-ASCII extraction (e.g., `"RSMode;1"`, `"hr enable"`, `"fea off"`).
  * **`0x4A` (`PPGAmplitudeEvent`), `0x5C` (`SleepSessionMetaEvent`), & `0x6D` (`SignedSensorBlockEvent`):** Structural decoders for nocturnal PPG amplitude, sleep session metadata, and 9-byte `Int16` / 13-byte `Int24` signed sensor blocks (fixing the prior `0x6D` `spo2_ibi_and_amplitude` mislabel).
  * **`0x7E` / `0x7F` (`real_steps_features_1/2 (raw)`):** Hardware testing on `fw 2.10.4` confirmed enabling Real Steps (`0x0B`) emits `"RSMode;1"` and paired 14-byte (`28 B` every `30.0 s`) high-entropy ML accelerometer feature vectors; both tags are clearly labeled in `RawTagSummary` while OpenRing continues using its calibrated `0x50` step decoder.
* **Gen 3 Feature Queries & Opt-In Controls ([`Packet.swift`](../../Sources/OpenRingCore/Protocol/Packet.swift), [`BLEEngine.swift`](../../Sources/OpenRingCore/Engine/BLEEngine.swift)):**
  * Expanded `OuraFeatureId` (`daytimeHR 0x02`, `exerciseHR 0x03`, `spo2 0x04`, `realSteps 0x0B`, `cvaPPGSampler 0x0D`) and `RingFeatureStatus`.
  * Added auth-gated, workout-excluded `queryFeatureStatus(_:)`, `queryAllFeatureStatuses()`, and `setFeatureMode(_:mode:)` with `250 ms` BLE pacing and hardware read-back verification (`2f 03 22 04 01` verified on physical Gen 3 `fw 2.10.4` → `Hardware Mode: Automatic (0x04)`).
* **Non-Diagnostic SpO2 & Stillness-Gated Stress DSP ([`SignalProcessor.swift`](../../Sources/OpenRingCore/DSP/SignalProcessor.swift)):**
  * `computeSpO2Summary`: strictly non-diagnostic (`DEC-005`, `≥ 5` valid samples) average/min/max SpO2 and **Breathing Regularity** tiers (*Optimal / Good / Fair / Variations Noted*).
  * `computeDaytimeStress`: stillness-gated 15-minute daytime autonomic buckets excluding sleep windows, active workouts, `MET ≥ 2.0`, and `motionIntensity > 0.25`; combines 45% HR, 45% HRV, and 10% peripheral skin temp with 3-bucket smoothing into 4 wellness states (*Restored / Relaxed / Engaged / Stressed*).
  * Updated `OuraRingMock` & `MockDataGenerator` to track all 5 Gen 3 feature IDs and emit synthetic `0x6F` SpO2 packets when enabled.

### 2. SQLite `v10_spo2_and_stress` Storage & KV-Safe Recovery AI Context (`OpenRingStorage`, `OpenRingAI`)
* **Additive SQLite WAL Migration `v10_spo2_and_stress` ([`DatabaseService.swift`](../../Sources/OpenRingStorage/DatabaseService.swift), [`Models.swift`](../../Sources/OpenRingStorage/Models.swift), [`SyncCoordinator.swift`](../../Sources/OpenRingStorage/SyncCoordinator.swift)):**
  * Creates `spo2_samples` plus nullable overnight SpO2 columns on `sleep_episodes` and `daily_evaluations` (`DatabaseStats.spo2Count`, zero `DEC-024` Readiness score penalty).
  * Promotes `0x43`, `0x45`, `0x4A`, `0x5C`, `0x61`, `0x6C`, `0x6D`, and `0x77` to **Recognized** in `RawTagSummary` and labels `0x7E`/`0x7F` as `real_steps_features_1/2 (raw)`.
  * Adds single-pass on-the-fly `fetchDaytimeStressSummary(forDate:)` and `fetchDaytimeStressSummaries(from:to:)` and bumps `rawReprocessVersion` `9 → 10` (strictly preserving `workout_sessions` / `workout_hr_samples`).
* **Compact Recovery AI Enrichment ([`PromptBuilder.swift`](../../Sources/OpenRingAI/Prompt/PromptBuilder.swift), [`LLMInferenceService.swift`](../../Sources/OpenRingAI/Service/LLMInferenceService.swift)):**
  * Preserves a **byte-identical `systemPrompt`** (`DEC-031` Metal KV-cache pre-warm intact) while conditionally appending compact `SpO2:` and `Yesterday Stress:` lines when recorded, enforced by an automated `DEC-005` clinical-term denylist test.

### 3. Overnight SpO2 Card, Daytime Stress Card & Multi-Day Chart, Opt-In Ring Toggle & Exports (`OpenRingUI`, `OpenRingApp`)
* **Sleep Tab — `OvernightSpO2Card` ([`OvernightSpO2Card.swift`](../../Sources/OpenRingUI/Components/OvernightSpO2Card.swift), [`SleepArchitectureView.swift`](../../Sources/OpenRingUI/Views/SleepArchitectureView.swift)):** Displays overnight average SpO2, min–max range, Breathing Regularity pill, and a clean 2-line *"No Overnight SpO2 Recorded"* empty state with a 1-tap link to Ring Features when SpO2 hasn't been recorded yet.
* **Readiness Tab — `DaytimeStressCard` & Multi-Day Chart ([`DaytimeStressCard.swift`](../../Sources/OpenRingUI/Components/DaytimeStressCard.swift), [`TrendChartsView.swift`](../../Sources/OpenRingUI/Components/TrendChartsView.swift), [`ReadinessDashboardView.swift`](../../Sources/OpenRingUI/Views/ReadinessDashboardView.swift)):** Displays today's stillness-gated autonomic stress timeline (15-min color-coded bars synced with `DateNavigationHeader`), *Restored / Relaxed / Engaged / Stressed* totals, and a new multi-day **Daytime Stress (`Restored` vs `Stressed`)** trend chart aligned to `+1 day` `paddedWindowDomain` + `.clipped()`.
* **Settings — Gen 3 Ring Features & Exports ([`RingConnectionView.swift`](../../Sources/OpenRingUI/Views/RingConnectionView.swift), [`AdvancedSettingsView.swift`](../../Sources/OpenRingUI/Views/AdvancedSettingsView.swift)):** Decluttered **Gen 3 Ring Features** section exposing the opt-in **Overnight SpO2 Sensing (`0x04`)** toggle with live hardware mode read-back & Refresh button, `SpO2 Samples` counter in Local Database stats, and **Overnight SpO2** + **Daytime Stress** CSV & JSON exports.

---

## Automated Verification

| Target / Runner | Suites | Tests | Delta vs `v0.8` | Key Coverage Added in `v0.9` |
| :--- | :-: | :-: | :-: | :--- |
| `OpenRingCoreTests` | 5 | **90** | **+4** | Multi-sample `0x6F`/`0x70`, `0x77` DC, `0x6C`, `0x43`/`0x45`/`0x61`, `0x4A`/`0x5C`/`0x6D` decoders; `computeSpO2Summary` (`DEC-005`) & stillness-gated `computeDaytimeStress`; `queryAllFeatureStatuses` & `setFeatureMode` read-back/rejection/workout-guard |
| `OpenRingMockTests` | 1 | **12** | **+1** | `OuraRingMock` 5-feature tracking + synthetic `0x6F` SpO2 emission when `0x04` enabled |
| `OpenRingStorageTests` | 1 | **55** | **+2** | `v10_spo2_and_stress` migration, `spo2_samples` persistence, `RawTagSummary` promotions + `0x7E`/`0x7F` labeling, single-pass `fetchDaytimeStressSummary(forDate:)` & multi-day queries, `rawReprocessVersion = 10` workout isolation |
| `OpenRingAITests` | 1 | **27** | **+1** | Compact `SpO2:` & `Yesterday Stress:` prompt lines, byte-identical `DEC-031` `systemPromptPrefix`, and automated `DEC-005` clinical-term denylist |
| `OpenRingUITests` | 1 | **47** | **+4** | `OpenRingVersion` (`0.9.0`/`v0.9`), `DashboardViewModel` daytime stress & multi-day trends, `SleepViewModel` overnight SpO2 hydration, `SettingsViewModel` `0x04` toggle & SpO2/Stress CSV/JSON exports |
| **SwiftPM Total (`swift test`)** | **9** | **231** | **+12** | **0 errors, 0 warnings** on Apple CLT Swift `6.1.2` and Xcode 27.3 / Swift `6.4.4` |
| Standalone `TestRunner` | 11 | **58** | — | End-to-end Swift 6 consolidated suite |
