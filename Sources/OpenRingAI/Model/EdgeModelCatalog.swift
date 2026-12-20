import Foundation

/// Hardware RAM tier for on-device quantized Edge AI models.
public enum EdgeModelTier: String, Sendable, Codable, Equatable, CaseIterable {
    case compact
    case standard

    public var displayLabel: String {
        switch self {
        case .compact: return "Compact"
        case .standard: return "Standard"
        }
    }
}

/// Immutable descriptor for a pinned, SHA-256-verified on-device GGUF model.
public struct EdgeModelDescriptor: Sendable, Codable, Equatable, Identifiable {
    public let id: String
    public let tier: EdgeModelTier
    public let displayName: String
    public let modelTag: String
    public let fileName: String
    public let downloadURL: URL
    public let expectedFileSizeBytes: Int64
    public let sha256Hex: String
    public let license: String
    public let recommendedMinMemoryGB: Int
    public let summary: String

    /// Formatted decimal gigabyte string (e.g. `"1.11 GB"`, `"2.50 GB"`).
    public var formattedFileSize: String {
        let gb = Double(expectedFileSizeBytes) / 1_000_000_000.0
        return String(format: "%.2f GB", gb)
    }

    public init(
        id: String,
        tier: EdgeModelTier,
        displayName: String,
        modelTag: String,
        fileName: String,
        downloadURL: URL,
        expectedFileSizeBytes: Int64,
        sha256Hex: String,
        license: String,
        recommendedMinMemoryGB: Int,
        summary: String
    ) {
        self.id = id
        self.tier = tier
        self.displayName = displayName
        self.modelTag = modelTag
        self.fileName = fileName
        self.downloadURL = downloadURL
        self.expectedFileSizeBytes = expectedFileSizeBytes
        self.sha256Hex = sha256Hex
        self.license = license
        self.recommendedMinMemoryGB = recommendedMinMemoryGB
        self.summary = summary
    }
}

/// Curated catalog of pinned Apache 2.0 Qwen3 GGUF models for local-first Metal GPU inference (Phase 6B).
public enum EdgeModelCatalog {

    /// Compact 1.7B model (~1.11 GB) recommended for 4–6 GB RAM devices.
    public static let qwen3Compact = EdgeModelDescriptor(
        id: "qwen3-1.7b-q4_k_m",
        tier: .compact,
        displayName: "Qwen3 1.7B (Compact)",
        modelTag: "Qwen3-1.7B-Q4_K_M",
        fileName: "Qwen3-1.7B-Q4_K_M.gguf",
        downloadURL: URL(string: "https://huggingface.co/unsloth/Qwen3-1.7B-GGUF/resolve/d7f544eead698dbd1f15126ef60b45a1e1933222/Qwen3-1.7B-Q4_K_M.gguf")!,
        expectedFileSizeBytes: 1_107_409_472,
        sha256Hex: "b139949c5bd74937ad8ed8c8cf3d9ffb1e99c866c823204dc42c0d91fa181897",
        license: "Apache 2.0",
        recommendedMinMemoryGB: 4,
        summary: "Fast, memory-efficient 4-bit model tailored for 4–6 GB RAM iPhones."
    )

    /// Standard 4B model (~2.50 GB) recommended for 8 GB+ RAM devices (iPhone 15 Pro / 16 / Apple Silicon Mac).
    public static let qwen3Standard = EdgeModelDescriptor(
        id: "qwen3-4b-q4_k_m",
        tier: .standard,
        displayName: "Qwen3 4B (Standard)",
        modelTag: "Qwen3-4B-Q4_K_M",
        fileName: "Qwen3-4B-Q4_K_M.gguf",
        downloadURL: URL(string: "https://huggingface.co/unsloth/Qwen3-4B-GGUF/resolve/22c9fc8a8c7700b76a1789366280a6a5a1ad1120/Qwen3-4B-Q4_K_M.gguf")!,
        expectedFileSizeBytes: 2_497_281_312,
        sha256Hex: "f6f851777709861056efcdad3af01da38b31223a3ba26e61a4f8bf3a2195813a",
        license: "Apache 2.0",
        recommendedMinMemoryGB: 8,
        summary: "Higher-nuance on-device sports physiology synthesis for 8 GB+ RAM devices."
    )

    /// All curated models in ascending size order.
    public static let allModels: [EdgeModelDescriptor] = [
        qwen3Compact,
        qwen3Standard
    ]

    /// Looks up a catalog descriptor by its stable identifier.
    public static func model(id: String) -> EdgeModelDescriptor? {
        allModels.first { $0.id == id }
    }

    /// Physical RAM threshold (~7.5 GB) separating 8 GB+ devices from 4–6 GB devices.
    public static let standardModelMinPhysicalMemoryBytes: UInt64 = 7_500_000_000

    /// Current device physical memory in bytes.
    public static var devicePhysicalMemoryBytes: UInt64 {
        ProcessInfo.processInfo.physicalMemory
    }

    /// Current device physical memory in GiB.
    public static var devicePhysicalMemoryGB: Double {
        Double(devicePhysicalMemoryBytes) / 1_073_741_824.0
    }

    /// Selects the recommended model tier based on device physical RAM.
    public static func recommendedModel(
        physicalMemoryBytes: UInt64 = devicePhysicalMemoryBytes
    ) -> EdgeModelDescriptor {
        physicalMemoryBytes >= standardModelMinPhysicalMemoryBytes ? qwen3Standard : qwen3Compact
    }
}
