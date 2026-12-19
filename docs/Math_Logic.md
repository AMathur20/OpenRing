# Math Logic

This document separates OpenRing's **currently shipped `v0.3.1.1` (`DEC-016`) formulas** from the **planned `v0.3.2` (`DEC-024`) scoring calibration** aligned with Oura's published methodology.

---

## 1. Currently Implemented (`v0.3.1.1` / `DEC-016` — Shipped Baseline)

### 1.1 Standard, Clinically Grounded Definitions
1. **HRV (rMSSD):** Standard time-domain parasympathetic HRV metric (Task Force 1996 / Shaffer & Ginsberg 2017) — root mean square of successive adjacent normal-to-normal IBI differences (physiological range `350...1800 ms` in `SignalProcessor.computeRmssd` / `300...2000 ms` in `0x80` ingestion, with adjacent-beat jump rejection `|diff| <= 300 ms`).
2. **Sleep Efficiency (`efficiencyRatio`):** Standard polysomnography (PSG) definition:
   $$\text{Sleep Efficiency} = \frac{\text{Deep} + \text{Light} + \text{REM}}{\text{Total Time in Bed}}$$
   The **`>= 85%` healthy adult target** (as well as `7–9 h` total duration, `~90 min` Deep, and `~90 min` REM) comes from standard AASM / National Sleep Foundation adult sleep-quality guidelines (e.g., Ohayon et al., 2017, *Sleep Health*).
3. **14-Day Rolling EMA (`alpha = 2 / 15`):** Standard sports-science approach (e.g., Plews et al. on rolling HRV baselines) — judging recovery relative to your own rolling baseline rather than population averages.

### 1.2 OpenRing `v0.3.1.1` Heuristic Weights (Shipped Code)
* **Readiness Score ([`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift)):**
  $$S_{\text{readiness}} = 100 - \left(0.35 \cdot \Delta\text{RHR} + 0.35 \cdot \Delta\text{HRV} + 0.15 \cdot \Delta\text{Temp} + 0.15 \cdot (100 - E_{\text{sleep}})\right)$$
  * Only penalizes **elevated** RHR (`> baseline`, no deadband), **suppressed** HRV (`< baseline`), **elevated** temperature (`> +0.50 °C` at `10 pts / 0.10 °C`), and sleep efficiency `< 100%`.
* **Sleep Score (`DEC-016`, [`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift)):**
  $$S_{\text{sleep}} = P_{\text{duration}} + P_{\text{efficiency}} + P_{\text{deep}} + P_{\text{rem}}$$
  * **Duration (`35 pts`):** linear up to `7 h` (`420 min`).
  * **Efficiency (`30 pts`):** linear up to `85%`.
  * **Deep (`20 pts`):** linear up to `90 min`.
  * **REM (`15 pts`):** linear up to `90 min`.
* **Heuristic Sleep Stages Fallback (`DEC-011` / `DEC-022`, [`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift)):**
  * Used only when hardware `0x5A`/`0x4B`/`0x4E` hypnograms are absent. Open threshold heuristic on motion (`madTmean / 200.0`) + HR vs. nocturnal median (`motion > 0.30 → Awake`; `HR <= 0.95×median & motion < 0.05 → Deep`; `HR > 1.05×median & motion < 0.15 → REM`; else `Light`).

---

## 2. Planned Scoring Upgrade (`v0.3.2` / `DEC-024`)

> [!NOTE]
> **Implementation Gate (Not Yet Shipped):** All formulas in Section 2 are **planned for `v0.3.2` (`DEC-024`)** and intentionally held until **1 additional overnight Gen 3 `fw 2.10.4` dataset** is captured to cross-verify `0x58` (`sleep_summary_4`) 7-byte contributor ordering and multi-night `0x76`/`0x5A` calibration.
>
> **Transparency Note:** Oura's Pulse Blog publishes contributor definitions, optimal physiological ranges, and qualitative score tiers, **not** proprietary internal regression weights. OpenRing therefore defines transparent, auditable, open-source contributor weights and curves below, calibrated against multi-night physical ring captures.

### 2.1 Sleep Score v2: 4 → 7 Contributors ($S_{\text{sleep,v2}} \in [0, 100]$)

Each contributor $c_i \in [0, 100]$ is scored independently on a `0–100` scale (enabling direct 1:1 inspection and cross-checking against Gen 3 `0x58` hardware contributor vectors), then combined via transparent open-source weights:

$$S_{\text{sleep,v2}} = \text{clamp}_{[0,100]}\!\left(\sum_{i=1}^{7} w_i \cdot c_i\right), \quad \sum_{i=1}^{7} w_i = 1.00$$

| # | Contributor | Published Optimal Target | OpenRing `v0.3.2` Target Curve ($c_i \in [0, 100]$) | Signal Source (`fw 2.10.4`) | Provisional Weight $w_i$ |
| :-: | :--- | :--- | :--- | :--- | :-: |
| 1 | **Total Sleep** | **`7–9 h`** (adults) | `100` for $T_{\text{sleep}} \in [420, 540]\text{ min}$; linear ramp from `0` at `0 min` to `100` at `420 min` (optional gentle taper above `600 min`) | `0x5A` (`Deep + Light + REM`) | `0.30` |
| 2 | **Efficiency** | **`≥ 85%`** | `100` at $E \ge 0.85$; linear drop below `85%` (e.g., `100 * clamp(E / 0.85, 0, 1)`) | `0x5A` asleep / `0x76` time in bed | `0.15` |
| 3 | **Deep Sleep** | **`13–23%`** of total sleep *(blended with duration: `~90m` younger / `~45m` older)* | Blend ratio score (`100` when `deepPct >= 0.13`, saturating across `13–23%`) with age/duration floor (`~45–90 min`), replacing flat `90 min` | `0x5A` (`stage == .deep`) | `0.15` |
| 4 | **REM Sleep** | **`20–25%`** of total sleep | `100` when `remPct >= 0.20` (optimal band `20–25%`); linear ramp from `0% → 20%`, replacing flat `90 min` | `0x5A` (`stage == .rem`) | `0.15` |
| 5 | **Latency** *(New)* | **`10–20 min`** *(U-curve)* | **U-curve:** `100` for $L \in [10, 20]\text{ min}$; penalizes **both** $L < 5\text{ min}$ (sleep deprivation crash, e.g., ramp `60` at `0m` → `100` at `10m`) **and** $L > 20\text{ min}$ (onset difficulty, linear decay down to `0` around `≥ 90m`) | `0x76` bedtime start → first asleep `0x5A` epoch | `0.08` |
| 6 | **Timing** *(New)* | Sleep midpoint **`12:00 AM – 3:00 AM`** | Let $m$ be local clock midpoint $\frac{t_{\text{start}} + t_{\text{end}}}{2}$: `100` for $m \in [00{:}00, 03{:}00]$; linear penalty per hour shifted earlier than midnight or later than `03:00` (e.g., `-15 pts/hr`) | `0x76` (`startRingDeciseconds`, `endRingDeciseconds`) | `0.07` |
| 7 | **Restfulness** *(New)* | Low wake-ups & minimal tossing/turning | Starts at `100`; deducts for nocturnal wake transitions (`0x5A` sleep→awake count per hour of sleep) and high-motion bursts (`0x72` `madTmean` / `0x6A` `motionCount` above nocturnal quiet threshold) | `0x5A` wake transitions + `0x72`/`0x6A` motion | `0.10` |

#### Hardware Cross-Check (`0x58` `sleep_summary_4`)
* The 2026-12-19 physical Gen 3 (`fw 2.10.4`) capture observed a 7-byte `0–100` contributor vector inside `0x58` (`sleep_summary_4`), e.g. `[73, 96, 99, 76, 86, 71, 71]`.
* Once a second overnight capture confirms exact byte-to-contributor ordering across 2+ distinct nights, OpenRing will calibrate the provisional weights $w_i$ and curve slopes against real multi-night hardware outputs while keeping all calculations 100% open-source and locally verifiable.

---

### 2.2 Readiness Score v2 Upgrades ($S_{\text{readiness,v2}} \in [0, 100]$)

#### A. Recovery Index — "6-Hour Rule" / Hammock Curve *(New)*
* **Physiological Basis:** During optimal recovery, nocturnal resting heart rate drops early in the night (a U-shaped "hammock" curve) and stabilizes well before waking. Late meals, alcohol, evening training, or stress produce a downward-sloping curve where HR hits its minimum right before waking.
* **Computation (from timestamped `0x5D` nocturnal HR inside `0x76`):**
  1. Locate $t_{\text{minHR}}$ = timestamp of the lowest smoothed nocturnal HR sample within the primary sleep window $[t_{\text{start}}, t_{\text{end}}]$.
  2. Compute remaining post-minimum sleep duration:
     $$R_{\text{post}} = t_{\text{end}} - t_{\text{minHR}}$$
  3. Score $c_{\text{recoveryIdx}} \in [0, 100]$:
     * **`100`** when $R_{\text{post}} \ge 6.0\text{ hours}$ (`>= 360 min`).
     * Smooth linear/piecewise decay when $R_{\text{post}} < 6.0\text{ hours}$ (e.g., down toward `40` when minimum HR occurs `< 1 h` before waking — classic downward-slope late minimum).

#### B. Resting Heart Rate (RHR) Deadband
* **Problem in `v0.3.1.1`:** Any `+1 bpm` uptick above baseline immediately incurred a linear penalty despite normal physiological jitter.
* **`v0.3.2` Curve:** Let $\Delta_{\text{RHR}} = \text{RHR}_{\text{night}} - \text{RHR}_{\text{baseline}}$:
  * **Deadband (`±2–3 bpm`, default `2.5 bpm`):** $\lvert \Delta_{\text{RHR}} \rvert \le 2.5\text{ bpm} \implies c_{\text{RHR}} = 100$ (zero penalty for normal night-to-night noise).
  * **Elevated RHR (primary strain signal):** Penalize above `+2.5 bpm` (Oura flags `+3 to +5 bpm` above baseline as elevated strain; e.g., linear slope reaching `Fair/Pay Attention` around `+5 to +8 bpm`).
  * **Markedly Suppressed RHR (outlier guard):** Mildly flag/penalize extreme drops `10–15 bpm` below baseline (`Δ_RHR <= -10 bpm`), which can signal parasympathetic overreaching or anomalous readings.

#### C. Two-Sided Nocturnal Skin Temperature Deviation
* **Problem in `v0.3.1.1`:** Only penalized upward spikes $\Delta T > +0.50\,^\circ\text{C}$; ignored downward drops.
* **`v0.3.2` Curve:** Let $\Delta T = T_{\text{night}} - T_{\text{baseline}}$:
  * **Optimal Band:** $\lvert \Delta T \rvert \le 0.50\,^\circ\text{C}$ ($\pm 0.9\,^\circ\text{F}$) $\implies c_{\text{temp}} = 100$.
  * **Two-Sided Penalty:** Penalize **both** upward ($\Delta T > +0.50\,^\circ\text{C}$) **and** downward ($\Delta T < -0.50\,^\circ\text{C}$) excursions proportionally to excess deviation $\max(0, \lvert \Delta T \rvert - 0.50\,^\circ\text{C})$ (e.g., `-10 pts` per `0.10 °C` beyond the `±0.50 °C` band, clamped to `[0, 100]`).

#### D. Dual-Window Baselines (14-Day Fast EMA vs. 60-Day Slow EMA)
To capture multi-week autonomic strain and cumulative sleep debt rather than only single-night anomalies:
* **Fast Baseline (14-Day EMA, already shipped):**
  $$B_{14}(t) = \alpha_{14} \cdot x(t) + (1 - \alpha_{14}) \cdot B_{14}(t-1), \quad \alpha_{14} = \frac{2}{15} \approx 0.1333$$
* **Slow Baseline (60-Day EMA, new in `v0.3.2`, anchored against 60–90 day rolling reference):**
  $$B_{60}(t) = \alpha_{60} \cdot x(t) + (1 - \alpha_{60}) \cdot B_{60}(t-1), \quad \alpha_{60} = \frac{2}{61} \approx 0.0328$$
* **Derived Balance Contributors:**
  * **HRV Balance:** Compares 14-day HRV EMA $B_{14}^{\text{HRV}}$ against 60-day slow HRV EMA $B_{60}^{\text{HRV}}$ (plus tonight's acute rMSSD vs. $B_{14}^{\text{HRV}}$). Sustained suppression ($B_{14}^{\text{HRV}} < B_{60}^{\text{HRV}}$) lowers HRV Balance even if last night matched the already-depressed 14-day average.
  * **Sleep Balance:** Compares 14-day rolling total sleep duration EMA $B_{14}^{\text{sleep}}$ against the 60-day slow sleep EMA $B_{60}^{\text{sleep}}$ (and the `7–9 h` healthy target) to reflect 2-week cumulative sleep debt vs. long-term norm.

#### E. Pillar Alignment & Qualitative Score Tiers
Readiness (`v0.3.2`) aligns into three transparent physiological pillars with **no direct previous-day step penalty** (steps remain an independent activity milestone in `v2.0` per `DEC-022`):

1. **Recovery Pillar (~45%):** HRV Balance (14d vs. 60d + acute), RHR (with `±2–3 bpm` deadband), Recovery Index (6-Hour Rule / hammock curve).
2. **Sleep Pillar (~35%):** Previous night's Sleep Score ($S_{\text{sleep,v2}}$) + 14-day vs. 60-day Sleep Balance.
3. **Body Balance Pillar (~20%):** Two-sided nocturnal skin temperature deviation ($\lvert \Delta T \rvert > 0.50\,^\circ\text{C}$) + nocturnal respiratory rate deviation (from `0x6A` `sleep_period_info` `breath * 8` when present, gracefully re-weighted when absent).

**Qualitative Score Tiers (applied consistently across Sleep & Readiness UI):**
| Score Range | Tier Label | Semantic Meaning |
| :--- | :--- | :--- |
| **`85 – 100`** | **Optimal** | High recovery / restorative sleep |
| **`70 – 84`** | **Good** | Solid baseline recovery |
| **`60 – 69`** | **Fair** | Mild strain or sleep debt — pace intensity |
| **`0 – 59`** | **Pay Attention** | Elevated autonomic strain or significant sleep disruption |

---

### 2.3 Planned Code & Storage Touchpoints (`v0.3.2` — Post-Capture)
* **`OpenRingCore` ([`SignalProcessor.swift`](../Sources/OpenRingCore/DSP/SignalProcessor.swift), [`EventPayloads.swift`](../Sources/OpenRingCore/Decoders/EventPayloads.swift)):** Add 7-contributor Sleep Score struct & curve functions, Recovery Index (`t_minHR` → wake) calculator, RHR deadband, two-sided temp curve, dual-window EMA helpers (`α_14`, `α_60`), and verified `0x58` decoder struct.
* **`OpenRingStorage` ([`DatabaseService.swift`](../Sources/OpenRingStorage/DatabaseService.swift), [`DailyEvaluationEngine.swift`](../Sources/OpenRingStorage/DailyEvaluationEngine.swift), [`Models.swift`](../Sources/OpenRingStorage/Models.swift)):** Additive `v4` SQLite migration for 60-day slow EMA baselines (`hrvBaseline60d`, `sleepDurationBaseline14d`, `sleepDurationBaseline60d`, `rhrBaseline60d`, `respiratoryRateBaseline`) + per-contributor breakdown fields; lossless launch reprocess (`v3`) preserving per-day AI syntheses.
* **`OpenRingUI`:** Surface contributor breakdowns and `85/70/60` tier badges across Readiness & Sleep views.
