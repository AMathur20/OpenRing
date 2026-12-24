# OpenRing `v0.7.5` Release Notes

**Release Tag:** [`v0.7.5`](https://github.com/AMathur20/OpenRing/releases/tag/v0.7.5)  
**App Version:** `0.7.5` (Build `14`)  
**Previous Release:** [`v0.7`](RELEASE_v0.7.md) (`43d538e`)  
**Decision Record:** [`DEC-030`](../Decisions%20Log.md#dec-030-sleep--readiness-firmware-calibration-0x580x4c-exact-ring-burst-parity-recalibrated-fallback-curves-raw-30s-metrics-0x80-nocturnal-hr-isolation--firmware-audit-export)  
**Hardware Validated:** Physical Oura Ring Gen 3 (`fw 2.10.4` / `api 1.18.0`, 5-night `openring-sleep-audit.txt` firmware ground-truth verification) + macOS `OuraRingMock` Virtual Ring  

---

## Executive Summary

**OpenRing `v0.7.5` (`0.7.5`, build `14`, `DEC-030`)** calibrates **Sleep & Readiness accuracy** directly against your Oura Ring Gen 3's own firmware ground-truth summaries, adds a read-only **Sleep Firmware Audit (.txt)** export, upgrades historical date switching to a compact **graphical mini calendar** across Readiness, Sleep, and Recovery, and fixes trailing Y-axis crowding across all four Readiness trend charts.

---

## Highlights

### 1. Exact Ring Burst Sleep Parity (`0x58` + `0x4C`) & Calibrated Morning Curves (`OpenRingCore`)
* **Verified `0x58` → `0x4C` Gen 3 Firmware Formula (`MAE = 0.17 pts` across 5 real nights):**
  * Mapped `0x58` (`SleepSummaryContributors`) byte order to **`[Total (35%), Deep (10%), REM (10%), Efficiency (10%), Latency (10%), Restfulness (15%), Timing (10%)]`** via `toSleepContributors()` and aliased `0x4C` byte 11 as `SleepSummary2.firmwareSleepScore` — matching all 5 audited nights (`79, 75, 72, 63, 76`) to the exact integer.
  * On Ring Burst (`0x5A` + `0x58` + `0x4C`), OpenRing now surfaces the ring's exact firmware Sleep Score and all 7 firmware contributors directly (eliminating the previous `+18` to `+26` point overstatement on fragmented/short nights).
* **Recalibrated Morning (`Raw Sensors`) Fallback Curves (`MAE = 3.0 pts`):**
  * Updated `SignalProcessor.computeSleepContributors` weights (`35/10/10/10/10/15/10`) and realistic physiological floors (`Total 110–510m`, `Efficiency 50–94%`, `Deep 80m`, `REM 110m`, tighter `Latency` / `Timing` / `Restfulness` penalties) so morning pre-burst scores align tightly with afternoon Ring Burst.

### 2. Raw 30-Second Fragmentation/Motion Fidelity & `0x80` Nocturnal HR Isolation (`OpenRingStorage`)
* **Additive SQLite WAL Migration `v8_sleep_firmware_calibration` ([`DatabaseService.swift`](../../Sources/OpenRingStorage/DatabaseService.swift)):**
  * Adds `biometric_samples.source` and 5 nullable calibration columns on `sleep_episodes` (`firmwareSleepScore`, `firmwareContributorsJson`, `rawWakeTransitionsPerHour`, `rawLatencyMinutes`, `rawHighMotionBurstRatio`).
* **Pre-Downsampling 30s Metrics ([`SyncCoordinator.swift`](../../Sources/OpenRingStorage/SyncCoordinator.swift)):**
  * Computes `rawLatencyMinutes` and `rawWakeTransitionsPerHour` on full 30-second `0x5A` epochs *before* 5-minute hypnogram downsampling (recovering brief `0.5–2.5 min` awakenings that majority-voting previously erased) and captures raw 30-second `0x72`/`0x6A` nocturnal motion burst ratios.
* **Nocturnal `lowestHR` / Readiness Isolation ([`DailyEvaluationEngine.swift`](../../Sources/OpenRingStorage/DailyEvaluationEngine.swift)):**
  * Tags `0x5D` nocturnal samples `"hrv_0x5D"` and daytime/green-PPG `0x80` samples `"ibi_0x80"`, isolating nocturnal `lowestHR`, `avgHR`, `avgRmssd`, and `RecoveryIndexHours` from noisy `0x80` outlier dips.
* **Automatic Launch Self-Heal (`rawReprocessVersion = 9`):**
  * Replays `0x49`/`0x4C`/`0x4F`/`0x58` and re-tags `biometric_samples` cleanly on launch so all stored past nights auto-calibrate without a manual re-sync.
* **Read-Only Sleep Firmware Audit Export ([`SleepFirmwareAudit.swift`](../../Sources/OpenRingStorage/SleepFirmwareAudit.swift)):**
  * Added **Settings → Advanced Options → Export Sleep Firmware Audit (.txt)** (`openring-sleep-audit.txt`) comparing OpenRing computed nights side-by-side against archived `0x49`/`0x4C`/`0x4F`/`0x58`/`0x76` summaries and raw 30s `0x5A`/`0x72`/`0x6A` telemetry.

### 3. Mini Graphical Calendar Date Picker & Readiness Chart Polish (`OpenRingUI`)
* **Reusable `DateNavigationHeader` ([`DateNavigationHeader.swift`](../../Sources/OpenRingUI/Components/DateNavigationHeader.swift)):**
  * Replaces duplicated date steppers across **Readiness**, **Sleep**, and **Recovery** (and ready for `v0.8` Workouts) with a tappable center date pill that opens a compact native graphical mini calendar sheet (`DatePicker` `.graphical`) constrained to synced dates, with a 1-tap **Latest** shortcut and automatic nearest-day snapping on gap taps.
* **Uniform Axis Breathing Room on All 4 Readiness Trend Charts ([`TrendChartsView.swift`](../../Sources/OpenRingUI/Components/TrendChartsView.swift)):**
  * Extended all 4 charts (`Readiness & Sleep`, `14d Baselines (RHR & HRV)`, `Temperature Offset Trend`, and `Daily Steps`) to a unified `+1 day` `paddedWindowDomain` with `.chartPlotStyle { $0.clipped() }` and consistent trailing `.chartYAxis` styling so latest points/bars never crowd Y-axis labels and all 4 charts align day-for-day.

---

## Automated Verification

| Target / Runner | Suites | Tests | Delta vs `v0.7` | Key Coverage Added in `v0.7.5` |
| :--- | :-: | :-: | :-: | :--- |
| `OpenRingCoreTests` | 5 | **78** | +1 | 5/5 exact `0x58` → `0x4C` firmware Sleep Score parity (`79, 75, 72, 63, 76`), `DEC-030` calibrated curves & 5-night fallback MAE check |
| `OpenRingMockTests` | 1 | **10** | — | MTU chunking, odd Gen 3 opcodes, today-anchored `0x42`, 4-stage packing |
| `OpenRingStorageTests` | 1 | **52** | +5 | `SleepFirmwareAuditBuilder` (2 tests), `v8_sleep_firmware_calibration` round-trip, Dec 22 exact firmware score (`63`) + raw 30s latency/wakes/motion, `0x80` nocturnal `lowestHR` isolation |
| `OpenRingAITests` | 1 | **21** | — | Daily activity-load prompt enrichment, `llama.xcframework` `b13556`, memory-warning notice, Qwen3 `/no_think`, SHA-256 |
| `OpenRingUITests` | 1 | **38** | +2 | `OpenRingVersion` (`0.7.5`/`v0.7.5`), `exportSleepFirmwareAuditToText`, `DateNavigationHeader` calendar range & nearest-date snapping |
| **SwiftPM Total (`swift test`)** | **9** | **199** | **+8** | **0 errors, 0 warnings** on Apple CLT Swift `6.1.2` and Xcode 27.3 / Swift `6.4.4` |
| Standalone `TestRunner` | 11 | **58** | — | End-to-end Swift 6 consolidated suite |
