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
    private var activityID: String?
    private var cancelStart = false
    private var automaticStop: ContinuousClock.Instant?
    enum StopSource: String { case app, shortcut, island, automatic, interruption }
    enum ShortcutAction: String { case start, stop, cancelStartup, wait }

    static func shortcutAction(phase: Phase, sinceAutomaticStop: Duration?) -> ShortcutAction {
        switch phase {
        case .recording: .stop
        case .starting: .cancelStartup
        case .loading, .decoding: .wait
        case .idle: (sinceAutomaticStop ?? .seconds(2)) < .seconds(1) ? .wait : .start
        }
    }

    func receiveShortcut() -> ShortcutAction {
        let action = Self.shortcutAction(
            phase: phase, sinceAutomaticStop: automaticStop?.duration(to: .now))
        UserDefaults.standard.set(action.rawValue, forKey: "lastShortcutAction")
        if action == .cancelStartup { cancelStart = true }
        return action
    }
    private var recordingStart = Date.now
    private(set) var recordingMode: Mode = .correct
    private(set) var copied = false
    private var clock: Task<Void, Never>?
    private var draft: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var began = ContinuousClock.now
    private var deadline: Date?
    private var decodingTime: UIBackgroundTaskIdentifier = .invalid
    private var languageHint: String? { language.isEmpty ? nil : language }

    init() {
        // A Live Activity can survive termination of its owning process. Only end
        // activities already present at launch, never one created by a new shortcut.
        let abandoned = Activity<RecordingAttributes>.activities.map(\.id)
        if !abandoned.isEmpty {
            Task {
                for id in abandoned { await Self.send(id, state: nil, final: true) }
            }
        }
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
        copied = false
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

    func start(
        requested: Mode? = nil,
        bringForward: (@MainActor () async throws -> Bool)? = nil
    ) async {
        let shortcut = bringForward != nil
        guard phase == .idle else { return }
        guard installed else {
            status = "Bitte zuerst das Modell in WhisperLocal laden."
            return
        }
        if shortcut && AVAudioApplication.shared.recordPermission != .granted {
            status = "Bitte gib das Mikrofon zuerst in WhisperLocal frei."
            return
        }
        if !ready && !shortcut {
            await setup()
            guard ready, phase == .idle else { return }
        }
        phase = .starting
        cancelStart = false
        automaticStop = nil
        let permitted =
            AVAudioApplication.shared.recordPermission == .granted
            ? true : await AVAudioApplication.requestRecordPermission()
        guard permitted else {
            phase = .idle
            status = "Erlaube WhisperLocal den Mikrofonzugriff in den Einstellungen."
            return
        }

        guard !cancelStart else {
            phase = .idle
            status = "Start abgebrochen"
            return
        }
        recordingMode = requested ?? mode
        id = UUID()
        clear()
        seconds = 0
        status = "Mikrofon wird gestartet …"
        do {
            if ActivityAuthorizationInfo().areActivitiesEnabled {
                let state = RecordingAttributes.ContentState(.starting)
                activityID = try? Activity.request(
                    attributes: RecordingAttributes(
                        token: id.uuidString, mode: recordingMode.rawValue),
                    content: ActivityContent(
                        state: state, staleDate: .now.addingTimeInterval(RecordingAttributes.maximumDuration)),
                    pushType: nil
                ).id
            }
            if shortcut && activityID == nil {
                phase = .idle
                status = "Aktiviere Live-Aktivitäten oder starte in der App."
                return
            }
            UserDefaults.standard.removeObject(forKey: "lastStopSource")
            try await startMicrophone(bringForward: bringForward)
            if cancelStart {
                _ = recorder.stop()
                throw CancellationError()
            }
            recordingStart = .now
            began = .now
            phase = .recording
            status = "Ich höre zu …"
            publish(.recording)
            monitor()
            await updateActivity(.recording)
            // On a cold shortcut launch start capturing before Core ML loads the cached model.
            // WhisperEngine coalesces this request with any concurrent preview or final decode.
            if !ready {
                Task {
                    do {
                        try await engine.ensureLoaded()
                        ready = true
                    } catch {
                        // The final decode can retry. No audio leaves the device.
                    }
                }
            }
        } catch let failure as MicrophoneFailure {
            await endActivity()
            fail(failure.message)
        } catch {
            await endActivity()
            fail("Aufnahmestart abgebrochen. Du kannst direkt in WhisperLocal diktieren.")
        }
    }

    private func startMicrophone(bringForward: (@MainActor () async throws -> Bool)?) async throws {
        guard let bringForward else {
            try recorder.start(.foreground)
            return
        }
        // Keep only the most recent shortcut's audio profiles and numeric errors.
        var attempts: [String] = []
        defer { UserDefaults.standard.set(attempts, forKey: "lastShortcutStart") }
        try await MicrophoneStart.run(
            background: UIApplication.shared.applicationState != .active,
            start: { profile in
                guard !cancelStart else { throw CancellationError() }
                do {
                    try recorder.start(profile)
                    attempts.append("\(profile.rawValue) OK")
                } catch let failure as MicrophoneFailure {
                    attempts.append("\(profile.rawValue) \(failure.step.rawValue) \(failure.code)")
                    throw failure
                }
            },
            bringForward: {
                guard !cancelStart else { throw CancellationError() }
                return try await bringForward()
            })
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
                    await finish(source: .automatic)
                    return
                }
                try? await Task.sleep(for: .milliseconds(90))
            }
        }
        draft = Task {
            var lastPreview = ""
            while !Task.isCancelled, phase == .recording, currentID == id {
                try? await Task.sleep(for: .milliseconds(1100))
                guard !Task.isCancelled else { return }
                if recorder.snapshot.activity.hasSpeech,
                    let sample = try? await engine.preview(samples: recorder.preview(), language: languageHint),
                    !sample.isEmpty, !Task.isCancelled
                {
                    text = HallucinationFilter.strip(sample)
                }
                guard !Task.isCancelled, phase == .recording, currentID == id else { return }
                publish(.recording)
                let preview = UIApplication.shared.isProtectedDataAvailable ? text : ""
                if lastPreview != preview {
                    lastPreview = preview
                    await updateActivity(.recording, preview: preview)
                }
            }
        }
    }

    func finish(cancel: Bool = false, source: StopSource = .app) async {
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
        UserDefaults.standard.set(cancel ? "discard" : source.rawValue, forKey: "lastStopSource")
        level = 0
        text = ""
        if cancel {
            clear()
        } else {
            status = "Transkribiere …"
            publish(.decoding)
        }
        defer {
            if source == .automatic || source == .interruption { automaticStop = .now }
            releaseBackgroundTime()
        }
        if cancel {
            await endActivity()
            await pending?.value
            phase = .idle
            return
        }
        do {
            // Stop the system timer before waiting for a slow or non-cooperative
            // Whisper preview. Still serialize final inference with the preview.
            await Self.announceStop(before: pending) { await updateActivity(.transcribing) }
            let result = try await engine.transcribe(samples: samples, language: languageHint)
            raw = HallucinationFilter.strip(result)
            guard !raw.isEmpty else {
                await endActivity(.failed)
                fail("Keine Sprache erkannt.")
                return
            }
            text = raw
            status = "Diktat bereit"
            let mode = recordingMode
            if mode != .raw {
                if SystemLanguageModel.default.availability == .available {
                    status = mode == .summary ? "Fasse zusammen …" : "Korrigiere …"
                    await updateActivity(mode == .summary ? .summarizing : .correcting)
                    let processor = LLMPostProcessor(timeoutSeconds: 12, summarize: mode == .summary)
                    text = (try? await processor.clean(text: raw)) ?? raw
                    status = text == raw ? "Original beibehalten" : mode.rawValue + " bereit"
                } else {
                    status = "Apple Intelligence nicht verfügbar · Original"
                }
            }
            publish(.result)
            copied = DictationClipboard.copy(text)
            status += copied ? " · kopiert" : " · in der App kopieren"
            await endActivity(copied ? .copied : .ready)
            phase = .idle
            expireSoon()
        } catch {
            await endActivity(.failed)
            fail("Transkription fehlgeschlagen. Bitte in der App erneut versuchen.")
        }
    }

    static func announceStop(before preview: Task<Void, Never>?, notify: () async -> Void) async {
        await notify()
        await preview?.value
    }

    func useOriginal() {
        guard phase == .idle, !raw.isEmpty else { return }
        text = raw
        copied = DictationClipboard.copy(text)
        status = copied ? "Original · kopiert" : "Original · in der App kopieren"
        publish(.result)
        expireSoon()
    }

    func copyResult() {
        guard phase == .idle, let deadline, deadline > .now else { return }
        copied = DictationClipboard.copy(text)
        status = copied ? "Kopiert · 60 Sekunden" : "Kopieren fehlgeschlagen"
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

    private func updateActivity(_ stage: RecordingAttributes.Stage, preview: String = "") async {
        guard let activityID else { return }
        await Self.send(
            activityID, state: .init(stage, preview: preview, start: recordingStart), final: false,
            timestamp: .now)
    }

    private func endActivity(_ stage: RecordingAttributes.Stage? = nil) async {
        guard let activityID else { return }
        self.activityID = nil
        await Self.send(activityID, state: stage.map { .init($0) }, final: true)
    }

    private nonisolated static func send(
        _ id: String, state: RecordingAttributes.ContentState?, final: Bool, timestamp: Date = .now
    ) async {
        guard let current = Activity<RecordingAttributes>.activities.first(where: { $0.id == id })
        else { return }
        let expiry =
            state?.stage == .recording
            ? (state?.start ?? timestamp).addingTimeInterval(RecordingAttributes.maximumDuration)
            : Date.now.addingTimeInterval(final ? 5 : 320)
        let content = state.map { ActivityContent(state: $0, staleDate: expiry) }
        if final {
            // Ending immediately removes the Dynamic Island before the confirmation is visible.
            if let content {
                await current.update(content)
                try? await Task.sleep(for: .milliseconds(1500))
            }
            await current.end(content, dismissalPolicy: state == nil ? .immediate : .after(expiry))
        } else if let content {
            await current.update(content, timestamp: timestamp)
        }
    }
}

@MainActor
enum DictationClipboard {
    static func copy(_ text: String, to board: UIPasteboard = .general) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        let previous = board.changeCount
        board.setItems(
            [["public.utf8-plain-text": text]],
            options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(60)])
        // Background writes can be refused. Never read the user's clipboard contents.
        return board.changeCount != previous
    }
}
