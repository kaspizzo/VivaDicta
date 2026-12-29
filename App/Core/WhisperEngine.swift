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

    func warmLocalModel() async throws {
        _ = try await pipeline(allowDownload: false)
    }

    private func pipeline(allowDownload: Bool = true) async throws -> WhisperKitBox {
        if let loadTask { return try await loadTask.value }
        let task = Task { try await load(allowDownload: allowDownload) }
        loadTask = task
        do {
            return try await task.value
        } catch {
            // Allow a later call to retry, unless one already has.
            if loadTask == task { loadTask = nil }
            throw error
        }
    }

    private func location(in root: URL) -> URL {
        root.appending(path: "models/argmaxinc/whisperkit-coreml/openai_whisper-\(modelName)")
    }

    private func load(allowDownload: Bool) async throws -> WhisperKitBox {
        let defaults = UserDefaults.standard
        defaults.set("locating", forKey: "modelStage")
        let root = modelStore.whisperModelDirectory
        let candidate = location(in: root)
        defaults.set(defaults.string(forKey: "modelPath") == candidate.path, forKey: "sameModelPath")
        defaults.set(candidate.path, forKey: "modelPath")
        let modelFolderURL: URL
        if ModelStore.complete(at: candidate) {
            Log.info("WhisperEngine:reusing cached model")
            modelFolderURL = candidate
        } else {
            guard allowDownload else {
                defaults.set("missing", forKey: "modelStage")
                throw CocoaError(.fileNoSuchFile)
            }
            Log.info("WhisperEngine:downloading model \(modelName)")
            defaults.set("download", forKey: "modelStage")
            let progressCallback = onDownloadProgress
            modelFolderURL = try await WhisperKit.download(
                variant: modelName,
                downloadBase: root,
                from: "argmaxinc/whisperkit-coreml"
            ) { progress in
                progressCallback?(progress.fractionCompleted)
            }
            Log.info("WhisperEngine:download complete at \(modelFolderURL.path)")
        }

        let started = Date()
        defaults.set("loading", forKey: "modelStage")
        onLoadStarted?()
        Log.info("WhisperEngine:loading WhisperKit pipeline")
        let config = WhisperKitConfig(
            model: modelName,
            modelFolder: modelFolderURL.path,
            // WhisperKit otherwise opens ~/Documents/huggingface on first use.
            tokenizerFolder: root,
            // The quantized turbo encoder can spend minutes specializing for ANE.
            // Keep the same CPU backend for launches, shortcuts and updates.
            computeOptions: ModelComputeOptions(
                melCompute: .cpuOnly, audioEncoderCompute: .cpuOnly, textDecoderCompute: .cpuOnly),
            verbose: false,
            logLevel: .none,
            load: true,
            download: false
        )
        do {
            let box = WhisperKitBox(try await WhisperKit(config))
            Log.info("WhisperEngine:model ready")
            defaults.set(Int(Date().timeIntervalSince(started) * 1000), forKey: "modelLoadMS")
            defaults.set("ready", forKey: "modelStage")
            onReady?()
            return box
        } catch {
            defaults.set("failed", forKey: "modelStage")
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
