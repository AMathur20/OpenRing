import Foundation
#if canImport(llama)
import llama
#endif

/// Streaming filter that suppresses `<think>...</think>` reasoning blocks across arbitrary token chunk boundaries
/// while trimming any leading whitespace left behind before the first visible token.
internal struct ThinkingTagStreamFilter: Sendable {
    private static let openTag = PromptBuilder.thinkOpenToken
    private static let closeTag = PromptBuilder.thinkCloseToken

    private var inThinkBlock: Bool = false
    private var pending: String = ""
    private var hasEmittedVisibleContent: Bool = false

    internal init() {}

    internal mutating func append(_ chunk: String) -> String {
        guard !chunk.isEmpty else { return "" }
        pending.append(chunk)
        var emitted = ""

        while !pending.isEmpty {
            if inThinkBlock {
                if let closeRange = pending.range(of: Self.closeTag) {
                    pending.removeSubrange(pending.startIndex..<closeRange.upperBound)
                    inThinkBlock = false
                } else {
                    let keepTail = max(0, Self.closeTag.count - 1)
                    if pending.count > keepTail {
                        let dropEnd = pending.index(pending.endIndex, offsetBy: -keepTail)
                        pending.removeSubrange(pending.startIndex..<dropEnd)
                    }
                    break
                }
            } else {
                if let openRange = pending.range(of: Self.openTag) {
                    let prefix = String(pending[pending.startIndex..<openRange.lowerBound])
                    emitted.append(emitVisible(prefix))
                    pending.removeSubrange(pending.startIndex..<openRange.upperBound)
                    inThinkBlock = true
                } else if let partialIndex = partialOpenTagStartIndex(in: pending) {
                    let safePrefix = String(pending[pending.startIndex..<partialIndex])
                    emitted.append(emitVisible(safePrefix))
                    pending.removeSubrange(pending.startIndex..<partialIndex)
                    break
                } else {
                    let chunkOut = pending
                    pending.removeAll(keepingCapacity: true)
                    emitted.append(emitVisible(chunkOut))
                    break
                }
            }
        }

        return emitted
    }

    internal mutating func flush() -> String {
        defer { pending.removeAll(keepingCapacity: false) }
        guard !inThinkBlock, !pending.isEmpty else { return "" }
        return emitVisible(pending)
    }

    private mutating func emitVisible(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        if hasEmittedVisibleContent {
            return text
        }
        let trimmed = text.drop(while: { $0.isWhitespace || $0.isNewline })
        guard !trimmed.isEmpty else { return "" }
        hasEmittedVisibleContent = true
        return String(trimmed)
    }

    private func partialOpenTagStartIndex(in text: String) -> String.Index? {
        let maxPrefixLen = min(text.count, Self.openTag.count - 1)
        guard maxPrefixLen > 0 else { return nil }
        for length in stride(from: maxPrefixLen, through: 1, by: -1) {
            let start = text.index(text.endIndex, offsetBy: -length)
            if Self.openTag.hasPrefix(text[start...]) {
                return start
            }
        }
        return nil
    }
}

/// Thread-safe cancellation token shared between `LlamaCppBackend` actor methods and the serial C runtime queue.
private final class LlamaCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }
}

#if canImport(llama)
/// One-time process-wide initialization guard for `llama_backend_init()`.
private enum LlamaBackendGlobalInit {
    private static let lock = NSLock()
    private static nonisolated(unsafe) var isInitialized = false

    static func ensureInitialized() {
        lock.lock()
        defer { lock.unlock() }
        if !isInitialized {
            llama_backend_init()
            isInitialized = true
        }
    }
}

/// Owns raw C pointers for `llama_model` and `llama_context`, plus KV-cache prefix tracking.
/// Invariant: All reads, writes, and frees MUST execute exclusively on `LlamaCppBackend.runtimeQueue`.
private final class LlamaRuntimeHandles: @unchecked Sendable {
    var model: OpaquePointer?
    var context: OpaquePointer?
    /// Exact token IDs currently resident at positions `[0 ..< cachedPrefixTokens.count]` in sequence 0's KV cache.
    var cachedPrefixTokens: [llama_token] = []
    var lastReusedPrefixTokenCount: Int = 0
    var lastPromptTokenCount: Int = 0

    func clearPrefixCache() {
        cachedPrefixTokens.removeAll(keepingCapacity: false)
    }

    func freeAll() {
        cachedPrefixTokens.removeAll(keepingCapacity: false)
        lastReusedPrefixTokenCount = 0
        lastPromptTokenCount = 0
        if let ctx = context {
            llama_free(ctx)
            context = nil
        }
        if let mdl = model {
            llama_model_free(mdl)
            model = nil
        }
    }
}

/// Tokenizes `text` using the active `llama_vocab` with `parse_special = true`.
private func tokenizeLlamaPrompt(_ text: String, vocab: OpaquePointer) -> [llama_token] {
    let utf8Bytes = Array(text.utf8)
    let requiredCount = utf8Bytes.withUnsafeBufferPointer { buf -> Int32 in
        guard let base = buf.baseAddress else { return 0 }
        return base.withMemoryRebound(to: CChar.self, capacity: buf.count) { cStr in
            llama_tokenize(vocab, cStr, Int32(buf.count), nil, 0, false, true)
        }
    }
    let tokenCapacity = max(1, Int(abs(requiredCount)) + 16)
    var rawTokens = [llama_token](repeating: 0, count: tokenCapacity)
    let tokenizedCount = utf8Bytes.withUnsafeBufferPointer { buf -> Int32 in
        guard let base = buf.baseAddress else { return 0 }
        return base.withMemoryRebound(to: CChar.self, capacity: buf.count) { cStr in
            rawTokens.withUnsafeMutableBufferPointer { tokBuf in
                llama_tokenize(
                    vocab,
                    cStr,
                    Int32(buf.count),
                    tokBuf.baseAddress,
                    Int32(tokBuf.count),
                    false,
                    true
                )
            }
        }
    }
    guard tokenizedCount > 0 else { return [] }
    return Array(rawTokens.prefix(Int(tokenizedCount)))
}

/// Computes the longest shared token prefix length between a cached KV prefix and a new prompt,
/// leaving at least 1 trailing prompt token uncached so logits are always computed for generation.
internal func reusablePrefixTokenCount<T: Equatable>(cached: [T], prompt: [T]) -> Int {
    guard !cached.isEmpty, prompt.count > 1 else { return 0 }
    let limit = min(cached.count, prompt.count - 1)
    var matched = 0
    while matched < limit && cached[matched] == prompt[matched] {
        matched += 1
    }
    return matched
}
#else
/// Computes the longest shared token prefix length between a cached KV prefix and a new prompt,
/// leaving at least 1 trailing prompt token uncached so logits are always computed for generation.
internal func reusablePrefixTokenCount<T: Equatable>(cached: [T], prompt: [T]) -> Int {
    guard !cached.isEmpty, prompt.count > 1 else { return 0 }
    let limit = min(cached.count, prompt.count - 1)
    var matched = 0
    while matched < limit && cached[matched] == prompt[matched] {
        matched += 1
    }
    return matched
}
#endif

/// Metal GPU-accelerated on-device `llama.cpp` GGUF inference backend (DEC-012 / Phase 6B).
///
/// When compiled with the `llama.xcframework` binary target (`canImport(llama)`), executes real local
/// Metal-offloaded Qwen3 / GGUF inference using the non-deprecated `b13556` extended batch API.
/// When built in environments without `llama.xcframework` (e.g. standalone `swiftc` TestRunner),
/// honestly reports `isSimulated == true` and `isRuntimeCompiledWithLlamaCpp == false`.
public actor LlamaCppBackend: InferenceBackend {

    // MARK: - Compile-Time Runtime Capability

    /// Indicates whether this binary was compiled and linked against `llama.xcframework`.
    public static var isRuntimeCompiledWithLlamaCpp: Bool {
        #if canImport(llama)
        return true
        #else
        return false
        #endif
    }

    /// 4-byte ASCII magic header (`"GGUF"`) required at byte offset 0 of every valid GGUF model file.
    public static let ggufMagicHeader: [UInt8] = [0x47, 0x47, 0x55, 0x46]

    // MARK: - Properties

    public private(set) var isLoaded: Bool = false
    private var modelPath: String?
    public nonisolated let modelTag: String
    public nonisolated let isSimulated: Bool
    public nonisolated let backendDisplayName: String

    private let contextLength: UInt32
    private let batchSize: UInt32
    private let gpuLayers: Int32
    private let runtimeQueue = DispatchQueue(label: "org.openring.ai.llamacpp.runtime", qos: .userInitiated)
    private var activeCancelFlag: LlamaCancelFlag?

    #if canImport(llama)
    private let handles = LlamaRuntimeHandles()
    #endif

    // MARK: - Initialization

    public init(
        modelTag: String = EdgeModelCatalog.qwen3Standard.modelTag,
        backendDisplayName: String? = nil,
        contextLength: UInt32 = 1024,
        batchSize: UInt32 = 512,
        gpuLayers: Int32 = 99
    ) {
        self.modelTag = modelTag
        self.contextLength = contextLength
        self.batchSize = batchSize
        self.gpuLayers = gpuLayers
        #if canImport(llama)
        self.isSimulated = false
        self.backendDisplayName = backendDisplayName ?? "On-Device AI (\(modelTag) · Metal)"
        #else
        self.isSimulated = true
        self.backendDisplayName = backendDisplayName ?? "LlamaCppBackend Fallback (llama.cpp Not Linked)"
        #endif
    }

    deinit {
        activeCancelFlag?.cancel()
        #if canImport(llama)
        let box = handles
        runtimeQueue.async {
            box.freeAll()
        }
        #endif
    }

    // MARK: - GGUF File Validation

    /// Validates that `path` exists on disk and begins with the 4-byte `"GGUF"` magic header.
    public static func validateGGUFFile(at path: String) throws {
        guard FileManager.default.fileExists(atPath: path) else {
            throw InferenceError.modelLoadFailed("GGUF model file does not exist at path: \(path)")
        }

        guard let handle = FileHandle(forReadingAtPath: path) else {
            throw InferenceError.modelLoadFailed("Unable to open GGUF model file at path: \(path)")
        }
        defer { try? handle.close() }

        let headerData: Data
        do {
            headerData = try handle.read(upToCount: 4) ?? Data()
        } catch {
            throw InferenceError.modelLoadFailed("Unable to read GGUF header at path: \(path) (\(error.localizedDescription))")
        }

        guard headerData.count == 4, Array(headerData) == ggufMagicHeader else {
            throw InferenceError.modelLoadFailed("Invalid GGUF file header at path: \(path)")
        }
    }

    // MARK: - InferenceBackend Implementation

    public func loadModel(at path: String) async throws {
        try Self.validateGGUFFile(at: path)

        activeCancelFlag?.cancel()
        activeCancelFlag = nil
        self.isLoaded = false
        self.modelPath = nil

        #if canImport(llama)
        let box = self.handles
        let nCtx = self.contextLength
        let nBatch = self.batchSize
        let nGpuLayers = self.gpuLayers
        let queue = self.runtimeQueue

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                box.freeAll()
                LlamaBackendGlobalInit.ensureInitialized()

                var modelParams = llama_model_default_params()
                modelParams.n_gpu_layers = nGpuLayers
                modelParams.load_mode = LLAMA_LOAD_MODE_MMAP

                guard let loadedModel = llama_model_load_from_file(path, modelParams) else {
                    continuation.resume(
                        throwing: InferenceError.modelLoadFailed("llama_model_load_from_file returned NULL for \(path)")
                    )
                    return
                }

                var ctxParams = llama_context_default_params()
                ctxParams.n_ctx = nCtx
                ctxParams.n_batch = nBatch
                ctxParams.n_ubatch = nBatch
                ctxParams.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_ENABLED
                let threadCount = Int32(max(1, min(6, ProcessInfo.processInfo.activeProcessorCount - 1)))
                ctxParams.n_threads = threadCount
                ctxParams.n_threads_batch = threadCount
                ctxParams.no_perf = true

                guard let loadedCtx = llama_init_from_model(loadedModel, ctxParams) else {
                    llama_model_free(loadedModel)
                    continuation.resume(throwing: InferenceError.contextAllocationFailed)
                    return
                }

                box.model = loadedModel
                box.context = loadedCtx
                continuation.resume()
            }
        }
        #endif

        self.modelPath = path
        self.isLoaded = true
    }

    public func unloadModel() async {
        activeCancelFlag?.cancel()
        activeCancelFlag = nil
        self.isLoaded = false
        self.modelPath = nil

        #if canImport(llama)
        let box = self.handles
        let queue = self.runtimeQueue
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                box.freeAll()
                continuation.resume()
            }
        }
        #endif
    }

    /// Pre-evaluates a static prompt prefix (system prompt + biometric table header) into sequence 0's KV cache.
    /// Subsequent `generate(prompt:maxTokens:)` calls reuse all matching prefix tokens without re-prefilling them.
    public func prewarmPromptPrefix(_ prefix: String) async {
        guard isLoaded, !prefix.isEmpty else { return }

        #if canImport(llama)
        activeCancelFlag?.cancel()
        let cancelFlag = LlamaCancelFlag()
        self.activeCancelFlag = cancelFlag

        let box = self.handles
        let queue = self.runtimeQueue

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async {
                defer { continuation.resume() }

                guard !cancelFlag.isCancelled,
                      let model = box.model,
                      let ctx = box.context,
                      let vocab = llama_model_get_vocab(model),
                      let memory = llama_get_memory(ctx) else {
                    return
                }

                let nCtx = Int(max(64, llama_n_ctx(ctx)))
                let nBatch = Int(max(1, llama_n_batch(ctx)))
                let prefixTokens = tokenizeLlamaPrompt(prefix, vocab: vocab)
                guard !prefixTokens.isEmpty, prefixTokens.count < nCtx - 64 else { return }

                // Skip redundant prewarm if the exact prefix is already resident in KV memory
                if box.cachedPrefixTokens.count >= prefixTokens.count,
                   Array(box.cachedPrefixTokens.prefix(prefixTokens.count)) == prefixTokens,
                   llama_memory_seq_pos_min(memory, 0) == 0,
                   llama_memory_seq_pos_max(memory, 0) >= llama_pos(prefixTokens.count - 1) {
                    return
                }

                llama_memory_clear(memory, true)
                box.clearPrefixCache()

                guard let batch = llama_batch_ext_init(ctx) else { return }
                defer { llama_batch_ext_free(batch) }

                var currentPosition: llama_pos = 0
                var offset = 0
                while offset < prefixTokens.count {
                    if cancelFlag.isCancelled {
                        llama_memory_clear(memory, true)
                        box.clearPrefixCache()
                        return
                    }
                    llama_batch_ext_clear(batch)
                    let chunkEnd = min(offset + nBatch, prefixTokens.count)
                    for i in offset..<chunkEnd {
                        let idx = llama_batch_ext_add_token(batch, 0, prefixTokens[i])
                        if idx < 0 {
                            llama_memory_clear(memory, true)
                            box.clearPrefixCache()
                            return
                        }
                        var pos = currentPosition
                        _ = llama_batch_ext_set_pos(batch, idx, &pos)
                        _ = llama_batch_ext_set_output_logits(batch, idx, false)
                        currentPosition += 1
                    }
                    if llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch) != 0 {
                        llama_memory_clear(memory, true)
                        box.clearPrefixCache()
                        return
                    }
                    offset = chunkEnd
                }

                box.cachedPrefixTokens = prefixTokens
            }
        }
        #endif
    }

    public var lastPromptPrefixCacheStats: (reusedTokens: Int, totalPromptTokens: Int)? {
        get async {
            #if canImport(llama)
            let box = self.handles
            let queue = self.runtimeQueue
            return await withCheckedContinuation { continuation in
                queue.async {
                    guard box.lastPromptTokenCount > 0 else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: (box.lastReusedPrefixTokenCount, box.lastPromptTokenCount))
                }
            }
            #else
            return nil
            #endif
        }
    }

    public func generate(prompt: String, maxTokens: Int = 256) async throws -> AsyncStream<String> {
        guard isLoaded, let path = self.modelPath else {
            throw InferenceError.modelNotLoaded
        }

        guard FileManager.default.fileExists(atPath: path) else {
            throw InferenceError.modelLoadFailed("Model weight file missing at runtime: \(path)")
        }

        activeCancelFlag?.cancel()
        let cancelFlag = LlamaCancelFlag()
        self.activeCancelFlag = cancelFlag
        let effectiveMaxTokens = max(1, min(maxTokens, 1024))

        #if canImport(llama)
        let box = self.handles
        let queue = self.runtimeQueue

        return AsyncStream { continuation in
            continuation.onTermination = { _ in
                cancelFlag.cancel()
            }

            queue.async {
                defer { continuation.finish() }

                guard !cancelFlag.isCancelled,
                      let model = box.model,
                      let ctx = box.context,
                      let vocab = llama_model_get_vocab(model) else {
                    return
                }

                // Tokenize prompt (parse_special=true so ChatML / Llama-3 special tokens map to control IDs)
                var promptTokens = tokenizeLlamaPrompt(prompt, vocab: vocab)
                guard !promptTokens.isEmpty else { return }

                let nCtx = Int(max(64, llama_n_ctx(ctx)))
                let nBatch = Int(max(1, llama_n_batch(ctx)))
                let maxPromptTokens = max(1, nCtx - min(effectiveMaxTokens, nCtx / 2) - 8)
                if promptTokens.count > maxPromptTokens {
                    promptTokens = Array(promptTokens.suffix(maxPromptTokens))
                }

                // Reuse any matching KV-cache prefix (e.g. pre-warmed system prompt + table header)
                var reusedPrefixCount = 0
                if let memory = llama_get_memory(ctx) {
                    let candidateReuse = reusablePrefixTokenCount(
                        cached: box.cachedPrefixTokens,
                        prompt: promptTokens
                    )
                    if candidateReuse > 0,
                       llama_memory_seq_pos_min(memory, 0) == 0,
                       llama_memory_seq_pos_max(memory, 0) >= llama_pos(candidateReuse - 1),
                       llama_memory_seq_rm(memory, 0, llama_pos(candidateReuse), -1) {
                        reusedPrefixCount = candidateReuse
                    } else {
                        llama_memory_clear(memory, true)
                        box.clearPrefixCache()
                    }
                } else {
                    box.clearPrefixCache()
                }

                box.lastReusedPrefixTokenCount = reusedPrefixCount
                box.lastPromptTokenCount = promptTokens.count

                // Allocate extended batch (b13556 non-deprecated API)
                guard let batch = llama_batch_ext_init(ctx) else { return }
                defer { llama_batch_ext_free(batch) }

                // Prompt prefill in n_batch chunks starting right after the reused KV prefix
                var currentPosition: llama_pos = llama_pos(reusedPrefixCount)
                var offset = reusedPrefixCount
                while offset < promptTokens.count {
                    if cancelFlag.isCancelled {
                        box.cachedPrefixTokens = Array(promptTokens.prefix(Int(currentPosition)))
                        return
                    }
                    llama_batch_ext_clear(batch)
                    let chunkEnd = min(offset + nBatch, promptTokens.count)
                    for i in offset..<chunkEnd {
                        let idx = llama_batch_ext_add_token(batch, 0, promptTokens[i])
                        if idx < 0 {
                            if let memory = llama_get_memory(ctx) {
                                llama_memory_clear(memory, true)
                            }
                            box.clearPrefixCache()
                            return
                        }
                        var pos = currentPosition
                        _ = llama_batch_ext_set_pos(batch, idx, &pos)
                        let isLastPromptToken = (i == promptTokens.count - 1)
                        _ = llama_batch_ext_set_output_logits(batch, idx, isLastPromptToken)
                        currentPosition += 1
                    }
                    if llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch) != 0 {
                        if let memory = llama_get_memory(ctx) {
                            llama_memory_clear(memory, true)
                        }
                        box.clearPrefixCache()
                        return
                    }
                    offset = chunkEnd
                }

                // All prompt tokens [0 ..< promptTokens.count] are now resident in sequence 0's KV cache
                box.cachedPrefixTokens = promptTokens

                // Configure Qwen3 non-thinking sampler chain (top_k=40, top_p=0.9, min_p=0.05, temp=0.6)
                var samplerChainParams = llama_sampler_chain_default_params()
                samplerChainParams.no_perf = true
                guard let sampler = llama_sampler_chain_init(samplerChainParams) else { return }
                defer { llama_sampler_free(sampler) }

                llama_sampler_chain_add(sampler, llama_sampler_init_top_k(40))
                llama_sampler_chain_add(sampler, llama_sampler_init_top_p(0.9, 1))
                llama_sampler_chain_add(sampler, llama_sampler_init_min_p(0.05, 1))
                llama_sampler_chain_add(sampler, llama_sampler_init_temp(0.6))
                llama_sampler_chain_add(sampler, llama_sampler_init_dist(UInt32(LLAMA_DEFAULT_SEED)))

                // Autoregressive generation loop with multi-byte UTF-8 safety and <think> tag suppression
                var pendingUTF8 = Data()
                var thinkFilter = ThinkingTagStreamFilter()
                var pieceBuffer = [CChar](repeating: 0, count: 128)

                for _ in 0..<effectiveMaxTokens {
                    if cancelFlag.isCancelled { return }

                    let sampledToken = llama_sampler_sample(sampler, ctx, -1)
                    if llama_vocab_is_eog(vocab, sampledToken) {
                        break
                    }

                    let pieceLength = pieceBuffer.withUnsafeMutableBufferPointer { buf in
                        llama_token_to_piece(vocab, sampledToken, buf.baseAddress, Int32(buf.count), 0, false)
                    }

                    let tokenBytes: [UInt8]
                    if pieceLength > 0 {
                        tokenBytes = pieceBuffer.prefix(Int(pieceLength)).map { UInt8(bitPattern: $0) }
                    } else if pieceLength < 0 {
                        let requiredBytes = Int(-pieceLength)
                        var expanded = [CChar](repeating: 0, count: requiredBytes)
                        let retryLength = expanded.withUnsafeMutableBufferPointer { buf in
                            llama_token_to_piece(vocab, sampledToken, buf.baseAddress, Int32(buf.count), 0, false)
                        }
                        if retryLength > 0 {
                            tokenBytes = expanded.prefix(Int(retryLength)).map { UInt8(bitPattern: $0) }
                        } else {
                            tokenBytes = []
                        }
                    } else {
                        tokenBytes = []
                    }

                    if !tokenBytes.isEmpty {
                        pendingUTF8.append(contentsOf: tokenBytes)
                        if let decoded = String(data: pendingUTF8, encoding: .utf8) {
                            pendingUTF8.removeAll(keepingCapacity: true)
                            if decoded.contains(PromptBuilder.imEndToken) || decoded.contains(PromptBuilder.eotToken) {
                                let cleanPrefix = decoded
                                    .replacingOccurrences(of: PromptBuilder.imEndToken, with: "")
                                    .replacingOccurrences(of: PromptBuilder.eotToken, with: "")
                                let visible = thinkFilter.append(cleanPrefix)
                                if !visible.isEmpty {
                                    continuation.yield(visible)
                                }
                                break
                            }
                            let visible = thinkFilter.append(decoded)
                            if !visible.isEmpty {
                                continuation.yield(visible)
                            }
                        } else if pendingUTF8.count >= 4 {
                            let fallbackDecoded = String(decoding: pendingUTF8, as: UTF8.self)
                            pendingUTF8.removeAll(keepingCapacity: true)
                            let visible = thinkFilter.append(fallbackDecoded)
                            if !visible.isEmpty {
                                continuation.yield(visible)
                            }
                        }
                    }

                    if Int(currentPosition) >= nCtx - 1 {
                        break
                    }

                    llama_batch_ext_clear(batch)
                    let idx = llama_batch_ext_add_token(batch, 0, sampledToken)
                    if idx < 0 { break }
                    var pos = currentPosition
                    _ = llama_batch_ext_set_pos(batch, idx, &pos)
                    _ = llama_batch_ext_set_output_logits(batch, idx, true)
                    currentPosition += 1

                    if llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch) != 0 {
                        break
                    }
                }

                if !cancelFlag.isCancelled {
                    if !pendingUTF8.isEmpty {
                        let tail = String(decoding: pendingUTF8, as: UTF8.self)
                        let visible = thinkFilter.append(tail)
                        if !visible.isEmpty {
                            continuation.yield(visible)
                        }
                    }
                    let remaining = thinkFilter.flush()
                    if !remaining.isEmpty {
                        continuation.yield(remaining)
                    }
                }
            }
        }
        #else
        return AsyncStream { continuation in
            continuation.onTermination = { _ in
                cancelFlag.cancel()
            }
            Task {
                guard !cancelFlag.isCancelled else {
                    continuation.finish()
                    return
                }
                let chunks = [
                    "Based on your latest physiological markers, ",
                    "your autonomic nervous system demonstrates ",
                    "nominal recovery stability. ",
                    "Continue standard hydration and training pacing."
                ]
                for chunk in chunks.prefix(effectiveMaxTokens) {
                    if cancelFlag.isCancelled { break }
                    continuation.yield(chunk)
                }
                continuation.finish()
            }
        }
        #endif
    }
}
