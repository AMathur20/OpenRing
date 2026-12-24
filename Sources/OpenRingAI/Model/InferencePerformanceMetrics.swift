import Foundation
import Darwin

/// Low-overhead Darwin Mach process memory sampler for on-device Edge AI profiling (`phys_footprint` / Jetsam budget tracking).
public enum ProcessMemorySampler {

    /// Returns the current process physical memory footprint in bytes via Darwin `TASK_VM_INFO` (`phys_footprint`),
    /// falling back to `MACH_TASK_BASIC_INFO` (`resident_size`) if unavailable.
    public static func currentPhysicalFootprintBytes() -> UInt64 {
        var vmInfo = task_vm_info_data_t()
        var vmCount = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let vmResult = withUnsafeMutablePointer(to: &vmInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(vmCount)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &vmCount)
            }
        }
        if vmResult == KERN_SUCCESS && vmInfo.phys_footprint > 0 {
            return vmInfo.phys_footprint
        }

        var basicInfo = mach_task_basic_info_data_t()
        var basicCount = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info_data_t>.size / MemoryLayout<natural_t>.size)
        let basicResult = withUnsafeMutablePointer(to: &basicInfo) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(basicCount)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), intPtr, &basicCount)
            }
        }
        if basicResult == KERN_SUCCESS {
            return basicInfo.resident_size
        }

        return 0
    }

    /// Formats a byte count into a concise human-readable string (`"184.2 MB"`, `"1.42 GB"`).
    public static func formattedBytes(_ bytes: UInt64) -> String {
        let gib: Double = 1_073_741_824.0
        let mib: Double = 1_048_576.0
        let value = Double(bytes)
        if value >= gib {
            return String(format: "%.2f GB", value / gib)
        }
        return String(format: "%.1f MB", value / mib)
    }
}

/// Live latency, step-by-step phase timings, throughput, and physical memory telemetry captured for an on-device Edge AI synthesis run.
public struct InferencePerformanceMetrics: Sendable, Codable, Equatable {
    public let modelTag: String
    public let isSimulated: Bool
    public let baselineMemoryBytes: UInt64
    public let peakMemoryBytes: UInt64
    public let postUnloadMemoryBytes: UInt64?
    public let modelLoadSeconds: Double
    public let prefillSeconds: Double
    public let decodeSeconds: Double
    public let wasPreloaded: Bool
    public let cachedPrefixTokens: Int
    public let totalPromptTokens: Int
    public let timeToFirstTokenMs: Double
    public let totalDurationSeconds: Double
    public let tokensGenerated: Int
    public let tokensPerSecond: Double
    public let meetsLatencyTarget: Bool
    public let recordedAt: Date

    public init(
        modelTag: String,
        isSimulated: Bool,
        baselineMemoryBytes: UInt64,
        peakMemoryBytes: UInt64,
        postUnloadMemoryBytes: UInt64? = nil,
        modelLoadSeconds: Double = 0.0,
        prefillSeconds: Double = 0.0,
        decodeSeconds: Double = 0.0,
        wasPreloaded: Bool = false,
        cachedPrefixTokens: Int = 0,
        totalPromptTokens: Int = 0,
        timeToFirstTokenMs: Double,
        totalDurationSeconds: Double,
        tokensGenerated: Int,
        tokensPerSecond: Double,
        meetsLatencyTarget: Bool? = nil,
        recordedAt: Date = Date()
    ) {
        self.modelTag = modelTag
        self.isSimulated = isSimulated
        self.baselineMemoryBytes = baselineMemoryBytes
        self.peakMemoryBytes = max(baselineMemoryBytes, peakMemoryBytes)
        self.postUnloadMemoryBytes = postUnloadMemoryBytes
        self.modelLoadSeconds = max(0.0, modelLoadSeconds)
        self.prefillSeconds = max(0.0, prefillSeconds)
        self.decodeSeconds = max(0.0, decodeSeconds)
        self.wasPreloaded = wasPreloaded
        self.cachedPrefixTokens = max(0, cachedPrefixTokens)
        self.totalPromptTokens = max(0, totalPromptTokens)
        self.timeToFirstTokenMs = max(0.0, timeToFirstTokenMs)
        self.totalDurationSeconds = max(0.0, totalDurationSeconds)
        self.tokensGenerated = max(0, tokensGenerated)
        self.tokensPerSecond = max(0.0, tokensPerSecond)
        self.meetsLatencyTarget = meetsLatencyTarget ?? (totalDurationSeconds < 5.0)
        self.recordedAt = recordedAt
    }

    public var peakMemoryFormatted: String {
        ProcessMemorySampler.formattedBytes(peakMemoryBytes)
    }

    public var baselineMemoryFormatted: String {
        ProcessMemorySampler.formattedBytes(baselineMemoryBytes)
    }

    public var postUnloadMemoryFormatted: String? {
        postUnloadMemoryBytes.map(ProcessMemorySampler.formattedBytes)
    }

    /// True autoregressive decode throughput (`tokensGenerated / decodeSeconds`), excluding cold load and prompt prefill.
    public var decodeTokensPerSecond: Double {
        guard decodeSeconds > 0.0001 else { return tokensPerSecond }
        return Double(tokensGenerated) / decodeSeconds
    }

    public var summaryText: String {
        let loadPart = (wasPreloaded && modelLoadSeconds < 0.005)
            ? "Load Warm"
            : String(format: "Load %.2fs", modelLoadSeconds)
        let prefillPart: String
        if cachedPrefixTokens > 0 && totalPromptTokens > 0 {
            prefillPart = String(format: "Prefill %.2fs (KV %d/%d)", prefillSeconds, cachedPrefixTokens, totalPromptTokens)
        } else {
            prefillPart = String(format: "Prefill %.2fs", prefillSeconds)
        }
        return String(
            format: "%@ · %@ · Decode %.2fs (%.1f tok/s) · %d tok · %.2fs total · Peak %@",
            loadPart,
            prefillPart,
            decodeSeconds,
            decodeTokensPerSecond,
            tokensGenerated,
            totalDurationSeconds,
            peakMemoryFormatted
        )
    }

    /// Returns a copy with `postUnloadMemoryBytes` populated after model weights are unloaded.
    public func withPostUnloadMemoryBytes(_ bytes: UInt64) -> InferencePerformanceMetrics {
        InferencePerformanceMetrics(
            modelTag: modelTag,
            isSimulated: isSimulated,
            baselineMemoryBytes: baselineMemoryBytes,
            peakMemoryBytes: peakMemoryBytes,
            postUnloadMemoryBytes: bytes,
            modelLoadSeconds: modelLoadSeconds,
            prefillSeconds: prefillSeconds,
            decodeSeconds: decodeSeconds,
            wasPreloaded: wasPreloaded,
            cachedPrefixTokens: cachedPrefixTokens,
            totalPromptTokens: totalPromptTokens,
            timeToFirstTokenMs: timeToFirstTokenMs,
            totalDurationSeconds: totalDurationSeconds,
            tokensGenerated: tokensGenerated,
            tokensPerSecond: tokensPerSecond,
            meetsLatencyTarget: meetsLatencyTarget,
            recordedAt: recordedAt
        )
    }
}
