# OpenRing `v0.8` Release Notes

**Release Tag:** [`v0.8`](https://github.com/AMathur20/OpenRing/releases/tag/v0.8)  
**App Version:** `0.8.0` (Build `16`)  
**Previous Release:** [`v0.7.6`](RELEASE_v0.7.6.md) (`d75b1fe`)  
**Decision Record:** [`DEC-032`](../Decisions%20Log.md#dec-032-5th-tab--workout-tracking-hardware-verified-gen-3-exercise-hr-0x220x730x74-v9_workout_sessions--5-zone-hr-preferences)  
**Hardware Validated:** Physical Oura Ring Gen 3 (`fw 2.10.4` / `api 1.18.0` — 45s `0x22` probe + live walking workouts on iPhone) + macOS `OuraRingMock` Virtual Ring  

---

## Executive Summary

**OpenRing `v0.8` (`0.8.0`, build `16`, `DEC-032`)** introduces the dedicated **5th Tab — Workouts** (`Readiness | Sleep | Workouts | Recovery | Settings`), powered by hardware-verified Gen 3 **Exercise HR** BLE streaming (`2f 03 22 03 02` start / `2f 03 22 03 00` guaranteed LED-off stop) and a first-principles **`0x73` (`ehr_trace_event`)** PPG+ACM spectral peak decoder with motion-artifact and harmonic rejection. It adds crash-safe SQLite WAL `v9_workout_sessions` persistence, Age-based Tanaka Max HR + manual override + **5 standard heart rate zones** in Settings, compact Recovery AI workout context, and lossless Workouts CSV/JSON exports.

---

## Highlights

### 1. Hardware-Verified Gen 3 Exercise HR Protocol & Motion-Canceling DSP (`OpenRingCore`, `OpenRingMock`)
* **Verified on Physical Gen 3 (`fw 2.10.4`):**
  * **Start:** `2f 03 22 03 02` (`SetFeatureModeExt(.exerciseHR, .requested)`) → ACK `23 03 00` → green LED **ON** (`hr enable`, `EHR_mode:2,2`, `PPG_cont;25`).
  * **Stop:** `2f 03 22 03 00` (`SetFeatureModeExt(.exerciseHR, .off)`) → ACK `23 03 00` → green LED **OFF** (`fea off`, `EHR_mode:0,0`).
  * **Packet Decoders ([`EventPayloads.swift`](../../Sources/OpenRingCore/Decoders/EventPayloads.swift), [`RingEvent.swift`](../../Sources/OpenRingCore/Decoders/RingEvent.swift)):** Decoded **`0x73` (`ehr_trace_event`)** (paired 4+1 peak 512-pt FFT green PPG & accelerometer cadence spectra emitted every ~6s) and **`0x74` (`ehr_acm_intensity_event`)** (2s motion intensity bins).
* **Paired Window Merging & Motion/Harmonic Rejection ([`BLEEngine.swift`](../../Sources/OpenRingCore/Engine/BLEEngine.swift), [`SignalProcessor.swift`](../../Sources/OpenRingCore/DSP/SignalProcessor.swift)):**
  * `mergePairedEhrTraceWindows` combines each `(even, odd)` `±1.5s` `0x73` pair into a single 5-peak window before scoring (preventing solitary #5 noise/harmonic tail peaks from emitting false Zone 5 spikes) and preserves exact ring-clock spacing across batched micro-polls.
  * `EhrSpectralTracker` filters weak noise (`amplitude < 3`), penalizes `0.5× / 1× / 2×` accelerometer cadence artifacts (`±12s`), applies a cold-start physiological prior (`45–155 bpm`), and suppresses sudden single-window harmonic jumps.
  * `BLEEngine` enforces strict mutual exclusion with `0x10` history sync, preserves `lastSyncedRingTimestamp` via a workout-local cursor, auto-rearms Exercise HR on mid-workout reconnect, enforces a 4-hour LED safety cap, and keeps the **Workout HR (`0x22`) Probe (~45s)** available under Advanced Diagnostics.
* **5-Zone HR & Expenditure DSP:** Added `HeartRateZone` (`Z1` Warm-Up `<60%`, `Z2` Fat Burn `60–69%`, `Z3` Aerobic `70–79%`, `Z4` Threshold `80–89%`, `Z5` Peak `≥90%`), Tanaka `defaultMaxHeartRate(ageYears:)`, gap-clamped `accumulateHRZones`, Karvonen `%HRR → MET` `estimateWorkoutActiveCalories`, and `OuraRingMock` `0x73` live workout simulation.

### 2. SQLite `v9_workout_sessions`, Crash Recovery & Compact AI Context (`OpenRingStorage`, `OpenRingAI`)
* **Additive SQLite WAL Migration `v9_workout_sessions` ([`DatabaseService.swift`](../../Sources/OpenRingStorage/DatabaseService.swift), [`Models.swift`](../../Sources/OpenRingStorage/Models.swift)):**
  * Creates `workout_sessions` + `workout_hr_samples` (`FOREIGN KEY ... ON DELETE CASCADE`) with non-cascading `ON CONFLICT(sessionId) DO UPDATE` checkpoints, 8 ring-safe `WorkoutActivityType` cases (`Running`, `Walking`, `Cycling`, `HIIT`, `Yoga`, `Hiking`, `Rowing`, `Other` — excluding strength/lifting for ring safety), `DatabaseStats.workoutCount`, and promotes `0x73`/`0x74` to **Recognized** in `RawTagSummary`.
  * `SyncCoordinator.reprocessStoredRawPackets()` strictly isolates workout tables.
* **Crash-Safe Checkpointing & Lock-Screen Resilience:** Wall-clock `Date()` active duration minus `pauseIntervals`, atomic WAL checkpoints every 15s / 15 samples + on Pause/Resume/disconnect/background, and an interactive relaunch recovery banner (**Resume / Save & Finish / Discard**) calling `ensureExerciseHRStopped()`.
* **Compact Recovery AI Context & Preload Guard ([`PromptBuilder.swift`](../../Sources/OpenRingAI/Prompt/PromptBuilder.swift), [`LLMInferenceService.swift`](../../Sources/OpenRingAI/Service/LLMInferenceService.swift)):**
  * Keeps `PromptBuilder.systemPrompt` **byte-identical** (`DEC-031` Metal KV-cache pre-warm intact) while appending at most 1 compact line/day for completed workouts `≥ 5m` (zero Readiness score penalty per `DEC-024`, workout calories scoped strictly to Workouts + AI context).
  * `LLMInferenceService.setWorkoutActive(_:)` suppresses morning Qwen3 Metal preload while a workout is active to preserve Jetsam headroom.

### 3. 5th Tab (`Workouts`), Age & 5-Zone HR Preferences & Exports (`OpenRingUI`, `OpenRingApp`)
* **5-Tab Shell ([`MainTabView.swift`](../../Sources/OpenRingUI/Views/MainTabView.swift)):** Ordered **`Readiness | Sleep | Workouts | Recovery | Settings`** with Liquid Glass–safe horizontal swipe across all 5 tabs, hoisted `WorkoutViewModel`, single-consumer BLE fan-out, and a tappable `LIVE · XX bpm` return banner when viewing other tabs.
* **Workouts UI ([`WorkoutsView.swift`](../../Sources/OpenRingUI/Views/WorkoutsView.swift), [`WorkoutLiveCard.swift`](../../Sources/OpenRingUI/Components/WorkoutLiveCard.swift), [`WorkoutDetailSheet.swift`](../../Sources/OpenRingUI/Views/WorkoutDetailSheet.swift)):**
  * Native dropdown **Workout Type** menu (eliminating horizontal swipe conflicts), ring-gated **Start Live Workout** CTA (no manual fallback), live BPM + Zone 1–5 pill, 3-column metrics, opt-in **Keep Screen Awake** toggle (`isIdleTimerDisabled` reset on pause/finish/background/tab-leave), clipped `Swift Charts` HR curve, zero-`GeometryReader` stacked zone bar, Pause/Resume + Finish confirmation, reusable graphical mini-calendar `DateNavigationHeader`, and atomic `WorkoutDetailSheet` with full HR timeline, 5-zone breakdown, and delete confirmation.
* **Settings Age, 5-Zone Heart Rate Ranges & Exports ([`SettingsView.swift`](../../Sources/OpenRingUI/Views/SettingsView.swift), [`HeartRateZonesView.swift`](../../Sources/OpenRingUI/Views/HeartRateZonesView.swift), [`AdvancedSettingsView.swift`](../../Sources/OpenRingUI/Views/AdvancedSettingsView.swift)):**
  * Inline **Age** picker directly under **Settings → Preferences**, dedicated **Heart Rate Zones** view (Tanaka Max HR, optional Manual Max HR override `120–220 bpm`, and all **5 standard heart rate zones** with live BPM ranges), `Workouts` count in Local Database stats, and **Workouts (CSV / JSON)** exports (`openring-workouts.csv`, `openring-workouts.json`).

---

## Automated Verification

| Target / Runner | Suites | Tests | Delta vs `v0.7.6` | Key Coverage Added in `v0.8` |
| :--- | :-: | :-: | :-: | :--- |
| `OpenRingCoreTests` | 5 | **86** | **+8** | Real `fw 2.10.4` `0x73`/`0x74` decoders, `EhrSpectralTracker` ACM cadence & harmonic/spike rejection, 5-zone Tanaka & Karvonen kcal DSP, `0x22` probe v2/45s & live `0x22`/`0x73` stream exclusivity/reconnect/LED-off |
| `OpenRingMockTests` | 1 | **11** | **+1** | End-to-end `OuraRingMock` live `0x22 → 0x73` micro-poll workout streaming |
| `OpenRingStorageTests` | 1 | **53** | **+1** | `v9_workout_sessions` migration, non-cascading checkpoints, cascade delete, active-session crash recovery, `workoutCount`, reprocess isolation, 8 ring-safe activity types |
| `OpenRingAITests` | 1 | **26** | **+2** | Compact workout prompt lines (preserving byte-identical `DEC-031` KV prefix) & `setWorkoutActive(true)` preload suppression |
| `OpenRingUITests` | 1 | **43** | **+5** | `OpenRingVersion` (`0.8.0`/`v0.8`), 5-tab order, `HeartRateZonePreference` Age+override+5 zones, `WorkoutViewModel` lifecycle/recovery/delete, Workouts CSV/JSON exports, `0x22` probe UI guard |
| **SwiftPM Total (`swift test`)** | **9** | **219** | **+17** | **0 errors, 0 warnings** on Apple CLT Swift `6.1.2` and Xcode 27.3 / Swift `6.4.4` |
| Standalone `TestRunner` | 11 | **58** | — | End-to-end Swift 6 consolidated suite |
