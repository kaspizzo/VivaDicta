@preconcurrency import AVFoundation
import Synchronization
import os

/// One engine and buffer per take. The render callback never touches UI state.
@MainActor
final class AudioRecorder {
    nonisolated static let maxSamples = 16_000 * RecordingActivity.limitSeconds
    private var engine: AVAudioEngine?
    private var buffer = CaptureBuffer()

    func start() throws {
        do {
            try RecordingAudioSession.activate()
            let audio = AVAudioEngine()
            let capture = CaptureBuffer()
            try capture.connect(audio.inputNode)
            buffer = capture
            engine = audio
            audio.prepare()
            try audio.start()
        } catch {
            _ = stop()
            throw error
        }
    }

    var snapshot: CaptureBuffer.Status { buffer.status }
    var running: Bool { engine?.isRunning == true }
    func preview() -> [Float] { buffer.suffix(160_000) }

    func stop() -> [Float] {
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        engine = nil
        RecordingAudioSession.deactivate()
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
