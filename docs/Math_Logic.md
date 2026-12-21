# Math Logic

This document details OpenRing's **currently shipped `v0.3.2`–`v0.5` (`DEC-024` / `DEC-026`)** deterministic scoring algorithms and preserves the legacy `v0.3.1.1` (`DEC-016`) formulas for historical comparison.

> **Transparency Note:** Oura's Pulse Blog publishes contributor definitions, optimal physiological ranges, and qualitative score tiers, **not** proprietary internal regression weights. OpenRing therefore implements explicit, auditable, open-source contributor weights and piecewise curves in [`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift), calibrated against real multi-night Gen 3 (`fw 2.10.4`) hardware telemetry.

---

## 1. Currently Shipped (`v0.3.2` – `v0.5` / `DEC-024` & `DEC-026`)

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

### 1.2 Sleep Score v2: 7 Contributors (`SleepContributors`, $S_{\text{sleep,v2}} \in [0, 100]$)

Implemented in `SignalProcessor.computeSleepContributors(...)` ([`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift)). Each contributor $c_i \in [0, 100]$ is scored independently and combined via transparent open-source weights:

$$S_{\text{sleep,v2}} = \text{clamp}_{[0,100]}\!\left(\text{round}\!\left(\sum_{i=1}^{7} w_i \cdot c_i\right)\right), \quad \sum_{i=1}^{7} w_i = 1.00$$

| # | Contributor | Published Optimal Target | Shipped `v0.3.2` Curve ($c_i \in [0, 100]$) | Signal Source (`fw 2.10.4`) | Weight $w_i$ |
| :-: | :--- | :--- | :--- | :--- | :-: |
| 1 | **Total Sleep** | **`7–9 h`** (adults) | `100` for $T_{\text{sleep}} \in [420, 540]\text{ min}$; linear ramp `0 → 100` from `0 → 420 min`; gentle taper above `600 min` down to `80` at `≥ 720 min` | `0x5A` (`Deep + Light + REM`) | `0.30` |
| 2 | **Efficiency** | **`≥ 85%`** | `100 * clamp(efficiencyRatio / 0.85, 0, 1)` | `0x5A` asleep / `0x76` time in bed | `0.15` |
| 3 | **Deep Sleep** | **`13–23%`** of total sleep *(blended with duration)* | `60%` ratio score `clamp(deepPct / 0.13, 0, 1)` + `40%` duration floor `clamp(deepMin / 60.0, 0, 1)` (saturates at `100` across `13–23%` & `≥ 60 min`) | `0x5A` (`stage == .deep`) | `0.15` |
| 4 | **REM Sleep** | **`20–25%`** of total sleep | `100 * clamp(remPct / 0.20, 0, 1)` | `0x5A` (`stage == .rem`) | `0.15` |
| 5 | **Latency** | **`10–20 min`** *(U-curve)* | `100` for $L \in [10, 20]\text{ min}$; `< 10 min`: linear `60` at `0m` → `100` at `10m` (sleep deprivation crash); `> 20 min`: linear `100` at `20m` → `0` at `≥ 90m`; `85` neutral if `nil` | `computeSleepLatencyMinutes` (`0x76` → first asleep `0x5A` epoch) | `0.08` |
| 6 | **Timing** | Midpoint **`12:00 AM – 3:00 AM`** | Local midpoint $m \in [0, 24)$: `100` for $m \in [0.0, 3.0]$; `-15 pts/hr` circular distance outside `[0, 3]`, clamped `[0, 100]`; `85` neutral if `nil` | `computeLocalMidpointHours` (`0x76` start/end) | `0.07` |
| 7 | **Restfulness** | Low wake-ups & quiet sleep | Starts at `100`; deducts `12 pts` per wake transition/hour above `0.5/hr` and `10 pts` per high-motion burst ratio unit, clamped `[0, 100]` | `computeWakeTransitionsPerHour` (`0x5A` + `0x72`/`0x6A` motion) | `0.10` |

* **Hardware Cross-Check (`0x58` `sleep_summary_4`):** Decoded as `SleepSummaryContributors(rawScores: [UInt8])` in [`EventPayloads.swift`](../Sources/OpenRingCore/Decoders/EventPayloads.swift) / [`RingEvent.swift`](../Sources/OpenRingCore/Decoders/RingEvent.swift) (e.g., `[73, 96, 99, 76, 86, 71, 71]` from real hardware capture) and marked **Recognized** in `RawTagSummary`.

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
* **No Direct Step Penalty:** Readiness does not penalize previous-day step counts (Daily Steps Counter is tracked independently for `v2.0` per `DEC-022`).

#### D. Composite Score & Qualitative Tiers (`ScoreTier`)
$$S_{\text{readiness,v2}} = \text{clamp}_{[0,100]}\!\left(\text{round}\!\left(0.45 \cdot \text{Recovery} + 0.35 \cdot \text{Sleep} + 0.20 \cdot \text{BodyBalance}\right)\right)$$

| Score Range | `ScoreTier` Case | UI Label |
| :--- | :--- | :--- |
| **`85 – 100`** | `.optimal` | **Optimal** |
| **`70 – 84`** | `.good` | **Good** |
| **`60 – 69`** | `.fair` | **Fair** |
| **`0 – 59`** | `.payAttention` | **Pay Attention** |

#### E. Persistence, Pre-Night Prompt Alignment & Storage Touchpoints (`v4` & `v5`)
* [`DatabaseService.swift`](../Sources/OpenRingStorage/DatabaseService.swift) (`v4_dec024_scoring_v2` & `v5_respiratory_rate` idempotent migrations) & [`Models.swift`](../Sources/OpenRingStorage/Models.swift) persist `rhr_baseline_60d`, `hrv_baseline_60d`, `sleep_duration_baseline_14d`, `sleep_duration_baseline_60d`, `recovery_index_hours`, `sleep_contributors_json`, `readiness_contributors_json`, `nocturnal_respiratory_rate`, and `respiratory_rate_baseline` on `daily_evaluations` (plus `average_respiratory_rate` on `sleep_episodes`), preserved across AI synthesis writes (`LLMInferenceService`) and automatically backfilled on launch (`org.openring.rawReprocessVersion = 4`).
* **Pre-Night EMA Prompt Alignment (`v0.5` / `DEC-026`):** `LLMInferenceService.synthesizeDailyRecovery` fetches `DatabaseService.fetchPreviousDailyEvaluation(before:)` and passes `priorEvaluation` into [`PromptBuilder.swift`](../Sources/OpenRingAI/Prompt/PromptBuilder.swift) so LLM RHR, HRV, and respiratory-rate deltas reflect uncontaminated pre-night 14-day EMAs rather than post-night updated baselines.

---

### 1.4 Heuristic Sleep Stage Fallback (`DEC-011` / `DEC-022`)
Used only when post-wake hardware `0x5A`/`0x4B`/`0x4E` hypnograms have not yet arrived (Gen 3 `fw 2.10.4` typically finalizes `0x5A`/`0x76`/`0x58` ~3–4 hours post-wake). Open threshold classifier in [`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift) using `0x72`/`0x6A` motion (`madTmean / 200.0`) + HR vs. nocturnal median:
* `motion > 0.30` → **Awake**
* `HR <= 0.95 × median` & `motion < 0.05` → **Deep**
* `HR > 1.05 × median` & `motion < 0.15` → **REM**
* Otherwise → **Light**

---

## 2. Legacy Reference (`v0.3.1.1` / `DEC-016` — Retained for Backwards Compatibility)

Legacy `SignalProcessor.computeReadinessScore` and `SignalProcessor.computeSleepScore` remain compiled in [`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift) for backwards compatibility with earlier tests and pre-evaluation fallbacks:

* **Legacy Readiness (`v0.1` – `v0.3.1.1`):**
  $$S_{\text{readiness}} = 100 - \left(0.35 \cdot \Delta\text{RHR} + 0.35 \cdot \Delta\text{HRV} + 0.15 \cdot \Delta\text{Temp} + 0.15 \cdot (100 - E_{\text{sleep}})\right)$$
  *(Single 14-day EMA; penalized only elevated RHR with no deadband, suppressed HRV, upward temperature `> +0.50 °C`, and efficiency `< 100%`.)*
* **Legacy Sleep Score (`DEC-016`, `v0.1` – `v0.3.1.1`):**
  $$S_{\text{sleep}} = P_{\text{duration}}\,(35\text{ pts} \le 7\text{ h}) + P_{\text{efficiency}}\,(30\text{ pts} \le 85\%) + P_{\text{deep}}\,(20\text{ pts} \le 90\text{ m}) + P_{\text{rem}}\,(15\text{ pts} \le 90\text{ m})$$
