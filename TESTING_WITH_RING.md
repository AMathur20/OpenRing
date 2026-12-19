# OpenRing Physical Ring Testing Protocol (`v0.3.1.1`)

This document provides a step-by-step engineering runbook for deploying **OpenRing `v0.3.1.1`** (`0.3.1.1`, build `6`, git tag `v0.3.1.1` — [`RELEASE_v0.3.1.1.md`](RELEASE_v0.3.1.1.md)) to a physical iPhone and verifying real-world Bluetooth Low Energy (BLE) discovery (via the dedicated **`RingConnectionView`** sub-page in Settings), AES-128 cryptographic authentication, Keychain persistence, odd Gen 3 response tags, **auto-sync on connect**, unified data+battery sync with **`Syncing XX%`** progress, Gen 3 post-wake **`0x5A` MSB-first 30-second + `0x76` bedtime-anchored hardware hypnograms**, overnight Gen 3 decoders (`0x6A`, `0x72`, `0x60`, `0x75` @ 30s) + heuristic fallback, lossless `v2` launch auto-heal reprocessing, daytime `0x80` (`|diff| <= 300 ms`) & `0x46` ingestion, Live Daytime Vitals, foreground auto-reconnect, deterministic scoring, local diagnostic inspection (with Copy/Share `.txt`), and simulated offline Edge AI streaming with an actual **Oura Ring Gen 3** (Horizon or Heritage).

> [!TIP]
> **Full Structured Test-Case Suite (`T5`):** For the complete numbered validation matrix (macOS Swift 6 tests, `openring-mock` virtual ring checks, physical iPhone + Gen 3 triage cases, and raw firmware tag capture templates), see [**`TEST_VALIDATION_GUIDE.md`**](TEST_VALIDATION_GUIDE.md).

---

## Prerequisites & Equipment

1. **Hardware**:
   - **Oura Ring Gen 3** (Size 6–13, firmware 2.8.0+ recommended).
   - **Oura Charging Dock** with USB-C power connection.
   - **iPhone** running **iOS 17.0+** (iPhone 11 or newer; iPhone 15 Pro / 16 recommended for future Phase 6B Metal GPU LLM inference).
   - **Apple Mac** with **Xcode 16+** (Swift 6.0+ toolchain) installed.
   - USB-C or Lightning cable to connect iPhone to Mac.
2. **Apple Developer Account**:
   - A free personal Apple ID is sufficient (no paid developer program required).
3. **No `.gguf` Model Download Required for `v0.3.1.1` (`0.3.1.1`)**:
   - **`OpenRing.xcodeproj` builds and deploys directly out of the box without any `.gguf` model file.**
   - `v0.3.1.1` runs the offline simulated backend (`MockInferenceBackend`, labeled in the UI as `"Simulated AI (Mock Backend — On-Device llama.cpp Deferred)"`) so BLE, SQLite WAL, DSP, and UI testing are completely unblocked.
   - Optional preparation for **`v0.4` (Phase 6B On-Device Edge AI** — real `llama.cpp` + Metal GPU integration with explicit in-app `.gguf` downloader): [`scripts/download_model.sh`](scripts/download_model.sh) downloads `Llama-3.2-3B-Instruct-Q4_K_M.gguf` (`~2.02 GB`), which is **not** needed for this protocol.

---

## Step 1: Deploy OpenRing to Your Physical iPhone

1. **Connect Your iPhone to Your Mac**:
   - Attach your iPhone via cable and unlock the device.
   - If prompted on the iPhone, select **"Trust This Computer"** and enter your passcode.
2. **Enable Developer Mode on iOS** (iOS 16+ requirement):
   - On your iPhone, open **Settings > Privacy & Security > Developer Mode**.
   - Toggle **Developer Mode** to **ON**.
   - Your iPhone will reboot. After restarting, unlock and tap **"Turn On"** when prompted.
3. **Open the Project in Xcode**:
   - Open Terminal on your Mac and navigate to the project directory:
     ```bash
     cd /path/to/openring
     open OpenRing.xcodeproj
     ```
4. **Configure Automatic Code Signing**:
   - In Xcode's left Project Navigator, select the root **`OpenRing`** project.
   - Under **Targets**, select **`OpenRing`**.
   - Open the **"Signing & Capabilities"** tab.
   - Ensure **"Automatically manage signing"** is checked.
   - In the **Team** dropdown, select your name (**Personal Team** with your Apple ID).
   - Bundle Identifier defaults to `org.openring.OpenRingApp` (change the prefix if Xcode reports a signing collision).
5. **Install and Run**:
   - In Xcode's top toolbar, select your **physical iPhone** in the destination dropdown.
   - Press **Run** (`Cmd + R`) or click the **Play** button.
   - Xcode compiles `OpenRingCore`, `OpenRingStorage`, `OpenRingAI`, and `OpenRingUI` under Swift `6.0` (with **no `.gguf` bundle step**) and installs `OpenRing.app` directly onto your iPhone.
   - On launch, `OpenRingApp` calls `await bleEngine.start()` and iOS displays the Bluetooth permission prompt:
     > **"OpenRing Would Like to Use Bluetooth"**
     > *Tap **"Allow"**.*

---

## Step 2: Preparing Your Oura Ring for Pairing

Oura Ring Gen 3 uses a single-bonded BLE stack: it only authenticates a central device that holds its 16-byte AES-128 secret key. Follow the scenario matching your ring's state:

### Scenario A: Unbonded / Factory-Reset Ring on Charger (Recommended)

1. **Place the Ring on the Charger**:
   - Place the ring on its USB-powered charging dock and confirm the charger LED pulses gently (white or light green), keeping the ring in continuous BLE advertising mode.
2. **Scan & Connect in OpenRing (via Guided Onboarding or Ring Connection)**:
   - On first launch (or anytime via **Tab 4: Settings → My Oura Ring → Ring Connection → Pairing & Setup Guide...**), you can walk through the 3-step **`PairingOnboardingSheet`** wizard, OR configure manually in **Tab 4: Settings → My Oura Ring → Ring Connection** (`RingConnectionView`):
   - Tap **"Scan for Oura Ring"** (toggles to **"Stop Scanning"** with a 15-second scan timeout).
   - Watch the discovered ring list populate with your ring's name (e.g., `Oura Ring Gen3 <XXXX>`) and signal strength (`RSSI: -XX dBm`).
   - Tap **"Connect"** next to your ring.
3. **Provision a New AES-128 Key (`Packet 0x24`)**:
   - Navigate to **Settings → Advanced Options → Cryptographic Handshake (AES-128)** (or Step 3 of **Pairing & Setup Guide...**), and tap **"Factory-Reset: Generate & Provision Key (0x24)"** (or tap **"Provision Key to Ring (0x24)"** to provision the currently active key shown under **Active 16-Byte Secret Key**).
   - OpenRing writes `Packet 0x24` with the 16-byte key, persists it in the iOS Keychain (`KeychainAuthKeyStore`), receives the ring's `0x25` provisioning ACK (`status=0x00`), and **automatically re-triggers the `0x2F/0x2B` auth handshake** without requiring a manual disconnect/reconnect.
   - Confirm **Status** transitions directly to **`Connected (Authenticated)`**, and verify the key and ring UUID persist across a full force-quit and relaunch of OpenRing (automatic reconnect on launch).

---

### Scenario B: Ring Currently Paired to the Official Oura App

1. **Option B1: Factory Reset via Official App (Cleanest)**:
   - In the official Oura app: go to **Settings > Back up all data** (wait for cloud sync to finish), then tap **Settings > Factory Reset**.
   - Place the ring on the charger.
   - Open iPhone **Settings > Bluetooth**, locate your Oura Ring under "My Devices", tap **(i)**, and tap **"Forget This Device"**.
   - Follow **Scenario A** above.
2. **Option B2: Retaining an Existing 16-Byte Secret Key (No Reset)**:
   - If you already extracted the 16-byte hex key (or are testing against the macOS `openring-mock` peripheral with default key `0102030405060708090a0b0c0d0e0f10`):
   - In OpenRing **Tab 4: Settings → Advanced Options → Cryptographic Handshake (AES-128)** (or Step 3 of **Pairing & Setup Guide...**), tap **"Import 16-Byte Hex Key..."**.
   - Enter the 32-character hexadecimal key and tap **"Save Key to BLE Engine & Keychain"**.
   - Disable Bluetooth on any other device running the official Oura app to avoid GATT connection contention.
   - Return to **Settings → My Oura Ring → Ring Connection**, tap **"Scan for Oura Ring"**, locate your ring (with RSSI), and tap **"Connect"**. OpenRing executes the AES-128-ECB-PKCS#7 handshake automatically.

---

## Step 3: Verification of Handshake, Telemetry & Local Posture

In **Tab 4: Settings** (including **Ring Connection** and **Advanced Options**), verify the following controls and indicators:

1. **My Oura Ring → Ring Connection** (`RingConnectionView`):
   - **Status**: `Connected (Authenticated)`.
   - **Selected Ring**: Shows the connected peripheral name.
   - **Automatic Telemetry & Sync on Connect (`autoSyncOnConnect`)**: Connecting from a disconnected state automatically waits `250 ms` for the `0x13` TimeSync ACK and invokes `BLEEngine.syncDataAndTelemetry(includeFirmware: true)`, sending `0x0C` (battery), `0x08` (firmware), and `0x10` (incremental history) spaced by `150 ms`. Confirm **Ring Battery** (e.g., `88%`, decoded from odd response tag **`0x0D`** with optional charging status byte) and **Firmware** (e.g., `2.10.4`, extracted from `bytes[3..<6]` of the 18-byte odd response tag **`0x09`**) populate automatically with **no separate Battery/Firmware button needed**. *(Standard GATT `0x180F`/`0x2A19` and `0x180A`/`0x2A26` remain fallbacks for non-Gen-3 peripherals.)*
   - Confirm **"Disconnect Ring"** cleanly transitions status back to `Disconnected` when tested, and **"Pairing & Setup Guide..."** opens the 3-step `PairingOnboardingSheet`.
   - **Clean Idle Disconnect & Foreground Auto-Reconnect**: If you background OpenRing long enough for the ring's idle BLE link to time out (`CBError.connectionTimeout` / `.peripheralDisconnected`), status returns cleanly to `Disconnected` (no red error banner). Returning to the foreground automatically invokes `BLEEngine.reconnectLastRing()` using the persisted ring UUID (`retrievePeripherals(withIdentifiers:)`) and auto-syncs fresh telemetry — unless you explicitly tapped **Disconnect Ring**.
2. **Edge AI Engine** (Main Settings):
   - **Backend Mode**: `Simulated (Mock)`.
   - **Active Model Tag**: `simulated-mock-v0.1`.
   - **Runtime Details**: `Simulated AI (Mock Backend — On-Device llama.cpp Deferred)`.
3. **Preferences** (Main Settings):
   - **Temperature Units**: Segmented `°F` / `°C` toggle (defaults to **`°F`**) updating temperature readouts across Readiness, Sleep, and Trend Charts immediately.
4. **Advanced Options** (**Settings → Advanced Options**):
   - **Cryptographic Handshake (AES-128)**: Displays **Active 16-Byte Secret Key** stored in Keychain (survives force-quit + relaunch), Import/Generate controls, and `0x24` Provisioning buttons (enabled when connected).
   - **Data Export**: 4 file-based temp-URL exports (`Export Biometric Samples (CSV)`, `Export Temperature Telemetry (CSV)`, `Export Sleep Episodes (JSON)`, `Export Daily Evaluations (JSON)`).
   - **Sync Maintenance**: **Full Re-Sync from Start (0x10)**.
   - **Diagnostics & Hardware Triage**: **View Local Diagnostic Logs & Raw Packets** (both Subsystem Logs and Raw Event Tag Inspector support **Copy** & **Share `.txt`**).
   - **Local Database (SQLite WAL)**: Shows `SQLite 3 (WAL Mode)` and live counts for **Biometric Samples Stored**, **Temperature Samples Stored**, **Sleep Episodes Stored**, **Daily Evaluations Stored**, **Raw Packets Stored**, **Database File Size (`KB`)**, **Reprocess Stored Raw Packets**, and **Prune Raw Packets (> 30 Days)**.
5. **About OpenRing** (Main Settings):
   - Displays **App Version (`0.3.1.1`)**, clickable **Release Tag (`v0.3.1.1`)** linking to [GitHub Releases](https://github.com/AMathur20/OpenRing/releases/tag/v0.3.1.1), the **`Offline-First Architecture`** posture, GPLv3 credits, GitHub repo link, and **Product Roadmap (v1.0 – v3.0)** (`v0.3.1.1` → `v0.4` → `v1.0` → `v2.0` [incl. Daily Steps Counter] → `v3.0` [Write to Apple Health]).

---

## Step 4: Wear Protocol & History Synchronization (`0x10`)

1. **Wear the Ring**:
   - Remove the ring from the charger and place it on your finger with the 3 sensor bumps oriented against the **palm side** (underside) of your finger.
   - **Quick Daytime Triage Test (15–30 minutes)**: Wear while walking/resting to generate immediate daytime telemetry packets — **`0x80` (`green_ibi_quality`)** now immediately populates **`Biometric Samples Stored`** (mean HR + outlier-safe adjacent-pair rMSSD) and **`0x46` (`temp_event`)** populates **`Temperature Samples Stored`** even before an overnight sleep session.
   - **Full Night Sleep Test (Recommended)**: Wear overnight so the ring buffers `0x5D` nocturnal HRV, `0x6A` 30s sleep periods, `0x72` 30s sleep ACM motion, `0x75` 30s sleep skin temp, and `0x60` nocturnal IBI/amplitude packets in NOR flash.
2. **Trigger Unified Fast Incremental History + Battery Sync (`0x0C` + `0x10` → `0x11`)**:
   - Open OpenRing within BLE range (~2–3 meters). Connecting from disconnected status automatically triggers **`autoSyncOnConnect`** (battery + firmware + incremental data); you can also tap **"Sync History (0x10)"** (Settings) or the **1-tap Sync** pill (Readiness), both of which invoke `syncDataAndTelemetry()` to refresh battery and history together.
   - While syncing, **Sync History (0x10)** and **Full Re-Sync from Start (0x10)** disable automatically to prevent duplicate overlapping syncs, a spinner appears, and live percentage progress renders (**`"Syncing XX%"`** computed from `0x11` `bytesLeft`, or **`"Syncing..."`** before the first `0x11`).
   - `BLEEngine` drains paginated `0x10` batches (**`64` events/page, up to `512` pages**) driven by **`0x11` `bytesLeft`**, checkpoints `lastSyncedRingTimestamp` to `UserDefaults` **after every page** (resuming cleanly across app relaunches or mid-sync disconnects, and auto-resetting if `0x13` TimeSync ACK detects a ring reboot), and forwards frames through `PacketReassemblyEngine` to `SyncCoordinator`:
     - **Tag `0x42` (`time_sync`)**: Anchors ring decisecond timestamps to wall-clock Unix time (falling back to host sync time if absent — never 1970/1975).
     - **Tag `0x5D` (`hrv_event`)**: Decodes 5-minute averaged nocturnal heart rate and rMSSD samples (6 pairs = 30 min/packet).
     - **Tag `0x6A` (`sleep_period_info`)**: Decodes 30-second nocturnal HR, respiratory rate, motion count, and on-ring sleep state.
     - **Tag `0x72` (`sleep_acm_period`)**: Decodes `6× UInt16 LE` MAD/angle stats per 30s window into normalized `motionIntensity` (`0.0...1.0`) for 5-min nocturnal epochs.
     - **Tag `0x60` (`ibi_and_amplitude`)**: Decodes 6 nocturnal IBI beats + amplitude quality (archived losslessly in `raw_ingestion_log` so `biometric_samples` stays cleanly aligned to `0x5D`/`0x80`).
     - **Tag `0x80` (`green_ibi_quality`)**: Decodes daytime optical IBI bursts into `biometric_samples` (`300...2000 ms` physiological filter + `|diff| <= 300 ms` adjacent-beat artifact rejection preventing HRV spikes, mean HR, adjacent-pair rMSSD, signal quality).
     - **Tags `0x46` / `0x69` / `0x75`**: Decodes skin temperature readings in centi-°C into `temperature_telemetry` (`0x75` stepped at **30 seconds** per sample; `0x46`/`0x69` at 5 minutes).
     - **Tags `0x5A` + `0x76` (Gen 3 Post-Wake Hardware Hypnograms) & Legacy `0x4B`/`0x4E` / Heuristic Fallback**: On Gen 3 `fw 2.10.4`, post-wake `0x5A` (`sleep_phase_data`, 14B MSB-first 30-second chunks) is assembled against `0x76` (`bedtime_period`, 8B) and majority-downsampled 10×30s → 5-minute epochs (`Hardware Hypnogram (Ring Firmware 0x4B/0x4E/0x5A)`). When `0x5A`/`0x76` has not yet been emitted, `SyncCoordinator` synthesizes a calibrated 4-stage `heuristic_sleep_...` episode from `0x5D` + `0x6A` + `0x72` + `0x75`.
     - **All Frames (including labeled `.raw` tags `0x49`, `0x4C`, `0x4F`, `0x58`, `0x67`, `0x68`, `0x4A`, `0x50`, `0x5C`, `0x6C`, `0x6D`, `0x43`, `0x45`, `0x5B`, `0x61`)**: Losslessly archived into SQLite `raw_ingestion_log` before evaluation.
   - `SyncCoordinator` buffers streamed frames in **64-event micro-batches** (plus idle debounce / stream-close flush) and commits atomically via `saveSyncBatch` in SQLite WAL, runs `DailyEvaluationEngine` when sleep sessions update, updates **Last Sync**, and triggers automatic refresh across all 4 tabs.
   - **Lossless `v2` Automatic Launch Heal Reprocess**: Upgrading to `v0.3.1.1` automatically runs a one-time `v2` launch reprocess (`org.openring.rawReprocessVersion = 2`) that clears any stale bogus episodes/evaluations while preserving AI markdown and cleanly rebuilds bedtime-anchored sleep episodes from `raw_ingestion_log`; you can also re-run it anytime via **Settings → Advanced Options → Reprocess Stored Raw Packets**.
   - To replay the ring's entire stored history from timestamp `0` (ignoring the saved incremental cursor), go to **Settings → Advanced Options → Sync Maintenance** and tap **"Full Re-Sync from Start (0x10)"** (note: `v3_storage_hardening` deduplicates identical raw packets automatically so re-syncing does not bloat `raw_ingestion_log`).

---

## Step 5: End-to-End Verification Across All 4 Tabs

### Tab 1: Readiness (`ReadinessDashboardView`)
* **Top BLE Status Bar**: Single crisp row showing live connection state, dynamic battery badge (`battery.100`/`75`/`50`/`25` + `XX%`) right next to `Oura Ring Connected`, and a **1-tap Sync** pill (displaying **`Syncing XX%`** / **`Syncing...`** while syncing).
* **Live Daytime Vitals Card**: Even before an overnight sleep session exists, daytime wear immediately displays **Latest HR**, **Avg HR** (with min–max range), **Skin Temp** (respecting `°F` / `°C` preference), and a daytime HR Swift Chart *(daytime HRV is intentionally excluded; HRV is evaluated nocturnally)*.
* **Historical Date Stepper & Trends (`TrendChartsView`)**: Displays `Evaluation Date: YYYY-MM-DD` matching today's wake-up date (never `1970` or `1975`), date navigation arrows when multiple days are synced, and interactive **`7d` / `14d` / `30d`** trend charts once $\ge 2$ daily evaluations exist.
* **Circular Readiness Gauge ($0–100$)**: Adapts color and tier title from `Theme.swift`:
  - **`Optimal Recovery`** ($\ge 85$): Emerald Green.
  - **`Good Recovery`** ($70–84$): Sky Blue.
  - **`Moderate Strain`** ($55–69$): Amber.
  - **`Critical Recovery`** ($< 55$): Coral Red.
* **2×2 Biometric Comparison Grid**:
  - **`Resting HR`**: Nightly lowest RHR (fallback to average HR) vs `14d Base` with delta badge (non-zero once synced).
  - **`HRV (rMSSD)`**: Nightly parasympathetic rMSSD vs `14d Base`.
  - **`Temperature`**: Deviation formatted in your selected unit (`°F` default or `°C`) against the persisted rolling 14-day `temperatureBaseline` with a status label (`Normal` / `Elevated`, flagging $> +0.50^\circ\text{C}$ / $+0.90^\circ\text{F}$).
  - **`Sleep Efficiency`**: Percentage against `Target: >= 85%` with status label (`Target ≥ 85%` / `Below Target`).

### Tab 2: Sleep (`SleepArchitectureView`)
* **Circular Sleep Score Gauge ($0–100$, `DEC-016`)**: Tier titles `Optimal Sleep` ($\ge 85$), `Good Rest` ($70–84$), `Fair Rest` ($55–69$), and `Fragmented Sleep` ($< 55$).
* **Interactive 60 FPS Hypnogram (`HypnogramChartView`)**:
  - Touch and drag across the floating 5-minute `RectangleMark` stage bands to scrub individual epochs across Awake, REM, Light, and Deep stages.
  - Confirm the source badge underneath the chart reads **`Hardware Hypnogram (Ring Firmware 0x4B/0x4E/0x5A)`** when hardware stages were synced (`MockRunner` / Gen 2 / Gen 3 `fw 2.10.4` post-wake `0x5A` + `0x76`), or **`Heuristic Sleep Staging (Gen 3 Sensors: 0x5D / 0x6A / 0x72)`** (`DEC-011`, `DEC-022`) prior to `0x5A`/`0x76` arrival.
* **Stage Breakdown**: Confirms durations for **`Deep Sleep`** (`Target: >= 1h 30m`), **`REM Sleep`** (`Target: >= 1h 30m`), **`Light Sleep`**, and **`Awake / Latency`**.

### Tab 3: Recovery (`RecoveryCoachView`)
* **Honest Simulated Backend Banner**:
  - Confirm the amber banner explicitly states: **`Simulated AI (Mock Backend — On-Device llama.cpp Deferred)`**, and the engine header shows **`Simulated Recovery Engine`** / **`Mock Backend`** / **`Model Tag: simulated-mock-v0.1`**.
* **Offline Simulated Token Streaming**:
  - Tap **`Synthesize Morning Recovery`** (button updates to **`Synthesizing Offline...`** while streaming, and **`Regenerate Coaching`** after completion).
  - Verify live typewriter streaming renders inline Markdown (`**bold**`, `*italic*`) with an inline cursor, completes in 3 structured paragraphs under 140 words with the FDA SaMD non-diagnostic disclaimer footer, persists to SQLite for the current evaluation date, and works in **Airplane Mode** (Wi-Fi and Cellular OFF, Bluetooth ON).
  - *(Note: Real on-device `llama.cpp` + Metal GPU inference is scheduled for `v0.4` / Phase 6B.)*

### Tab 4: Settings (`SettingsView` & `AdvancedSettingsView`)
* **Preferences**: Switch **Temperature Units** between **`°F`** (default) and **`°C`** and verify Readiness/Sleep/Trends update immediately.
* **Advanced Options → Data Export**:
  - Tap **`Export Biometric Samples (CSV)`**, **`Export Temperature Telemetry (CSV)`**, **`Export Sleep Episodes (JSON)`**, or **`Export Daily Evaluations (JSON)`** → opens capped preview sheet + iOS `ShareLink` sharing a real `.csv`/`.json` temp file.
* **Advanced Options → Diagnostics & Hardware Triage**:
  - Tap **`View Local Diagnostic Logs & Raw Packets`** (see Step 7 below).

---

## Step 6: Troubleshooting & Edge Cases

| Issue | Root Cause | Solution |
| :--- | :--- | :--- |
| **Ring not discovered during scan** | Ring is asleep or battery is depleted | Place the ring on its USB charger until the LED pulses, then tap **"Scan for Oura Ring"** again. |
| **Bluetooth permission denied** | iOS permission was dismissed or denied | Open iPhone **Settings > Privacy & Security > Bluetooth**, find **OpenRing**, and toggle **ON**. |
| **Authentication Rejected (`0x01`)** | Key mismatch between OpenRing and the ring | Factory-reset the ring on the charger and run **"Factory-Reset: Generate & Provision Key (0x24)"**, or import the known 16-byte hex key via **"Import 16-Byte Hex Key..."**. |
| **Charger Hardware Reset** | Ring firmware unresponsive | Place the ring on the charger and tap the charger base firmly against a flat table 3 times within 2 seconds until the LED flashes. |
| **Another device steals connection** | Another phone holds the GATT link | Disable Bluetooth on any secondary phone/tablet paired to the Oura Ring. |
| **Developer Signing untrusted** | Personal Team certificate not trusted yet | On iPhone, open **Settings > General > VPN & Device Management**, select your Apple ID under Developer App, and tap **"Trust"**. |

---

## Step 7: Local Diagnostic Logs & Raw Packet Triage Inspector

OpenRing includes an offline ring-buffered diagnostic logger (`DiagnosticLogger`) and a live SQLite raw packet inspector for hardware triage:

1. In **Tab 4: Settings → Advanced Options**, under **Diagnostics & Hardware Triage**, tap **`View Local Diagnostic Logs & Raw Packets`**.
2. Use the segmented control at the top of the **Local Diagnostics** sheet to switch between:
   - **`Subsystem Logs`**: Filter by `All` or any of the 5 subsystems — **`BLEEngine`**, **`SyncCoordinator`**, **`DatabaseService`**, **`LLMInferenceService`**, and **`OpenRingApp`** — with **Copy Logs**, **Share**, **Refresh**, and **Clear** actions.
   - **`Raw Event Tag Inspector`**: Inspects `raw_ingestion_log` directly with **Copy Report** and **Share** (`openring-raw-tags.txt`) actions in the top toolbar:
     - **Observed Packet Tags**: Displays hex tag ID, name, packet count, **`Recognized`** vs **`Unrecognized (.raw)`** badge, and latest hex payload preview.
     - **Recent Raw Packets**: Displays tag hex, sequence ID, receive timestamp, and raw hex payload.
3. Use **Copy Report** or **Share** to export any newly observed **`Unrecognized (.raw)`** tags (beyond the decoded Gen 3 tags `0x5A`/`0x76`/`0x6A`/`0x72`/`0x60`/`0x5D`/`0x75` and labeled `.raw` tags `0x49`/`0x4C`/`0x4F`/`0x58`/`0x67`/`0x68`/`0x4A`/`0x50`/`0x5C`/`0x6C`/`0x6D`/`0x43`/`0x45`/`0x5B`/`0x61`) using the capture template in [**`TEST_VALIDATION_GUIDE.md`**](TEST_VALIDATION_GUIDE.md).
