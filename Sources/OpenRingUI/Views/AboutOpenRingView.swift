import SwiftUI
import OpenRingCore

/// Dedicated About OpenRing sub-page navigated from Settings (`v0.7`).
/// Houses zero-telemetry architecture posture, app version, GitHub release link,
/// open-source license, credits (`AMathur20`), and the Product Roadmap (`v1.0 – v3.0`).
public struct AboutOpenRingView: View {
    @ObservedObject public var viewModel: SettingsViewModel

    public init(viewModel: SettingsViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        List {
            // Section 1: Version & Release Metadata
            Section("Version & License") {
                HStack {
                    Text("App Version")
                    Spacer()
                    Text(appVersionString)
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundColor(.secondary)
                }

                HStack {
                    Text("Release Tag")
                    Spacer()
                    Link(destination: OpenRingVersion.githubReleaseURL) {
                        HStack(spacing: 4) {
                            Text(OpenRingVersion.releaseTag)
                                .font(.system(.subheadline, design: .monospaced))
                                .fontWeight(.medium)
                            Image(systemName: "arrow.up.right.square")
                                .font(.caption)
                        }
                        .foregroundColor(Theme.nominal)
                    }
                }

                HStack {
                    Text("License")
                    Spacer()
                    Text("GNU GPLv3 + App Store Exception")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }

            // Section 3: Credits & Roadmap
            Section("Project & Roadmap") {
                NavigationLink("Licenses & Credits") {
                    creditsView
                }

                NavigationLink {
                    roadmapView
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Product Roadmap (v1.0 – v3.0)")
                            .foregroundColor(.primary)
                        Text("Milestones for v1.0, v2.0 & v3.0")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .padding(.vertical, 2)
                }
            }
        }
        .navigationTitle("About OpenRing")
    }

    // MARK: - Credits View

    private var creditsView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("OpenRing Sovereignty Project")
                        .font(.title3)
                        .fontWeight(.bold)
                    Text("OpenRing \(OpenRingVersion.releaseTag) (\(appVersionString)) • Author & Maintainer: AMathur20")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                Link(destination: OpenRingVersion.githubRepoURL) {
                    HStack(spacing: 10) {
                        Image(systemName: "chevron.left.forwardslash.chevron.right")
                            .foregroundColor(Theme.nominal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Source Code on GitHub")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                                .foregroundColor(.primary)
                            Text("github.com/AMathur20/OpenRing")
                                .font(.caption)
                                .foregroundColor(Theme.nominal)
                        }
                        Spacer()
                        Image(systemName: "arrow.up.right.square")
                            .foregroundColor(Theme.nominal)
                    }
                    .padding(12)
                    .background(Theme.secondaryBackground)
                    .cornerRadius(10)
                }

                Text("OpenRing is built under the GNU General Public License Version 3 (GPLv3) with an explicit Section 7 Mobile Distribution Exception granting rights to distribute through the Apple App Store and Google Play Store while legally requiring all source code modifications to remain 100% free and open source.")
                    .font(.body)
                    .foregroundColor(.secondary)

                Divider()

                Text("Third-Party Acknowledgments")
                    .font(.headline)

                VStack(alignment: .leading, spacing: 10) {
                    Text("• **Th0rgal/open_oura**: Essential Oura Ring BLE protocol reverse engineering and hardware research.")
                    Text("• **llama.cpp** (by Georgi Gerganov & contributors): On-device Apple Metal GPU inference runtime (`b13556`).")
                    Text("• **Qwen3** (Apache 2.0): Curated quantized on-device coaching models.")
                    Text("• **Apple Accelerate**: Vectorized DSP (vDSP) signal processing.")
                    Text("• **Apple SQLite3**: Native Write-Ahead Logging embedded storage.")
                }
                .font(.footnote)
                .foregroundColor(.secondary)
            }
            .padding(16)
        }
        .navigationTitle("Licenses & Credits")
    }

    // MARK: - Product Roadmap View

    private var roadmapView: some View {
        List {
            Section {
                roadmapMilestoneRow(
                    icon: "checkmark.seal.fill",
                    color: Theme.optimal,
                    title: "v1.0 — Production Sideload Release",
                    badge: "Shipped",
                    items: [
                        "Production Hardening, Background BLE Sync & Encryption at Rest (v1.0, DEC-034): full CoreBluetooth willRestoreState background BLE sync via OpenRingAppDelegate + bounded 25s UIBackgroundTask incremental drain & WAL checkpoint (keeping Metal GPU weights strictly foreground-only), native Apple hardware AES-256 SQLite Data Protection (SQLITE_OPEN_FILEPROTECTION_COMPLETEUNTILFIRSTUSERAUTHENTICATION + FileProtectionType upgrade matching Keychain AfterFirstUnlock), verified 100,000-sample on-disk WAL scale benchmark (< 250 MB/yr, < 50 ms 30d range queries), automated Zero-Telemetry Biometric Air-Gap & DEC-005/DEC-014 audit, custom 1024×1024 App Icon + obsidian Launch Screen, and clean Config/OpenRing.xcconfig local signing.",
                        "Gen 3 Decoders, Overnight SpO2 & Daytime Stress (v0.9, DEC-033): upgraded multi-sample 0x6F/0x70 SpO2 & 0x77 optical DC decoders, newly decoded 0x6C feature sessions, 0x43/0x45/0x61 ASCII firmware diagnostics, 0x4A PPG amplitude, 0x5C sleep metadata, 0x6D signed sensor blocks (9B/13B), and labeled 0x7E/0x7F Real Steps ML vectors; hardware-verified opt-in Overnight SpO2 Sensing (0x04) toggle in Ring Connection; SQLite v10_spo2_and_stress storage (rawReprocessVersion=10, zero Readiness penalty); non-diagnostic OvernightSpO2Card on Sleep (with Breathing Regularity tiers & 1-tap Ring Features link); stillness-gated 15-min DaytimeStressCard & multi-day Restored vs. Stressed trend chart on Readiness; compact SpO2/Stress Recovery AI context preserving DEC-031 KV cache; and SpO2/Stress CSV & JSON exports.",
                        "5th Tab — Workout Tracking & Hardware-Verified Exercise HR (v0.8, DEC-032): live Gen 3 Exercise HR streaming (2f 03 22 03 02 start / 2f 03 22 03 00 guaranteed LED-off stop, paired 0x73 PPG+ACM FFT peak decoder with motion-artifact & harmonic rejection, 0x74 ACM intensity, 6s cursor-isolated micro-poll & mid-workout reconnect re-arming), SQLite v9_workout_sessions crash-safe 15s WAL checkpointing & relaunch recovery, 5-tab bar (Readiness | Sleep | Workouts | Recovery | Settings) with swipe-safe dropdown activity picker (8 ring-safe types), opt-in Keep Screen Awake toggle, WorkoutDetailSheet timeline & 5-zone breakdown, inline Age + Heart Rate Zones view in Settings (Tanaka Max HR + manual override + 5 standard zones), compact Recovery AI workout context (preserving DEC-031 KV cache & active-workout preload suppression), and Workouts CSV/JSON exports.",
                        "Edge AI Latency Optimization & Step-by-Step Telemetry (v0.7.6, DEC-031): conditional morning launch/sync model preload + system-prompt KV-cache pre-warm (only when today has no overnight data yet, foreground-only with memory-warning & background guards), token-level KV prefix reuse via llama_memory_seq_rm, compact PromptBuilder format + Metal Flash Attention (LLAMA_FLASH_ATTN_TYPE_ENABLED) & n_ctx=1024 (-31% Peak RAM, 2× faster Qwen3-4B synthesis), and 3-step Load/Prefill/Decode telemetry strip with KV hit counter & Warm badge.",
                        "Sleep & Readiness Firmware Calibration & UI Polish (v0.7.5, DEC-030): exact Gen 3 Ring Burst 0x58/0x4C Sleep Score & 7-contributor parity, recalibrated morning Raw Sensors fallback curves & 35/10/10/10/10/15/10 weights, raw 30-second 0x5A latency/wake & 0x72/0x6A motion fidelity (v8 schema), 0x80 nocturnal HR isolation, Sleep Firmware Audit (.txt) export, reusable graphical mini-calendar DateNavigationHeader across Readiness/Sleep/Recovery, and aligned X-axis padding across all 4 Readiness trend charts.",
                        "Daily Steps Counter & Activity Telemetry (v0.7): calibrated 0x50 active-pair & 0x47/0x6B motion decoders, v7_activity_steps SQLite storage with day-level 0x50 > 0x47 precedence, Readiness DailyStepsCard with 24-hour hourly bar chart & multi-day steps trend, independent Distance Units (mi/km) & Daily Step Goal preferences, Recovery AI activity-load prompt context, and CSV/JSON Activity & Steps export.",
                        "Morning-to-Burst alignment, Edge AI memory protection & UI polish (v0.6): percentile + ultradian + smoothed nocturnal heuristic staging & stillness-gated vitals (aligned with open_oura/ecore), iOS increased-memory-limit entitlement + explicit memory-warning interruption notice, updated Ring Burst stale-coaching banner (v6 schema), Sleep tab auto-advancing to synced date, Metal GPU loading state in Recovery card, Liquid Glass tab bar swipe sync fix, crisp monospaced sync progress digits, and untruncated About subtitle.",
                        "Sleep & Readiness stability, Ring Charging & Edge AI Model Picker (v0.5.5): primary ≥ 3h & Ring Burst sleep priority, rejecting < 15m/all-awake heuristic fragments, 0x6A respiratory rate inheritance across restarts, atomic SleepViewModel reloads, smooth scroll-friendly hypnogram scrubbing & zero-flash progress bars, clean Ring Burst pill, live Ring Charging indicators (0x0D) on Readiness & Settings, and native Edge AI Active Model dropdown selector.",
                        "Edge AI profiling & protocol hardening (v0.5): live Edge AI RSS & latency performance indicator (< 5 s target profiling via Darwin phys_footprint), pre-night priorEvaluation EMA prompt alignment, 0x6A nocturnal respiratory rate wired into Readiness Body Balance, structural decoders (0x49 / 0x4C / 0x4F / 0x44 / 0x6F / 0x70), persistent 0x42 ring-clock anchor, PacketReassemblyEngine buffer-cap & desync recovery, 0x25-gated key provisioning, and dedicated About OpenRing sub-page.",
                        "Phase 6B On-Device Edge AI (v0.4): real llama.cpp b13556 + Apple Metal GPU inference, explicit user-triggered SHA-256 in-app downloader for Qwen3-1.7B (~1.11 GB) & Qwen3-4B (~2.50 GB) in Apache 2.0 /no_think mode, automatic MockInferenceBackend fallback, structured coaching section rendering, and 4-tab swipe navigation.",
                        "UI polish & DEC-024 scoring calibration (v0.3.2–v0.3.3): 7-contributor Sleep Score, Recovery Index 6-hour rule, ±2.5 bpm RHR deadband, two-sided ±0.5 °C temperature deviation, 14d/60d dual-window HRV & Sleep Balance, 85/70/60 qualitative tiers, 0x58 contributor decoder, interactive 7d/14d/30d trend window scaling, all-4-stage sleep percentages, and Raw Sensors vs. Ring Burst pill.",
                        "Gen 3 overnight decoders & core foundation (v0.1–v0.3.1.1): CoreBluetooth GATT 98ED + AES-128-ECB + Keychain, 0x5A MSB-first 30s hardware hypnogram + 0x76 bedtime anchoring, 0x6A/0x72/0x60/0x75/0x80 decoders, lossless raw-packet reprocessing, 64-event cursor sync + auto-reconnect, °F/°C toggle, Ring Connection & Advanced Options sub-pages, CSV/JSON exports, and dual Swift 6.1/6.4 parity."
                    ]
                )
            } header: {
                Text("Current Release")
            }

            Section {
                roadmapMilestoneRow(
                    icon: "sparkles.rectangle.stack.fill",
                    color: Theme.remSleep,
                    title: "v2.0 — Model Updater & Platforms",
                    badge: "Up Next",
                    items: [
                        "Opt-in in-app model updater for similar-size (~1.1 GB / ~2.5 GB) model upgrades with pinned SHA-256.",
                        "Custom .gguf model swapping via the iOS Files app.",
                        "Optional Apple App Store release, iPad / macOS adaptive layouts, and native Android client."
                    ]
                )

                roadmapMilestoneRow(
                    icon: "heart.text.square.fill",
                    color: Theme.critical,
                    title: "v3.0 — Ecosystem & Hardware",
                    badge: "v3.0",
                    items: [
                        "Write to Apple Health (HealthKit): opt-in on-device sync of sleep stages, resting heart rate, HRV, skin temperature, and daily steps while preserving zero cloud egress.",
                        "Oura Ring Gen 4 & Gen 5 Support (ref. Th0rgal/open_oura & adhikary97/RingScope): unified clean-room RingProtocolProfile generation adapter validated via unit tests, Gen 4/5 mock profiles, and experimental community testing."
                    ]
                )
            } header: {
                Text("Beyond v1.0")
            }
        }
        .navigationTitle("Product Roadmap")
    }

    private func roadmapMilestoneRow(
        icon: String,
        color: Color,
        title: String,
        badge: String,
        items: [String]
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundColor(color)

                Text(title)
                    .font(.headline)

                Spacer()

                Text(badge)
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .foregroundColor(color)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(color.opacity(0.14))
                    .clipShape(Capsule())
            }

            VStack(alignment: .leading, spacing: 6) {
                ForEach(items, id: \.self) { item in
                    HStack(alignment: .top, spacing: 6) {
                        Text("•")
                            .foregroundColor(.secondary)
                        Text(item)
                            .font(.footnote)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var appVersionString: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? OpenRingVersion.appVersion
    }
}
