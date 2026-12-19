# Math Logic

## What *Is* Grounded in Standard Sleep/Sports Science vs. OpenRing's Own Weights

1. **Standard, clinically grounded definitions:**
   - **HRV (rMSSD):** Standard time-domain parasympathetic HRV metric (Task Force 1996 / Shaffer & Ginsberg 2017) — root mean square of successive adjacent normal-to-normal IBI differences.
   - **Sleep Efficiency (`efficiencyRatio`):** Standard polysomnography (PSG) definition:
     $$\text{Sleep Efficiency} = \frac{\text{Deep} + \text{Light} + \text{REM}}{\text{Total Time in Bed}}$$
     The **`>= 85%` healthy adult target** (as well as `7–9h` total duration, `~90m` Deep, and `~90m` REM) comes from standard AASM / National Sleep Foundation adult sleep-quality guidelines (e.g., Ohayon et al., 2017, *Sleep Health*).
   - **14-day Rolling EMA (`alpha = 2 / 15`):** Standard sports-science approach (e.g., Plews et al. on rolling HRV baselines) — judging recovery relative to your own baseline rather than population averages.

2. **OpenRing's custom heuristic weights (no external formula source):**
   - **Readiness Score ([SignalProcessor.swift](file:///Users/ankurmathur/Documents/Projects/Personal/OpenRing/Sources/OpenRingCore/DSP/SignalProcessor.swift#L58-L87)):**
     $$S_{\text{readiness}} = 100 - \left(0.35 \cdot \Delta\text{RHR} + 0.35 \cdot \Delta\text{HRV} + 0.15 \cdot \Delta\text{Temp} + 0.15 \cdot (100 - E_{\text{sleep}})\right)$$
     - Only penalizes **elevated** RHR (`> baseline`), **suppressed** HRV (`< baseline`), **elevated** temp (`> +0.50 °C` at `10 pts / 0.10 °C`), and sleep efficiency `< 100%`.
   - **Sleep Score (`DEC-016`, [SignalProcessor.swift](file:///Users/ankurmathur/Documents/Projects/Personal/OpenRing/Sources/OpenRingCore/DSP/SignalProcessor.swift#L93-L122)):**
     - **Duration (`35 pts`):** linear up to `7h`
     - **Efficiency (`30 pts`):** linear up to `85%`
     - **Deep (`20 pts`):** linear up to `90 min`
     - **REM (`15 pts`):** linear up to `90 min`
   - **Heuristic Sleep Stages (`DEC-011`, [SignalProcessor.swift](file:///Users/ankurmathur/Documents/Projects/Personal/OpenRing/Sources/OpenRingCore/DSP/SignalProcessor.swift#L127-L141)):**
     - Open threshold heuristic on motion (`madTmean / 200.0`) + HR vs. nocturnal median (`motion > 0.30 → Awake`; `HR <= 0.95×median & motion < 0.05 → Deep`; `HR > 1.05×median & motion < 0.15 → REM`; else `Light`).
