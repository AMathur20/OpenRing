import SwiftUI
import OpenRingAI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// Dedicated Edge AI Model Manager sub-page navigated from Settings → Edge AI Engine (`v0.4`, Phase 6B).
/// Allows explicit user-triggered HTTPS + SHA-256 download, activation, deletion, and Mock fallback switching.
public struct EdgeAIManagerView: View {
    @ObservedObject public var viewModel: SettingsViewModel
    @ObservedObject public var downloadManager: ModelDownloadManager

    @State private var deleteErrorMessage: String?
    @State private var copiedShaModelId: String?

    public init(viewModel: SettingsViewModel, downloadManager: ModelDownloadManager? = nil) {
        self.viewModel = viewModel
        self.downloadManager = downloadManager ?? viewModel.modelDownloadManager
    }

    private var recommendedModel: EdgeModelDescriptor {
        EdgeModelCatalog.recommendedModel()
    }

    public var body: some View {
        List {
            // Section 1: Device Hardware, Recommendation & Zero-Telemetry Privacy Note
            Section("Device Hardware & Recommendation") {
                HStack {
                    Label("Device Memory", systemImage: "memorychip")
                    Spacer()
                    Text(String(format: "%.1f GB RAM", EdgeModelCatalog.devicePhysicalMemoryGB))
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundColor(.secondary)
                }

                HStack {
                    Label("Recommended Tier", systemImage: "sparkles")
                    Spacer()
                    Text(recommendedModel.displayName)
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(Theme.nominal)
                }

                HStack {
                    Label("Active Engine", systemImage: viewModel.isSimulatedBackend ? "cpu" : "bolt.fill")
                    Spacer()
                    Text(viewModel.isSimulatedBackend ? "Simulated Fallback" : "On-Device Metal GPU")
                        .font(.subheadline)
                        .fontWeight(.semibold)
                        .foregroundColor(viewModel.isSimulatedBackend ? Theme.strain : Theme.optimal)
                }

                if downloadManager.totalDownloadedBytes > 0 {
                    HStack {
                        Label("Models Storage Used", systemImage: "internaldrive")
                        Spacer()
                        Text(Self.formattedBytes(downloadManager.totalDownloadedBytes))
                            .font(.system(.subheadline, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                }

                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .font(.title3)
                        .foregroundColor(Theme.optimal)

                    Text("Models download directly from Hugging Face over HTTPS with SHA-256 verification. Your biometric data never leaves your device.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 4)
            }

            // Section 2: Live Performance & Memory Indicator (v0.5)
            Section("Performance & Memory") {
                HStack {
                    Label("App Memory Footprint", systemImage: "gauge.with.needle")
                    Spacer()
                    Text("Now: \(viewModel.currentMemoryFootprintFormatted)")
                        .font(.system(.subheadline, design: .monospaced))
                        .foregroundColor(.secondary)
                    Button {
                        viewModel.refreshMemoryFootprint()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption)
                    }
                    .buttonStyle(.borderless)
                    .foregroundColor(Theme.nominal)
                    .accessibilityLabel("Refresh memory footprint")
                }

                if let metrics = viewModel.lastPerformanceMetrics {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(metrics.meetsLatencyTarget ? Theme.optimal : Theme.strain)
                            .frame(width: 8, height: 8)
                        Text(metrics.meetsLatencyTarget ? "< 5 s Target Met" : "> 5 s Latency")
                            .font(.caption)
                            .fontWeight(.semibold)
                            .foregroundColor(metrics.meetsLatencyTarget ? Theme.optimal : Theme.strain)
                        Spacer()
                        Text(metrics.modelTag)
                            .font(.system(.caption2, design: .monospaced))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    HStack {
                        Text("Total Latency")
                        Spacer()
                        Text(String(format: "%.2f s", metrics.totalDurationSeconds))
                            .font(.system(.subheadline, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    HStack {
                        Text("Time to First Token")
                        Spacer()
                        Text(String(format: "%.0f ms", metrics.timeToFirstTokenMs))
                            .font(.system(.subheadline, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    HStack {
                        Text("Throughput")
                        Spacer()
                        Text(String(format: "%.1f tok/s (%d tok)", metrics.tokensPerSecond, metrics.tokensGenerated))
                            .font(.system(.subheadline, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    HStack {
                        Text("Memory (Baseline → Peak)")
                        Spacer()
                        Text("\(metrics.baselineMemoryFormatted) → \(metrics.peakMemoryFormatted)")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundColor(.secondary)
                    }

                    if let postUnload = metrics.postUnloadMemoryFormatted {
                        HStack {
                            Text("Post-Unload Memory")
                            Spacer()
                            Text(postUnload)
                                .font(.system(.subheadline, design: .monospaced))
                                .foregroundColor(Theme.optimal)
                        }
                    }
                } else {
                    Text("Generate a Recovery Coach briefing to capture live TTFT, throughput (tok/s), and peak Metal memory telemetry.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            // Section 3: Curated Apache 2.0 Qwen3 Models
            Section("On-Device Models (Qwen3 · Apache 2.0)") {
                ForEach(downloadManager.catalog) { descriptor in
                    modelCardRow(for: descriptor)
                }
            }

            // Section 3: Simulated Fallback
            Section {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Simulated Fallback (Mock)")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                        Text("Zero-storage deterministic coaching summary used when no on-device GGUF model is active.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer()

                    if downloadManager.activeModelId == nil {
                        activeBadge
                    } else {
                        Button("Use Fallback") {
                            downloadManager.selectModel(id: nil)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                .padding(.vertical, 4)
            } header: {
                Text("Simulated Fallback")
            } footer: {
                Text("OpenRing automatically falls back to Simulated Mode whenever no on-device GGUF model is downloaded or selected. Switching models takes effect immediately without restarting the app.")
            }
        }
        .navigationTitle("Edge AI Engine")
        .alert("Model Storage Error", isPresented: Binding(
            get: { deleteErrorMessage != nil },
            set: { if !$0 { deleteErrorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { deleteErrorMessage = nil }
        } message: {
            Text(deleteErrorMessage ?? "")
        }
        .task {
            downloadManager.refreshLocalStates()
            viewModel.startObservingAIStatus()
            viewModel.refreshMemoryFootprint()
            await viewModel.loadAIStatus()
        }
    }

    // MARK: - Model Row

    @ViewBuilder
    private func modelCardRow(for descriptor: EdgeModelDescriptor) -> some View {
        let state = downloadManager.state(for: descriptor.id)
        let isRecommended = (descriptor.id == recommendedModel.id)
        let isActive = (downloadManager.activeModelId == descriptor.id)

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 8) {
                Text(descriptor.displayName)
                    .font(.headline)

                if isRecommended {
                    Text("Recommended")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(Theme.nominal)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Theme.nominal.opacity(0.14))
                        .clipShape(Capsule())
                }

                Spacer()

                if isActive && state.isDownloaded {
                    activeBadge
                }
            }

            HStack(spacing: 8) {
                Text("~\(descriptor.formattedFileSize)")
                    .font(.system(.caption, design: .monospaced))
                    .fontWeight(.semibold)
                Text("·")
                Text(descriptor.license)
                    .font(.caption)
                Text("·")
                Text("\(descriptor.recommendedMinMemoryGB) GB+ RAM")
                    .font(.caption)
            }
            .foregroundColor(.secondary)

            Text(descriptor.summary)
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            sha256IntegrityBlock(for: descriptor, state: state)

            stateControls(for: descriptor, state: state, isActive: isActive)
        }
        .padding(.vertical, 6)
    }

    // MARK: - SHA-256 Verification Block

    @ViewBuilder
    private func sha256IntegrityBlock(
        for descriptor: EdgeModelDescriptor,
        state: EdgeModelDownloadState
    ) -> some View {
        let isCopied = (copiedShaModelId == descriptor.id)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                switch state {
                case .downloaded:
                    Image(systemName: "checkmark.shield.fill")
                        .font(.caption)
                        .foregroundColor(Theme.optimal)
                    Text("SHA-256 Verified")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(Theme.optimal)

                case .verifying:
                    ProgressView()
                        .scaleEffect(0.65)
                    Text("Verifying SHA-256 against pinned digest...")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(Theme.nominal)

                case .failed:
                    Image(systemName: "xmark.shield.fill")
                        .font(.caption)
                        .foregroundColor(Theme.critical)
                    Text("Verification / Download Failed")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(Theme.critical)

                case .notDownloaded, .downloading:
                    Image(systemName: "lock.shield")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text("Pinned SHA-256")
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(.secondary)
                }

                Spacer()

                Button {
                    copyToClipboard(descriptor.sha256Hex)
                    copiedShaModelId = descriptor.id
                    let targetId = descriptor.id
                    Task {
                        try? await Task.sleep(for: .milliseconds(1500))
                        guard !Task.isCancelled else { return }
                        if copiedShaModelId == targetId {
                            copiedShaModelId = nil
                        }
                    }
                } label: {
                    Label(isCopied ? "Copied" : "Copy SHA-256", systemImage: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.caption2)
                }
                .buttonStyle(.borderless)
                .foregroundColor(isCopied ? Theme.optimal : Theme.nominal)
            }

            Text(descriptor.sha256Hex)
                .font(.system(.caption2, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(sha256BackgroundTint(for: state))
        .cornerRadius(8)
    }

    private func sha256BackgroundTint(for state: EdgeModelDownloadState) -> Color {
        switch state {
        case .downloaded: return Theme.optimal.opacity(0.08)
        case .verifying: return Theme.nominal.opacity(0.08)
        case .failed: return Theme.critical.opacity(0.08)
        case .notDownloaded, .downloading: return Theme.secondaryBackground
        }
    }

    @ViewBuilder
    private func stateControls(
        for descriptor: EdgeModelDescriptor,
        state: EdgeModelDownloadState,
        isActive: Bool
    ) -> some View {
        switch state {
        case .notDownloaded:
            Button {
                downloadManager.startDownload(for: descriptor)
            } label: {
                Label("Download (\(descriptor.formattedFileSize))", systemImage: "arrow.down.circle.fill")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.nominal)
            .controlSize(.small)

        case .downloading(let progress, let bytesWritten, let totalBytes):
            VStack(alignment: .leading, spacing: 6) {
                ProgressView(value: progress, total: 1.0)
                    .tint(Theme.nominal)

                HStack {
                    Text("\(Self.formattedBytes(bytesWritten)) / \(Self.formattedBytes(totalBytes)) · \(Int((progress * 100.0).rounded()))%")
                        .font(.system(.caption2, design: .monospaced))
                        .foregroundColor(.secondary)

                    Spacer()

                    Button("Cancel", role: .destructive) {
                        downloadManager.cancelDownload(for: descriptor.id)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }

        case .verifying:
            HStack(spacing: 8) {
                ProgressView()
                    .scaleEffect(0.8)
                Text("Verifying SHA-256...")
                    .font(.caption)
                    .foregroundColor(Theme.nominal)
            }

        case .downloaded(_, let fileSizeBytes):
            HStack(spacing: 10) {
                if !isActive {
                    Button {
                        downloadManager.selectModel(id: descriptor.id)
                    } label: {
                        Label("Use Model", systemImage: "checkmark.circle")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.optimal)
                    .controlSize(.small)
                } else {
                    Text("Installed · \(Self.formattedBytes(fileSizeBytes))")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                Spacer()

                Button(role: .destructive) {
                    do {
                        try downloadManager.deleteModel(descriptor)
                    } catch {
                        deleteErrorMessage = error.localizedDescription
                    }
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

        case .failed(let message):
            VStack(alignment: .leading, spacing: 8) {
                Text(message)
                    .font(.caption2)
                    .foregroundColor(Theme.critical)
                    .fixedSize(horizontal: false, vertical: true)

                Button {
                    downloadManager.startDownload(for: descriptor)
                } label: {
                    Label("Retry Download", systemImage: "arrow.clockwise")
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.strain)
                .controlSize(.small)
            }
        }
    }

    private var activeBadge: some View {
        Text("Active")
            .font(.caption2)
            .fontWeight(.semibold)
            .foregroundColor(Theme.optimal)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Theme.optimal.opacity(0.14))
            .clipShape(Capsule())
    }

    private static func formattedBytes(_ bytes: Int64) -> String {
        if bytes >= 1_000_000_000 {
            return String(format: "%.2f GB", Double(bytes) / 1_000_000_000.0)
        }
        return String(format: "%.1f MB", Double(bytes) / 1_000_000.0)
    }

    private func copyToClipboard(_ text: String) {
        #if canImport(UIKit)
        UIPasteboard.general.string = text
        #elseif canImport(AppKit)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #endif
    }
}
