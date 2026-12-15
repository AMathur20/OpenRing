import Foundation

/// A single structured entry recorded by `DiagnosticLogger`.
public struct DiagnosticEntry: Sendable, Identifiable, Codable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let subsystem: DiagnosticLogger.Subsystem
    public let level: DiagnosticLogger.Level
    public let message: String

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        subsystem: DiagnosticLogger.Subsystem,
        level: DiagnosticLogger.Level,
        message: String
    ) {
        self.id = id
        self.timestamp = timestamp
        self.subsystem = subsystem
        self.level = level
        self.message = message
    }

    /// Formats the entry as a single human-readable diagnostic log line.
    public var formattedLine: String {
        let formattedTime = timestamp.formatted(
            .iso8601.year().month().day().time(includingFractionalSeconds: true)
        )
        return "[\(formattedTime)] [\(level.rawValue)] [\(subsystem.rawValue)] \(message)"
    }
}

/// Offline, bounded ring-buffered diagnostic logger for local troubleshooting across subsystems.
public actor DiagnosticLogger {

    public enum Subsystem: String, Sendable, Codable, CaseIterable {
        case ble = "BLEEngine"
        case sync = "SyncCoordinator"
        case database = "DatabaseService"
        case ai = "LLMInferenceService"
        case app = "OpenRingApp"
    }

    public enum Level: String, Sendable, Codable, CaseIterable {
        case debug = "DEBUG"
        case info = "INFO"
        case warning = "WARN"
        case error = "ERROR"
    }

    /// Shared singleton logger used across app modules.
    public static let shared = DiagnosticLogger()

    /// Maximum number of entries retained in the ring buffer.
    public let capacity: Int

    private var ringBuffer: [DiagnosticEntry?]
    private var writeIndex: Int = 0
    private var entryCount: Int = 0

    public init(capacity: Int = 500) {
        let normalizedCapacity = max(1, capacity)
        self.capacity = normalizedCapacity
        self.ringBuffer = Array(repeating: nil, count: normalizedCapacity)
    }

    /// Appends a diagnostic entry into the bounded ring buffer.
    public func log(_ subsystem: Subsystem, level: Level = .info, _ message: String) {
        let entry = DiagnosticEntry(
            subsystem: subsystem,
            level: level,
            message: message
        )
        ringBuffer[writeIndex] = entry
        writeIndex = (writeIndex + 1) % capacity
        if entryCount < capacity {
            entryCount += 1
        }
    }

    /// Fire-and-forget logging bridge for non-async or delegate contexts.
    public nonisolated func logAsync(_ subsystem: Subsystem, level: Level = .info, _ message: String) {
        Task {
            await self.log(subsystem, level: level, message)
        }
    }

    /// Returns stored diagnostic entries in chronological order (oldest first), optionally filtered by subsystem.
    public func entries(subsystem: Subsystem? = nil) -> [DiagnosticEntry] {
        guard entryCount > 0 else { return [] }

        var ordered: [DiagnosticEntry] = []
        ordered.reserveCapacity(entryCount)

        let startIndex = (entryCount == capacity) ? writeIndex : 0
        for offset in 0..<entryCount {
            let idx = (startIndex + offset) % capacity
            if let entry = ringBuffer[idx] {
                if subsystem == nil || entry.subsystem == subsystem {
                    ordered.append(entry)
                }
            }
        }
        return ordered
    }

    /// Clears all stored diagnostic entries.
    public func clear() {
        ringBuffer = Array(repeating: nil, count: capacity)
        writeIndex = 0
        entryCount = 0
    }

    /// Renders stored entries (optionally filtered by subsystem) as newline-delimited text.
    public func exportText(subsystem: Subsystem? = nil) -> String {
        entries(subsystem: subsystem).map(\.formattedLine).joined(separator: "\n")
    }
}
