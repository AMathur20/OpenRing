# Math Logic

This document details OpenRing's **currently shipped (`DEC-024`, `DEC-026`, `DEC-028`, `DEC-030`)** deterministic scoring algorithms and preserves the legacy `v0.3.1.1` (`DEC-016`) formulas for historical comparison.

> **Transparency Note:** OpenRing implements explicit, auditable, 100% offline scoring in [`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift). On finalized Gen 3 **Ring Burst** nights, `DEC-030` reads the ring's own decoded `0x58` (`SleepSummaryContributors`) and `0x4C` (`firmwareSleepScore`) directly for exact hardware parity (`5/5` exact matches, `MAE = 0.17 pts` across a 5-night physical `fw 2.10.4` audit); on morning **Raw Sensors** nights (before Ring Burst arrives), OpenRing runs recalibrated open-source fallback curves (`MAE = 3.0 pts`) backed by un-downsampled 30-second motion/fragmentation metrics.

---

## 1. Currently Shipped (`DEC-024` / `DEC-026` / `DEC-028` / `DEC-030`)

### 1.1 Standard, Clinically Grounded Signal Primitives
1. **HRV (rMSSD):** Standard time-domain parasympathetic HRV metric (Task Force 1996 / Shaffer & Ginsberg 2017) — root mean square of successive **originally adjacent** normal-to-normal IBI differences (`350...1800 ms` in `SignalProcessor.computeRmssd`, `300...2000 ms` in `0x80` ingestion, with adjacent-beat jump rejection `|diff| <= 300 ms`).
2. **Sleep Efficiency (`efficiencyRatio`):** Standard polysomnography (PSG) definition:
   $$\text{Sleep Efficiency} = \frac{\text{Deep} + \text{Light} + \text{REM}}{\text{Total Time in Bed}}$$
3. **Dual-Window Rolling EMAs:** Standard sports-science personal baseline tracking (e.g., Plews et al.):
   * **14-Day Fast EMA (`updateEMA14d`):**
     $$B_{14}(t) = \alpha_{14} \cdot x(t) + (1 - \alpha_{14}) \cdot B_{14}(t-1), \quad \alpha_{14} = \frac{2}{15} \approx 0.1333$$
   * **60-Day Slow EMA (`updateEMA60d`):**
     $$B_{60}(t) = \alpha_{60} \cdot x(t) + (1 - \alpha_{60}) \cdot B_{60}(t-1), \quad \alpha_{60} = \frac{2}{61} \approx 0.0328$$

---

### 1.2 Sleep Score v3: Exact Ring Burst Parity & Calibrated 7-Contributor Fallback (`DEC-030`, $S_{\text{sleep}} \in [0, 100]$)

Implemented in `SignalProcessor.computeSleepContributors(...)` ([`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift)), [`EventPayloads.swift`](../Sources/OpenRingCore/Decoders/EventPayloads.swift), and [`DailyEvaluationEngine.swift`](../Sources/OpenRingStorage/DailyEvaluationEngine.swift):

#### A. Finalized Ring Burst Precedence (`0x58` + `0x4C` — Exact Firmware Parity)
Validated against a 5-night physical Gen 3 `fw 2.10.4` audit (`2026-12-19`–`2026-12-23`, `openring-sleep-audit.txt`):
* **`0x58` (`SleepSummaryContributors.toSleepContributors()`):** Maps the ring's 7-byte contributor vector `[c0, c1, c2, c3, c4, c5, c6]` in verified firmware order **`[Total (35%), Deep (10%), REM (10%), Efficiency (10%), Latency (10%), Restfulness (15%), Timing (10%)]`**.
* **`0x4C` (`SleepSummary2.firmwareSleepScore`, byte 11):** Stores the ring's overall firmware Sleep Score (`79, 75, 72, 63, 76` across the 5 audit nights), matching the weighted `0x58` composite at **`MAE = 0.17 pts`** (`5/5` exact integer matches).
* When `SleepEpisodeRecord.firmwareContributors` is present on a finalized Ring Burst episode, `DailyEvaluationEngine` adopts `firmwareContributors` and `firmwareSleepScore` (falling back to `firmwareContributors.compositeScore` if `0x4C` is absent).

#### B. Calibrated Fallback Curves (`DEC-030` — Morning Raw Sensors / Missing `0x58`)
When `0x58` has not yet arrived, each contributor $c_i \in [0, 100]$ is computed using `DEC-030` fallback curves calibrated against the 5-night physical audit (`MAE = 3.0 pts`) and combined with the verified firmware weights:

$$S_{\text{sleep}} = \text{clamp}_{[0,100]}\!\left(\text{round}\!\left(\sum_{i=1}^{7} w_i \cdot c_i\right)\right), \quad \sum_{i=1}^{7} w_i = 1.00$$

| # | Contributor | Calibrated `DEC-030` Fallback Curve ($c_i \in [0, 100]$) | Signal Source (`fw 2.10.4`) | Weight $w_i$ |
| :-: | :--- | :--- | :--- | :-: |
| 1 | **Total Sleep** | `0` at $T_{\text{sleep}} \le 110\text{ min}$; linear `(sleepMin - 110) / 4.0` from `110 → 510 min` (`8h 30m`); `100` for `[510, 600] min`; gentle taper above `600 min` down to `80` at `≥ 720 min` | `0x5A` or heuristic (`Deep + Light + REM`) | `0.35` |
| 2 | **Deep Sleep** | `100 * clamp(deepMin / 80.0, 0, 1)` (`≥ 80 min` → `100`) | `0x5A` / heuristic (`stage == .deep`) | `0.10` |
| 3 | **REM Sleep** | `100 * clamp(remMin / 110.0, 0, 1)` (`≥ 110 min` → `100`) | `0x5A` / heuristic (`stage == .rem`) | `0.10` |
| 4 | **Efficiency** | `100 * clamp((efficiencyRatio - 0.50) / 0.44, 0, 1)` (`≤ 50%` → `0`, `≥ 94%` → `100`) | Asleep / Time in Bed | `0.10` |
| 5 | **Latency** | U-curve: `< 10 min`: `20 + 80 * (L / 10)`; `100` for `[10, 20] min`; `> 20 min`: `max(0, 100 * (1 - (L - 20) / 55))` (`0` at `≥ 75 min`); `75` neutral if `nil` | Raw 30s `rawLatencyMinutes` (`0x5A` pre-downsampling) or 5m fallback | `0.10` |
| 6 | **Restfulness** | `clamp(100 - 7.5 * max(0, wakesPerHr - 0.5) - 35.0 * max(0, highMotionBurstRatio - 0.05), 0, 100)` | Raw 30s `rawWakeTransitionsPerHour` (`0x5A`) & raw 30s `0x72`/`0x6A` `rawHighMotionBurstRatio` | `0.15` |
| 7 | **Timing** | Local midpoint $m \in [0, 24)$: `100` for `12:00 AM – 2:15 AM` ($m \in [0.0, 2.25]$); `-22 pts/hr` circular distance `min(m - 2.25, 24 - m)` outside `[0, 2.25]`, clamped `[0, 100]`; `75` neutral if `nil` | `computeLocalMidpointHours` (`0x76` / episode bounds) | `0.10` |

* **Raw 30-Second Fidelity (`v8_sleep_firmware_calibration`):** `SyncCoordinator` computes `rawLatencyMinutes` and `rawWakeTransitionsPerHour` on un-downsampled 30-second `0x5A` arrays *before* 5-minute hypnogram downsampling (preserving brief `0.5–2.5 min` awakenings) and computes `rawHighMotionBurstRatio` directly from raw 30-second `0x72`/`0x6A` frames (`> 0.30`) rather than 5-minute averaged bins.
* **Nocturnal Vital Isolation (`DEC-030`):** `SyncCoordinator` tags `0x5D` (`"hrv_0x5D"`) vs. daytime/green-PPG `0x80` (`"ibi_0x80"`) in `biometric_samples.source`; `DailyEvaluationEngine` restricts nocturnal RHR, HRV, Recovery Index, and fallback motion calculations to `source != "ibi_0x80"` when `0x5D` rows are present, preventing `0x80` green-PPG spikes from distorting nocturnal lowest HR.

---

### 1.3 Readiness Score v2: 3 Pillars & Multi-Window Baselines (`ReadinessContributors`, $S_{\text{readiness,v2}} \in [0, 100]$)

Implemented in `SignalProcessor.computeReadinessContributors(...)` ([`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift)) and orchestrated in [`DailyEvaluationEngine.swift`](../Sources/OpenRingStorage/DailyEvaluationEngine.swift):

#### A. Recovery Pillar (`45%` weight)
$$\text{Recovery} = 0.40 \cdot c_{\text{HRVBalance}} + 0.35 \cdot c_{\text{RHR}} + 0.25 \cdot c_{\text{RecoveryIdx}}$$

* **HRV Balance (`hrvBalanceScore`):** Blends **`60%` acute** (`nightlyHrv` vs. `hrvBaseline14d`) + **`40%` multi-week trend** (`hrvBaseline14d` vs. `hrvBaseline60d`). Scores `100` at or above baseline with proportional decay below baseline, clamped `[0, 100]`.
* **Resting Heart Rate with Deadband (`rhrScore`):** Let $\Delta_{\text{RHR}} = \text{RHR}_{\text{night}} - \text{RHR}_{\text{baseline}}$:
  * **Deadband:** $\lvert \Delta_{\text{RHR}} \rvert \le 2.5\text{ bpm} \implies c_{\text{RHR}} = 100$ (removes normal `1–2 bpm` night-to-night jitter penalties).
  * **Elevated RHR (`> +2.5 bpm`):** `-12 pts/bpm` above `+2.5 bpm`.
  * **Markedly Suppressed RHR (`< -10.0 bpm` outlier guard):** `-5 pts/bpm` below `-10.0 bpm`.
* **Recovery Index — "6-Hour Rule" / Hammock Curve (`recoveryIndexScore`, `recoveryIndexHours`):**
  * `computeRecoveryIndexHours(nocturnalHeartRates:sleepStartMs:sleepEndMs:)` locates the timestamp $t_{\text{minHR}}$ of the lowest smoothed nocturnal `0x5D` HR within $[t_{\text{start}}, t_{\text{end}}]$ and computes $R_{\text{post}} = (t_{\text{end}} - t_{\text{minHR}}) / 3{,}600{,}000.0$ hours.
  * Scores **`100`** when $R_{\text{post}} \ge 6.0\text{ h}$; decays linearly from `100` at `6.0 h` down to `40` at `≤ 0.5 h` (`85` neutral if `nil`).

#### B. Sleep Pillar (`35%` weight)
$$\text{Sleep} = 0.65 \cdot S_{\text{sleep,v2}} + 0.35 \cdot c_{\text{SleepBalance}}$$

* **Previous Night (`previousNightSleepScore`):** Directly uses $S_{\text{sleep,v2}} \in [0, 100]$.
* **Sleep Balance (`sleepBalanceScore`):** Compares `sleepDurationBaseline14d` (minutes) against `max(sleepDurationBaseline60d, 420.0)` minutes — `100` at `≥ 100%`, linear decay below.

#### C. Body Balance Pillar (`20%` weight)
$$\text{BodyBalance} = \begin{cases} 0.65 \cdot c_{\text{Temp}} + 0.35 \cdot c_{\text{Resp}} & \text{if } c_{\text{Resp}} \neq \text{nil} \\ c_{\text{Temp}} & \text{otherwise} \end{cases}$$

* **Two-Sided Skin Temperature Deviation (`temperatureScore`):**
  * $\lvert \Delta T \rvert \le 0.50\,^\circ\text{C}$ ($\pm 0.9\,^\circ\text{F}$) $\implies c_{\text{Temp}} = 100$.
  * Penalizes **both upward AND downward** deviations beyond `±0.50 °C` at `-10 pts` per `0.10 °C` excess, clamped `[0, 100]`.
* **Nocturnal Respiratory Rate (`respiratoryRateScore`, live in `v0.5` via `0x6A` `sleep_period_info`):**
  * `SyncCoordinator` aggregates valid `0x6A` `breathRatePerMin` (`b[4] / 8.0`, filtered to physiological `8.0...28.0 brpm`) medians across each sleep episode's `[startTime, endTime]` window (both live sync and `reprocessStoredRawPackets()`), persisting `sleep_episodes.average_respiratory_rate`.
  * `DailyEvaluationEngine` maintains a 14-day rolling EMA (`daily_evaluations.respiratory_rate_baseline`) and passes both into `SignalProcessor.computeReadinessContributors(nightlyRespiratoryRate:respiratoryRateBaseline:)`: $\lvert \Delta \rvert \le 1.0\text{ brpm} \implies 100$; `-15 pts/brpm` beyond `±1.0 brpm` (gracefully falls back to `BodyBalance = c_Temp` when `0x6A` respiratory rate is absent).
* **No Direct Step Penalty:** Readiness does not penalize previous-day step counts (Daily Steps Counter shipped independently in `v0.7` per `DEC-022`/`DEC-029`, while `PromptBuilder` optionally surfaces recent activity load for Recovery coaching).

#### D. Composite Score & Qualitative Tiers (`ScoreTier`)
$$S_{\text{readiness,v2}} = \text{clamp}_{[0,100]}\!\left(\text{round}\!\left(0.45 \cdot \text{Recovery} + 0.35 \cdot \text{Sleep} + 0.20 \cdot \text{BodyBalance}\right)\right)$$

| Score Range | `ScoreTier` Case | UI Label |
| :--- | :--- | :--- |
| **`85 – 100`** | `.optimal` | **Optimal** |
| **`70 – 84`** | `.good` | **Good** |
| **`60 – 69`** | `.fair` | **Fair** |
| **`0 – 59`** | `.payAttention` | **Pay Attention** |

#### E. Persistence, Pre-Night Prompt Alignment & Storage Touchpoints (`v4` – `v8`)
* [`DatabaseService.swift`](../Sources/OpenRingStorage/DatabaseService.swift) (`v4_dec024_scoring_v2`, `v5_respiratory_rate`, `v6_ai_synthesis_metadata`, `v7_activity_steps`, and `v8_sleep_firmware_calibration` idempotent migrations) & [`Models.swift`](../Sources/OpenRingStorage/Models.swift) persist 60-day baselines, contributor JSON, respiratory rate, AI synthesis source metadata, `activity_intervals`, `biometric_samples.source` (`"hrv_0x5D"` / `"ibi_0x80"`), and `sleep_episodes` firmware/raw-30s fields (`firmwareSleepScore`, `firmwareContributorsJson`, `rawWakeTransitionsPerHour`, `rawLatencyMinutes`, `rawHighMotionBurstRatio`), automatically self-healed on launch via `org.openring.rawReprocessVersion = 9`.
* **Pre-Night EMA Prompt Alignment (`v0.5` / `DEC-026`):** `LLMInferenceService.synthesizeDailyRecovery` fetches `DatabaseService.fetchPreviousDailyEvaluation(before:)` and passes `priorEvaluation` into [`PromptBuilder.swift`](../Sources/OpenRingAI/Prompt/PromptBuilder.swift) so LLM RHR, HRV, and respiratory-rate deltas reflect uncontaminated pre-night 14-day EMAs rather than post-night updated baselines.

---

### 1.4 Heuristic Sleep Stage Fallback (`v0.6` `DEC-028`, Replaces Legacy `±5%` Classifier)
Used only on morning **Raw Sensors** syncs before post-wake hardware `0x5A`/`0x76`/`0x58` Ring Burst arrives (~3–4 hours post-wake). Implemented in `SignalProcessor.classifyNocturnalSleepStages(epochs:)` & `aggregateNocturnalVitals(...)` ([`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift), inspired by [`Th0rgal/open_oura`](https://github.com/Th0rgal/open_oura) / `ecore`):
* **Within-Night Percentile & Ultradian Staging:** Replaces the legacy fixed `±5%` HR band (`v0.3.1`–`v0.5.5`) with within-night HR percentiles (`p18/p25/p28/p50/p70/p78/p92`) separated around median nocturnal HR (`p50 ± 0.5 bpm`), circadian first-half Deep / post-onset REM weighting, optional HRV confirmation, and 3-epoch interior temporal smoothing (preserving onset latency and high-motion Awake bursts `motionIntensity > 0.30`).
* **Stillness-Gated Nocturnal Vitals:** Excludes high-motion awake spikes (`motionIntensity > 0.30`) when computing nocturnal lowest HR and mean rMSSD whenever calm nocturnal `0x5D` samples exist.

---

## 2. Legacy Reference (`v0.3.1.1` / `DEC-016` — Retained for Backwards Compatibility)

Legacy `SignalProcessor.computeReadinessScore` and `SignalProcessor.computeSleepScore` remain compiled in [`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift) for backwards compatibility with earlier tests and pre-evaluation fallbacks:

* **Legacy Readiness (`v0.1` – `v0.3.1.1`):**
  $$S_{\text{readiness}} = 100 - \left(0.35 \cdot \Delta\text{RHR} + 0.35 \cdot \Delta\text{HRV} + 0.15 \cdot \Delta\text{Temp} + 0.15 \cdot (100 - E_{\text{sleep}})\right)$$
  *(Single 14-day EMA; penalized only elevated RHR with no deadband, suppressed HRV, upward temperature `> +0.50 °C`, and efficiency `< 100%`.)*
* **Legacy Sleep Score (`DEC-016`, `v0.1` – `v0.3.1.1`):**
  $$S_{\text{sleep}} = P_{\text{duration}}\,(35\text{ pts} \le 7\text{ h}) + P_{\text{efficiency}}\,(30\text{ pts} \le 85\%) + P_{\text{deep}}\,(20\text{ pts} \le 90\text{ m}) + P_{\text{rem}}\,(15\text{ pts} \le 90\text{ m})$$
