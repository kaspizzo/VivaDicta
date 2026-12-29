import AVFoundation
import ActivityKit
import FoundationModels
import Observation
import UIKit

enum Mode: String, CaseIterable {
    case raw = "Wörtlich"
    case correct = "Korrektur"
    case summary = "Kurzfassung"
}

@MainActor @Observable
final class Dictation {
    static let shared = Dictation()
    enum Phase { case idle, loading, starting, recording, decoding }
    private(set) var phase: Phase = .idle
    private(set) var id = UUID()
    private(set) var text = ""
    private(set) var raw = ""
    private(set) var status = "Bereit"
    private(set) var level: Float = 0
    private(set) var seconds = 0
    private(set) var progress: Double?
    private(set) var sharedResult = true
    var mode: Mode = Mode(rawValue: UserDefaults.standard.string(forKey: "mode") ?? "") ?? .correct {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "mode") }
    }
    var language = UserDefaults.standard.string(forKey: "language") ?? "de" {
        didSet { UserDefaults.standard.set(language, forKey: "language") }
    }
    var installed = UserDefaults.standard.bool(forKey: "prepared")
    private var ready = false
    private let recorder = AudioRecorder()
    private let engine = WhisperEngine(modelStore: ModelStore())
    private let group = AppGroupCoordinator()
    private var activity: Activity<RecordingAttributes>?
    private var clock: Task<Void, Never>?
    private var draft: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var began = ContinuousClock.now
    private var deadline: Date?
    private var decodingTime: UIBackgroundTaskIdentifier = .invalid
    private var languageHint: String? { language.isEmpty ? nil : language }

    init() {
        // Remove an abandoned result after an earlier suspension or crash.
        if group.read() == nil { group.clear() }
    }

    func clear() {
        expiry?.cancel()
        deadline = nil
        group.clear()
        text = ""
        raw = ""
        status = "Bereit"
        sharedResult = true
    }

    func resume() {
        if let deadline, deadline <= Date.now { clear() }
        if phase == .idle, group.read() == nil { group.clear() }
    }

    func setup() async {
        guard phase == .idle else { return }
        phase = .loading
        progress = nil
        defer {
            phase = .idle
            progress = nil
        }
        status = "Whisper wird vorbereitet …"
        await engine.setProgressHandlers(
            onDownloadProgress: { [weak self] fraction in
                Task { @MainActor in
                    guard let self, self.phase == .loading else { return }
                    self.status = "Whisper wird heruntergeladen …"
                    self.progress = fraction
                }
            },
            onLoadStarted: { [weak self] in
                Task { @MainActor in
                    guard let self, self.phase == .loading else { return }
                    self.status = "Whisper wird vorbereitet …"
                    self.progress = nil
                }
            })
        do {
            try await engine.ensureLoaded()
            ready = true
            installed = true
            UserDefaults.standard.set(true, forKey: "prepared")
            status = "Bereit"
        } catch {
            status = "Modell nicht geladen. Prüfe Speicher und Verbindung und versuche es erneut."
            installed = false
            UserDefaults.standard.set(false, forKey: "prepared")
        }
    }

    func start(shortcut: Bool = false) async {
        guard phase == .idle else { return }
        guard installed else {
            status = "Bitte zuerst das Modell in WhisperLocal laden."
            return
        }
        if shortcut && AVAudioApplication.shared.recordPermission != .granted {
            status = "Bitte gib das Mikrofon zuerst in WhisperLocal frei."
            return
        }
        if !ready {
            await setup()
            guard ready, phase == .idle else { return }
        }
        phase = .starting
        let permitted = await AVAudioApplication.requestRecordPermission()
        guard permitted else {
            phase = .idle
            status = "Erlaube WhisperLocal den Mikrofonzugriff in den Einstellungen."
            return
        }

        id = UUID()
        clear()
        seconds = 0
        do {
            if ActivityAuthorizationInfo().areActivitiesEnabled {
                let state = RecordingAttributes.ContentState(start: .now)
                activity = try? Activity.request(
                    attributes: RecordingAttributes(token: id.uuidString),
                    content: ActivityContent(state: state, staleDate: .now.addingTimeInterval(300)),
                    pushType: nil
                )
            }
            if shortcut && activity == nil {
                phase = .idle
                status = "Aktiviere Live-Aktivitäten oder starte in der App."
                return
            }
            try recorder.start()
            began = .now
            phase = .recording
            status = "Ich höre zu …"
            publish(.recording)
            monitor()
        } catch {
            endActivity()
            fail("Mikrofon nicht verfügbar. Starte die Aufnahme in WhisperLocal erneut.")
        }
    }

    private func monitor() {
        let currentID = id
        clock = Task {
            var lastSample = 0
            var lastAdvance = ContinuousClock.now
            while !Task.isCancelled, phase == .recording, currentID == id {
                let now = ContinuousClock.now
                let snapshot = recorder.snapshot
                let elapsed = Double(snapshot.count) / 16_000
                level = snapshot.level
                seconds = Int(elapsed)
                if snapshot.count != lastSample {
                    lastSample = snapshot.count
                    lastAdvance = now
                }
                let limit = Double(RecordingActivity.limitSeconds)
                let remaining = snapshot.activity.remaining(at: elapsed, lead: 20, pause: 6, limit: limit)
                if remaining <= 0 || began.duration(to: now) >= .seconds(limit)
                    || snapshot.failed || !recorder.running || lastAdvance.duration(to: now) > .seconds(3)
                {
                    await finish()
                    return
                }
                try? await Task.sleep(for: .milliseconds(90))
            }
        }
        draft = Task {
            while !Task.isCancelled, phase == .recording, currentID == id {
                try? await Task.sleep(for: .milliseconds(1100))
                guard !Task.isCancelled else { return }
                if recorder.snapshot.activity.hasSpeech,
                    let sample = try? await engine.preview(samples: recorder.preview(), language: languageHint),
                    !sample.isEmpty, !Task.isCancelled
                {
                    text = HallucinationFilter.strip(sample)
                }
                if !Task.isCancelled { publish(.recording) }
            }
        }
    }

    func finish(cancel: Bool = false) async {
        guard phase == .recording else { return }
        phase = .decoding
        // The timer may itself be the caller. Never cancel the final decode with it.
        clock = nil
        let pending = draft
        pending?.cancel()
        draft = nil
        if !cancel {
            decodingTime = UIApplication.shared.beginBackgroundTask(withName: "Diktat abschließen") {
                Task { @MainActor in self.releaseBackgroundTime() }
            }
        }
        let samples = recorder.stop()
        endActivity()
        level = 0
        text = ""
        if cancel {
            clear()
        } else {
            status = "Transkribiere …"
            publish(.decoding)
        }
        await pending?.value
        defer { releaseBackgroundTime() }
        if cancel {
            phase = .idle
            return
        }
        do {
            let result = try await engine.transcribe(samples: samples, language: languageHint)
            raw = HallucinationFilter.strip(result)
            guard !raw.isEmpty else {
                fail("Keine Sprache erkannt.")
                return
            }
            text = raw
            status = "Diktat bereit"
            if mode != .raw {
                if SystemLanguageModel.default.availability == .available {
                    status = mode == .summary ? "Fasse zusammen …" : "Korrigiere …"
                    let processor = LLMPostProcessor(timeoutSeconds: 12, summarize: mode == .summary)
                    text = (try? await processor.clean(text: raw)) ?? raw
                    status = text == raw ? "Original beibehalten" : mode.rawValue + " bereit"
                } else {
                    status = "Apple Intelligence nicht verfügbar · Original"
                }
            }
            phase = .idle
            publish(.result)
            expireSoon()
        } catch {
            fail("Transkription fehlgeschlagen. Bitte in der App erneut versuchen.")
        }
    }

    func useOriginal() {
        guard phase == .idle, !raw.isEmpty else { return }
        text = raw
        status = "Original"
        publish(.result)
        expireSoon()
    }

    private func fail(_ message: String) {
        phase = .idle
        text = ""
        raw = ""
        status = message
        publish(.failed)
        expireSoon()
    }

    private func publish(_ state: Handoff.Phase) {
        let value = Handoff(
            id: id, phase: state, text: state == .failed ? status : text,
            expires: .now.addingTimeInterval(60))
        do {
            try group.publish(value)
            sharedResult = true
        } catch { sharedResult = false }
    }

    private func expireSoon() {
        deadline = .now.addingTimeInterval(60)
        expiry?.cancel()
        expiry = Task {
            try? await Task.sleep(for: .seconds(60))
            if !Task.isCancelled { clear() }
        }
    }

    private func releaseBackgroundTime() {
        guard decodingTime != .invalid else { return }
        UIApplication.shared.endBackgroundTask(decodingTime)
        decodingTime = .invalid
    }

    private func endActivity() {
        if let activity {
            let target = activity.id
            Task.detached {
                let current = Activity<RecordingAttributes>.activities.first { $0.id == target }
                await current?.end(nil, dismissalPolicy: .immediate)
            }
            self.activity = nil
        }
    }
}
