import Foundation
import CryptoKit
import Combine
import OpenRingCore

/// Lifecycle state of an individual curated GGUF model on disk.
public enum EdgeModelDownloadState: Sendable, Equatable {
    case notDownloaded
    case downloading(progress: Double, bytesWritten: Int64, totalBytes: Int64)
    case verifying
    case downloaded(fileURL: URL, fileSizeBytes: Int64)
    case failed(message: String)

    public var isDownloaded: Bool {
        if case .downloaded = self { return true }
        return false
    }

    public var isInProgress: Bool {
        switch self {
        case .downloading, .verifying: return true
        default: return false
        }
    }
}

/// Errors thrown during explicit user-triggered model download or SHA-256 verification.
public enum ModelDownloadError: Error, LocalizedError, Equatable, Sendable {
    case invalidHTTPResponse(Int)
    case fileSizeMismatch(expected: Int64, actual: Int64)
    case sha256Mismatch(expected: String, actual: String)
    case cancelled
    case filesystemError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidHTTPResponse(let code):
            return "Download failed with HTTP status \(code)."
        case .fileSizeMismatch(let expected, let actual):
            return "Downloaded file size mismatch (got \(actual) bytes, expected \(expected) bytes)."
        case .sha256Mismatch:
            return "SHA-256 checksum verification failed. File was removed for safety."
        case .cancelled:
            return "Download cancelled."
        case .filesystemError(let msg):
            return "Model storage error: \(msg)"
        }
    }
}

/// Abstraction over streaming GGUF file downloads, enabling 100% offline unit tests.
public protocol ModelDownloading: Sendable {
    func download(
        from url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (_ bytesWritten: Int64, _ totalBytes: Int64) -> Void
    ) async throws
}

/// Production `URLSessionDownloadDelegate` implementation streaming GGUF bytes directly to disk
/// without loading multi-gigabyte weights into RAM. Used ONLY when the user explicitly initiates a download (`DEC-006`/`DEC-021`).
public final class URLSessionModelDownloader: ModelDownloading, @unchecked Sendable {
    public init() {}

    public func download(
        from url: URL,
        to destinationURL: URL,
        onProgress: @escaping @Sendable (_ bytesWritten: Int64, _ totalBytes: Int64) -> Void
    ) async throws {
        let delegate = StreamingDownloadDelegate(destinationURL: destinationURL, onProgress: onProgress)
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = true
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60 * 60 * 2 // 2 hours max for 2.5 GB on slow Wi-Fi
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                delegate.installContinuation(continuation)
                let task = session.downloadTask(with: url)
                delegate.installTask(task)
                task.resume()
            }
            session.finishTasksAndInvalidate()
        } onCancel: {
            delegate.cancel()
            session.invalidateAndCancel()
        }
    }
}

private final class StreamingDownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let destinationURL: URL
    private let onProgress: @Sendable (Int64, Int64) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var downloadTask: URLSessionDownloadTask?
    private var isCompleted: Bool = false

    init(
        destinationURL: URL,
        onProgress: @escaping @Sendable (Int64, Int64) -> Void
    ) {
        self.destinationURL = destinationURL
        self.onProgress = onProgress
    }

    func installContinuation(_ continuation: CheckedContinuation<Void, Error>) {
        lock.lock()
        self.continuation = continuation
        lock.unlock()
    }

    func installTask(_ task: URLSessionDownloadTask) {
        lock.lock()
        self.downloadTask = task
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        let task = downloadTask
        lock.unlock()
        task?.cancel()
        finish(with: .failure(ModelDownloadError.cancelled))
    }

    private func finish(with result: Result<Void, Error>) {
        lock.lock()
        guard !isCompleted else {
            lock.unlock()
            return
        }
        isCompleted = true
        let cont = continuation
        continuation = nil
        downloadTask = nil
        lock.unlock()

        switch result {
        case .success:
            cont?.resume()
        case .failure(let error):
            cont?.resume(throwing: error)
        }
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64,
        totalBytesExpectedToWrite: Int64
    ) {
        onProgress(totalBytesWritten, totalBytesExpectedToWrite)
    }

    func urlSession(
        _ session: URLSession,
        downloadTask: URLSessionDownloadTask,
        didFinishDownloadingTo location: URL
    ) {
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            finish(with: .failure(ModelDownloadError.invalidHTTPResponse(http.statusCode)))
            return
        }

        do {
            let fm = FileManager.default
            let parent = destinationURL.deletingLastPathComponent()
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            if fm.fileExists(atPath: destinationURL.path) {
                try fm.removeItem(at: destinationURL)
            }
            try fm.moveItem(at: location, to: destinationURL)
            finish(with: .success(()))
        } catch {
            finish(with: .failure(ModelDownloadError.filesystemError(error.localizedDescription)))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        if (error as NSError).code == NSURLErrorCancelled {
            finish(with: .failure(ModelDownloadError.cancelled))
        } else {
            finish(with: .failure(error))
        }
    }
}

/// Manages explicit user-initiated downloads, streaming SHA-256 verification, iCloud backup exclusion,
/// local storage, deletion, and active model selection for on-device Qwen3 GGUF models.
///
/// Strictly adheres to `DEC-006` / `DEC-021`: performs zero automatic or background network requests.
@MainActor
public final class ModelDownloadManager: ObservableObject {

    // MARK: - Published State

    @Published public private(set) var states: [String: EdgeModelDownloadState] = [:]
    @Published public private(set) var activeModelId: String?

    // MARK: - Configuration & Dependencies

    public let catalog: [EdgeModelDescriptor]
    public let modelsDirectory: URL
    public let activeModelDefaultsKey: String
    public let logger: DiagnosticLogger

    private let userDefaults: UserDefaults
    private let downloader: any ModelDownloading
    private let backupExcluder: @Sendable (URL) throws -> Void
    private var downloadTasks: [String: Task<Void, Never>] = [:]

    /// Optional async callback fired whenever the active model selection changes (or is deleted / auto-selected).
    public var onActiveModelChanged: (@Sendable (EdgeModelDescriptor?, URL?) async -> Void)?

    // MARK: - Initialization

    public init(
        catalog: [EdgeModelDescriptor] = EdgeModelCatalog.allModels,
        modelsDirectory: URL? = nil,
        userDefaults: UserDefaults = .standard,
        activeModelDefaultsKey: String = "org.openring.ai.activeModelId",
        downloader: any ModelDownloading = URLSessionModelDownloader(),
        backupExcluder: @escaping @Sendable (URL) throws -> Void = ModelDownloadManager.applyBackupExclusion(to:),
        logger: DiagnosticLogger = .shared
    ) {
        self.catalog = catalog
        self.modelsDirectory = modelsDirectory ?? Self.defaultModelsDirectory()
        self.userDefaults = userDefaults
        self.activeModelDefaultsKey = activeModelDefaultsKey
        self.downloader = downloader
        self.backupExcluder = backupExcluder
        self.logger = logger

        try? FileManager.default.createDirectory(at: self.modelsDirectory, withIntermediateDirectories: true)
        try? self.backupExcluder(self.modelsDirectory)

        self.activeModelId = userDefaults.string(forKey: activeModelDefaultsKey)
        refreshLocalStates()
    }

    // MARK: - Public Queries

    public func state(for modelId: String) -> EdgeModelDownloadState {
        states[modelId] ?? .notDownloaded
    }

    public func localFileURL(for descriptor: EdgeModelDescriptor) -> URL {
        modelsDirectory.appendingPathComponent(descriptor.fileName, isDirectory: false)
    }

    public func activeModelDescriptor() -> EdgeModelDescriptor? {
        guard let id = activeModelId else { return nil }
        return catalog.first { $0.id == id }
    }

    public func activeModelFileURL() -> URL? {
        guard let descriptor = activeModelDescriptor() else { return nil }
        let url = localFileURL(for: descriptor)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }

    /// Total bytes occupied on disk by downloaded catalog models.
    public var totalDownloadedBytes: Int64 {
        var total: Int64 = 0
        for descriptor in catalog {
            if case .downloaded(_, let size) = state(for: descriptor.id) {
                total += size
            }
        }
        return total
    }

    /// Re-scans `modelsDirectory` and synchronizes `states` and `activeModelId` with disk reality.
    public func refreshLocalStates() {
        let fm = FileManager.default
        for descriptor in catalog {
            // Preserve live download / verification progress
            if let existing = states[descriptor.id], existing.isInProgress {
                continue
            }
            let fileURL = localFileURL(for: descriptor)
            if fm.fileExists(atPath: fileURL.path),
               let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
               let size = attrs[.size] as? Int64,
               size > 0 {
                states[descriptor.id] = .downloaded(fileURL: fileURL, fileSizeBytes: size)
            } else {
                states[descriptor.id] = .notDownloaded
            }
        }

        // If persisted activeModelId no longer exists on disk, fall back cleanly to Mock (nil)
        if let currentId = activeModelId {
            let exists = catalog.contains { $0.id == currentId } && state(for: currentId).isDownloaded
            if !exists {
                activeModelId = nil
                userDefaults.removeObject(forKey: activeModelDefaultsKey)
            }
        }
    }

    // MARK: - Download Lifecycle

    /// Explicitly starts downloading a curated model from its pinned Hugging Face commit URL,
    /// verifies exact byte size and streaming SHA-256 checksum, excludes it from iCloud backup,
    /// and selects it as active if no other on-device model is active.
    public func startDownload(for descriptor: EdgeModelDescriptor) {
        guard !state(for: descriptor.id).isInProgress else { return }

        let targetURL = localFileURL(for: descriptor)
        let partURL = modelsDirectory.appendingPathComponent("\(descriptor.fileName).part", isDirectory: false)
        let expectedSize = descriptor.expectedFileSizeBytes
        let expectedSHA256 = descriptor.sha256Hex
        let downloader = self.downloader
        let backupExcluder = self.backupExcluder
        let logger = self.logger

        states[descriptor.id] = .downloading(progress: 0.0, bytesWritten: 0, totalBytes: expectedSize)
        logger.logAsync(.ai, level: .info, "User initiated model download: \(descriptor.modelTag) (\(descriptor.formattedFileSize))")

        let progressHandler: @Sendable (Int64, Int64) -> Void = { [weak self] bytesWritten, totalBytes in
            guard let manager = self else { return }
            let effectiveTotal = totalBytes > 0 ? totalBytes : expectedSize
            let progress = effectiveTotal > 0 ? min(1.0, max(0.0, Double(bytesWritten) / Double(effectiveTotal))) : 0.0
            Task { @MainActor in
                guard case .downloading = manager.state(for: descriptor.id) else { return }
                manager.states[descriptor.id] = .downloading(
                    progress: progress,
                    bytesWritten: bytesWritten,
                    totalBytes: effectiveTotal
                )
            }
        }

        let task = Task { [weak self] in
            do {
                try FileManager.default.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                if FileManager.default.fileExists(atPath: partURL.path) {
                    try? FileManager.default.removeItem(at: partURL)
                }

                try await downloader.download(from: descriptor.downloadURL, to: partURL, onProgress: progressHandler)

                try Task.checkCancellation()

                await MainActor.run { [weak self] in
                    self?.states[descriptor.id] = .verifying
                }

                // Stream 1 MB-chunked SHA-256 verification off the MainActor (never loads 2.5 GB into RAM)
                let verifiedSize = try await Task.detached(priority: .userInitiated) {
                    try Self.verifyFile(
                        at: partURL,
                        expectedSHA256: expectedSHA256,
                        expectedSizeBytes: expectedSize
                    )
                }.value

                try Task.checkCancellation()

                let fm = FileManager.default
                if fm.fileExists(atPath: targetURL.path) {
                    try fm.removeItem(at: targetURL)
                }
                try fm.moveItem(at: partURL, to: targetURL)
                try backupExcluder(targetURL)

                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.downloadTasks[descriptor.id] = nil
                    self.states[descriptor.id] = .downloaded(fileURL: targetURL, fileSizeBytes: verifiedSize)
                    logger.logAsync(.ai, level: .info, "Verified & installed \(descriptor.modelTag) (\(verifiedSize) bytes)")

                    if self.activeModelId == nil {
                        self.selectModel(id: descriptor.id)
                    }
                }
            } catch is CancellationError {
                try? FileManager.default.removeItem(at: partURL)
                await MainActor.run { [weak self] in
                    self?.downloadTasks[descriptor.id] = nil
                    self?.states[descriptor.id] = .notDownloaded
                }
            } catch ModelDownloadError.cancelled {
                try? FileManager.default.removeItem(at: partURL)
                await MainActor.run { [weak self] in
                    self?.downloadTasks[descriptor.id] = nil
                    self?.states[descriptor.id] = .notDownloaded
                }
            } catch {
                try? FileManager.default.removeItem(at: partURL)
                let message = error.localizedDescription
                logger.logAsync(.ai, level: .error, "Model download/verification failed for \(descriptor.modelTag): \(message)")
                await MainActor.run { [weak self] in
                    self?.downloadTasks[descriptor.id] = nil
                    self?.states[descriptor.id] = .failed(message: message)
                }
            }
        }

        downloadTasks[descriptor.id] = task
    }

    /// Cancels an active download and cleans up any `.part` temporary file.
    public func cancelDownload(for modelId: String) {
        downloadTasks[modelId]?.cancel()
        downloadTasks[modelId] = nil
        if let descriptor = catalog.first(where: { $0.id == modelId }) {
            let partURL = modelsDirectory.appendingPathComponent("\(descriptor.fileName).part", isDirectory: false)
            try? FileManager.default.removeItem(at: partURL)
        }
        states[modelId] = .notDownloaded
        logger.logAsync(.ai, level: .info, "Cancelled model download: \(modelId)")
    }

    /// Awaits completion of an in-flight download task for `modelId` (no-op if none is active).
    public func waitForDownload(modelId: String) async {
        await downloadTasks[modelId]?.value
    }

    /// Deletes a downloaded model file from disk. If it was active, automatically switches to
    /// another downloaded model or falls back to Simulated Mock (`nil`).
    public func deleteModel(_ descriptor: EdgeModelDescriptor) throws {
        downloadTasks[descriptor.id]?.cancel()
        downloadTasks[descriptor.id] = nil

        let fileURL = localFileURL(for: descriptor)
        let partURL = modelsDirectory.appendingPathComponent("\(descriptor.fileName).part", isDirectory: false)
        let fm = FileManager.default
        if fm.fileExists(atPath: partURL.path) {
            try? fm.removeItem(at: partURL)
        }
        if fm.fileExists(atPath: fileURL.path) {
            try fm.removeItem(at: fileURL)
        }

        states[descriptor.id] = .notDownloaded
        logger.logAsync(.ai, level: .info, "Deleted local model: \(descriptor.modelTag)")

        if activeModelId == descriptor.id {
            let fallbackDownloaded = catalog.first { $0.id != descriptor.id && state(for: $0.id).isDownloaded }
            selectModel(id: fallbackDownloaded?.id)
        }
    }

    /// Selects the active inference model (`nil` switches immediately to Simulated Mock fallback).
    public func selectModel(id: String?) {
        if let id {
            guard let descriptor = catalog.first(where: { $0.id == id }),
                  case .downloaded(let fileURL, _) = state(for: id) else {
                return
            }
            activeModelId = id
            userDefaults.set(id, forKey: activeModelDefaultsKey)
            notifyActiveModelChanged(descriptor: descriptor, fileURL: fileURL)
        } else {
            activeModelId = nil
            userDefaults.removeObject(forKey: activeModelDefaultsKey)
            notifyActiveModelChanged(descriptor: nil, fileURL: nil)
        }
    }

    private func notifyActiveModelChanged(descriptor: EdgeModelDescriptor?, fileURL: URL?) {
        guard let callback = onActiveModelChanged else { return }
        Task {
            await callback(descriptor, fileURL)
        }
    }

    // MARK: - Streaming SHA-256 & Filesystem Helpers

    public nonisolated static func defaultModelsDirectory() -> URL {
        let fm = FileManager.default
        if let appSupport = try? fm.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) {
            return appSupport
                .appendingPathComponent("openring", isDirectory: true)
                .appendingPathComponent("models", isDirectory: true)
        }
        return fm.temporaryDirectory.appendingPathComponent("openring-models", isDirectory: true)
    }

    /// Marks a file or directory excluded from iCloud / Time Machine backups (`isExcludedFromBackup = true`).
    public nonisolated static func applyBackupExclusion(to url: URL) throws {
        var mutableURL = url
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        try mutableURL.setResourceValues(resourceValues)
    }

    /// Computes lowercase hex SHA-256 by streaming the file in 1 MB chunks (constant ~1 MB RAM footprint).
    public nonisolated static func computeSHA256Hex(fileURL: URL, chunkSize: Int = 1_048_576) throws -> String {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }

        var hasher = SHA256()
        let effectiveChunkSize = max(4096, chunkSize)

        while true {
            let chunk: Data? = try autoreleasepool {
                try handle.read(upToCount: effectiveChunkSize)
            }
            guard let data = chunk, !data.isEmpty else { break }
            hasher.update(data: data)
        }

        let digest = hasher.finalize()
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Verifies exact byte size (when `expectedSizeBytes` is non-nil) and streaming SHA-256 hex checksum.
    public nonisolated static func verifyFile(
        at fileURL: URL,
        expectedSHA256: String,
        expectedSizeBytes: Int64? = nil
    ) throws -> Int64 {
        let attrs = try FileManager.default.attributesOfItem(atPath: fileURL.path)
        let actualSize = (attrs[.size] as? Int64) ?? 0
        if let expectedSizeBytes, actualSize != expectedSizeBytes {
            throw ModelDownloadError.fileSizeMismatch(expected: expectedSizeBytes, actual: actualSize)
        }

        let actualHash = try computeSHA256Hex(fileURL: fileURL)
        let normalizedExpected = expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard actualHash == normalizedExpected else {
            throw ModelDownloadError.sha256Mismatch(expected: normalizedExpected, actual: actualHash)
        }
        return actualSize
    }
}
