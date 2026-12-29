@preconcurrency import AVFoundation
import AudioToolbox
import Synchronization
import os

/// Each attempt owns its capture buffer. Render callbacks never touch UI state.
@MainActor
final class AudioRecorder {
    nonisolated static let maxSamples = 16_000 * RecordingActivity.limitSeconds
    private var engine: AVAudioEngine?
    private var inputQueue: AudioQueueRef?
    private var buffer = CaptureBuffer()

    func start(_ profile: RecordingAudioSession.Profile) throws {
        if profile == .retry {
            let capture = CaptureBuffer()
            inputQueue = try QueueMicrophone.start(capture)
            buffer = capture
            return
        }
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
    var running: Bool { inputQueue != nil || engine?.isRunning == true }
    func chunk(from offset: Int) -> [Float] { buffer.chunk(from: offset) }
    func preview() -> [Float] { buffer.suffix(160_000) }

    private func resetEngine() {
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
    }

    func stop() -> [Float] {
        if let queue = inputQueue {
            inputQueue = nil
            AudioQueueStop(queue, true)
            AudioQueueDispose(queue, true)
        }
        resetEngine()
        RecordingAudioSession.system.deactivate()
        return buffer.take()
    }
}

/// A recording-only input queue for the second attempt. No output graph or file.
private enum QueueMicrophone {
    static func start(_ capture: CaptureBuffer) throws -> AudioQueueRef {
        var format = AudioStreamBasicDescription(
            mSampleRate: 16_000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4,
            mChannelsPerFrame: 1, mBitsPerChannel: 32, mReserved: 0)
        var ref: AudioQueueRef?
        let delivery = DispatchQueue(label: "WhisperLocal.Microphone", qos: .userInitiated)
        let result = AudioQueueNewInputWithDispatchQueue(&ref, &format, 0, delivery) { queue, block, _, _, _ in
            let count = Int(block.pointee.mAudioDataByteSize) / MemoryLayout<Float>.size
            if count > 0 {
                let samples = block.pointee.mAudioData.assumingMemoryBound(to: Float.self)
                capture.append(UnsafeBufferPointer(start: samples, count: count))
            }
            if AudioQueueEnqueueBuffer(queue, block, 0, nil) != noErr {
                capture.markFailed()
            }
        }
        guard result == noErr, let queue = ref else {
            throw MicrophoneFailure(step: .queue, code: Int(result))
        }
        do {
            for _ in 0..<3 {
                var block: AudioQueueBufferRef?
                let allocation = AudioQueueAllocateBuffer(queue, 6_400, &block)
                guard allocation == noErr, let block else {
                    throw MicrophoneFailure(step: .queue, code: Int(allocation))
                }
                try check(AudioQueueEnqueueBuffer(queue, block, 0, nil))
            }
            try check(AudioQueueStart(queue, nil))
            return queue
        } catch {
            AudioQueueDispose(queue, true)
            throw error
        }
    }

    private static func check(_ code: OSStatus) throws {
        guard code == noErr else { throw MicrophoneFailure(step: .queue, code: Int(code)) }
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
    func markFailed() { storage.withLock { $0.status.failed = true } }
    func chunk(from offset: Int) -> [Float] {
        storage.withLock { state in
            guard offset >= 0, offset < state.samples.count else { return [] }
            return Array(state.samples[offset..<min(offset + 8_000, state.samples.count)])
        }
    }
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
    enum Step: String, Codable {
        case configuration = "Audioprofil"
        case session = "Audiositzung"
        case input = "Audioeingang"
        case engine = "Aufnahmestart"
        case queue = "Direktaufnahme"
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
        report: (DictationDiagnostics.Attempt) -> Void = { _ in },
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
            let route: DictationDiagnostics.Attempt.Route =
                switch profile {
                case .foreground: .foreground
                case .background: .background
                case .retry: active ? .queueReuse : .queue
                }
            do {
                if !active {
                    do {
                        try session.activate(profile)
                        active = true
                    } catch let failure as MicrophoneFailure {
                        throw failure
                    } catch {
                        throw MicrophoneFailure(step: .session, code: (error as NSError).code)
                    }
                }
                try start(profile)
                active = false  // AudioRecorder.stop now owns deactivation.
                report(.init(route: route))
            } catch let failure as MicrophoneFailure {
                report(.init(route: route, step: failure.step, code: failure.code))
                throw failure
            }
        }

        guard background else { return try attempt(.foreground) }
        // Activity.request returns before iOS has presented the recording indicator.
        try await Task.sleep(for: .milliseconds(300))
        do {
            try attempt(.background)
            return
        } catch is MicrophoneFailure {
            // A failed engine does not invalidate a successfully activated route.
            // Only choose a new mixable profile if activation itself failed.
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(450))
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
