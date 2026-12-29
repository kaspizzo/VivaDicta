@preconcurrency import AVFoundation
import Synchronization
import os

/// One engine and buffer per take. The render callback never touches UI state.
@MainActor
final class AudioRecorder {
    nonisolated static let maxSamples = 16_000 * RecordingActivity.limitSeconds
    private var engine: AVAudioEngine?
    private var buffer = CaptureBuffer()

    func startEngine() throws {
        var step = MicrophoneFailure.Step.input
        do {
            let audio = AVAudioEngine()
            let capture = CaptureBuffer()
            try capture.connect(audio.inputNode)
            buffer = capture
            engine = audio
            step = .engine
            audio.prepare()
            try audio.start()
        } catch {
            // A failed engine must not tear down the session needed for the retry.
            resetEngine()
            _ = buffer.take()
            throw MicrophoneFailure(step: step, code: (error as NSError).code)
        }
    }

    var snapshot: CaptureBuffer.Status { buffer.status }
    var running: Bool { engine?.isRunning == true }
    func preview() -> [Float] { buffer.suffix(160_000) }

    private func resetEngine() {
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
    }

    func stop() -> [Float] {
        resetEngine()
        RecordingAudioSession.system.deactivate()
        return buffer.take()
    }
}

final class CaptureBuffer: Sendable {
    struct Status {
        var activity = RecordingActivity()
        var level: Float = 0
        var count = 0
        var failed = false
    }
    private struct Storage {
        var samples = [Float]()
        var status = Status()
    }
    private let storage = Mutex(Storage())
    var status: Status { storage.withLock { $0.status } }
    func suffix(_ count: Int) -> [Float] { storage.withLock { Array($0.samples.suffix(count)) } }
    func take() -> [Float] {
        storage.withLock { state in
            defer { state = Storage() }
            return state.samples
        }
    }

    enum CaptureError: Error { case noInput }

    func connect(_ input: AVAudioInputNode) throws {
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0,
            let mono = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
            let converter = AVAudioConverter(from: format, to: mono)
        else { throw CaptureError.noInput }
        input.installTap(onBus: 0, bufferSize: 2048, format: format) { [self] source, _ in
            let length = ceil(Double(source.frameLength) * 16_000 / format.sampleRate)
            guard let output = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: AVAudioFrameCount(length) + 32)
            else { return }
            let supplied = OSAllocatedUnfairLock(initialState: false)
            let result = converter.convert(to: output, error: nil) { _, flag in
                let used = supplied.withLock { value in
                    defer { value = true }
                    return value
                }
                flag.pointee = used ? .noDataNow : .haveData
                return used ? nil : source
            }
            guard result != .error, let samples = output.floatChannelData?[0] else {
                storage.withLock { $0.status.failed = true }
                return
            }
            append(UnsafeBufferPointer(start: samples, count: Int(output.frameLength)))
        }
    }

    func append(_ samples: UnsafeBufferPointer<Float>) {
        guard !samples.isEmpty else { return }
        let rms = sqrt(samples.reduce(Float.zero) { $0 + $1 * $1 } / Float(samples.count))
        storage.withLock { state in
            state.samples.append(contentsOf: samples.prefix(AudioRecorder.maxSamples - state.samples.count))
            state.status.count = state.samples.count
            state.status.level = rms
            state.status.activity.observe(level: rms, at: Double(state.samples.count) / 16_000)
        }
    }
}

struct MicrophoneFailure: Error {
    enum Step: String {
        case session = "Audiositzung"
        case input = "Audioeingang"
        case engine = "Aufnahmestart"
    }
    let step: Step
    let code: Int

    var message: String {
        let detail = "(\(step.rawValue) \(code))"
        switch code {
        case AVAudioSession.ErrorCode.insufficientPriority.rawValue:
            return "Mikrofon belegt. Beende gegebenenfalls den Anruf oder die andere Aufnahme. \(detail)"
        case AVAudioSession.ErrorCode.cannotStartPlaying.rawValue,
            AVAudioSession.ErrorCode.cannotInterruptOthers.rawValue,
            AVAudioSession.ErrorCode.cannotStartRecording.rawValue:
            return "iOS hat den Aufnahmestart blockiert. Starte das Diktat direkt in WhisperLocal. \(detail)"
        default:
            return "Aufnahme fehlgeschlagen. Prüfe den Mikrofoneingang und versuche es erneut. \(detail)"
        }
    }
}

@MainActor
enum MicrophoneStart {
    /// Transfer the session to the recorder only after the engine starts.
    /// iOS can reject a second activation even when the first one worked.
    static func run(
        background: Bool,
        session: RecordingAudioSession,
        start: (RecordingAudioSession.Profile) throws -> Void,
        report: (String) -> Void = { _ in },
        bringForward: () async throws -> Bool
    ) async throws {
        var active = false
        func release() {
            if active {
                session.deactivate()
                active = false
            }
        }
        defer { release() }

        func attempt(_ profile: RecordingAudioSession.Profile) throws {
            try Task.checkCancellation()
            let label = active ? "retryEngine" : profile.rawValue
            do {
                if !active {
                    do {
                        try session.activate(profile)
                        active = true
                    } catch {
                        throw MicrophoneFailure(step: .session, code: (error as NSError).code)
                    }
                }
                try start(profile)
                active = false  // AudioRecorder.stop now owns deactivation.
                report("\(label) OK")
            } catch let failure as MicrophoneFailure {
                report("\(label) \(failure.step.rawValue) \(failure.code)")
                throw failure
            }
        }

        guard background else { return try attempt(.foreground) }
        do {
            try attempt(.background)
            return
        } catch is MicrophoneFailure {
            // Give the route time to settle. If activation failed, the retry uses
            // simpler Bluetooth options. Otherwise only rebuild the input engine.
            try await Task.sleep(for: .milliseconds(350))
        }

        do {
            try attempt(.retry)
        } catch let failure as MicrophoneFailure {
            release()
            try Task.checkCancellation()
            guard try await bringForward() else { throw failure }
            try attempt(.foreground)
        }
    }
}
