import Foundation
import Synchronization
import WhisperKit

// WhisperKit is an open class without Sendable conformance.
// We wrap it in a Sendable box so we can pass it across Swift 6
// isolation boundaries. Access is serialized by the WhisperEngine actor.
private final class WhisperKitBox: @unchecked Sendable {
    let value: WhisperKit
    init(_ value: WhisperKit) { self.value = value }
}

actor WhisperEngine: Transcribing {
    let modelName: String
    private let modelStore: ModelStore
    /// The in-flight or finished model load. Shared so that a transcription
    /// requested during the launch warmup awaits that load instead of starting
    /// a second download of the same model.
    private var loadTask: Task<WhisperKitBox, Error>?

    /// Receives the progress fraction (0.0–1.0) while the model is downloading.
    /// Called on an unspecified actor — hop to MainActor before touching UI.
    var onDownloadProgress: (@Sendable (Double) -> Void)?
    /// Called when download finishes and load starts.
    var onLoadStarted: (@Sendable () -> Void)?
    /// Called when the model is fully ready.
    var onReady: (@Sendable () -> Void)?

    init(modelStore: ModelStore, modelName: String = "large-v3-v20240930_626MB") {
        self.modelStore = modelStore
        self.modelName = modelName
    }

    func setProgressHandlers(
        onDownloadProgress: (@Sendable (Double) -> Void)? = nil,
        onLoadStarted: (@Sendable () -> Void)? = nil,
        onReady: (@Sendable () -> Void)? = nil
    ) {
        self.onDownloadProgress = onDownloadProgress
        self.onLoadStarted = onLoadStarted
        self.onReady = onReady
    }

    func ensureLoaded() async throws {
        _ = try await pipeline()
    }

    private func pipeline() async throws -> WhisperKitBox {
        if let loadTask { return try await loadTask.value }
        let task = Task { try await load() }
        loadTask = task
        do {
            return try await task.value
        } catch {
            // Allow a later call to retry, unless one already has.
            if loadTask == task { loadTask = nil }
            throw error
        }
    }

    private func load() async throws -> WhisperKitBox {
        let modelFolderURL: URL
        let expectedFolderName = "openai_whisper-\(modelName)"
        let candidate = modelStore.whisperModelDirectory
            .appendingPathComponent("models/argmaxinc/whisperkit-coreml/\(expectedFolderName)")

        if ModelStore.complete(at: candidate) {
            Log.info("WhisperEngine:reusing cached model at \(candidate.path)")
            modelFolderURL = candidate
        } else {
            Log.info("WhisperEngine:downloading model \(modelName)")
            let progressCallback = onDownloadProgress
            modelFolderURL = try await WhisperKit.download(
                variant: modelName,
                downloadBase: modelStore.whisperModelDirectory,
                from: "argmaxinc/whisperkit-coreml"
            ) { progress in
                progressCallback?(progress.fractionCompleted)
            }
            Log.info("WhisperEngine:download complete at \(modelFolderURL.path)")
        }

        onLoadStarted?()
        Log.info("WhisperEngine:loading WhisperKit pipeline")
        let config = WhisperKitConfig(
            model: modelName,
            modelFolder: modelFolderURL.path,
            // WhisperKit otherwise opens ~/Documents/huggingface on first use.
            tokenizerFolder: modelStore.whisperModelDirectory,
            computeOptions: ModelComputeOptions(melCompute: .cpuOnly),
            verbose: false,
            logLevel: .none,
            load: true,
            download: false
        )
        do {
            let box = WhisperKitBox(try await WhisperKit(config))
            Log.info("WhisperEngine:model ready")
            onReady?()
            return box
        } catch {
            Log.info("WhisperEngine:model load failed: \(error)")
            throw error
        }
    }

    /// A provisional result from a short rolling window. Avoid expensive retries.
    func preview(samples: [Float], language: String?) async throws -> String {
        try Task.checkCancellation()
        let audio = SpeechGate.prepare(samples)
        guard !audio.isEmpty else { return "" }
        let box = try await pipeline()
        try Task.checkCancellation()
        let options = DecodingOptions(
            task: .transcribe, language: language, temperatureFallbackCount: 0,
            sampleLength: 96, detectLanguage: language == nil, skipSpecialTokens: true,
            withoutTimestamps: true, windowClipTime: 0.3, concurrentWorkerCount: 1
        )
        let cancelled = Mutex(false)
        let results = try await withTaskCancellationHandler {
            try await box.value.transcribe(
                audioArray: audio, decodeOptions: options,
                callback: { _ in
                    cancelled.withLock { $0 } ? false : nil
                })
        } onCancel: {
            cancelled.withLock { $0 = true }
        }
        try Task.checkCancellation()
        return results.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func transcribe(samples: [Float], language: String?) async throws -> String {
        let samples = SpeechGate.prepare(samples)
        guard !samples.isEmpty else { return "" }
        let box = try await pipeline()
        Log.info(
            "WhisperEngine:transcribing \(samples.count) samples (\(Double(samples.count)/16000.0)s), language=\(language ?? "auto")"
        )
        let options = DecodingOptions(
            task: .transcribe,
            language: language,
            temperatureFallbackCount: 1,
            detectLanguage: language == nil,
            skipSpecialTokens: true,
            withoutTimestamps: samples.count < 25 * 16_000,
            windowClipTime: samples.count <= 16_000 ? 0.3 : 1.0
        )
        let results = try await box.value.transcribe(audioArray: samples, decodeOptions: options)
        return results.map(\.text).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
