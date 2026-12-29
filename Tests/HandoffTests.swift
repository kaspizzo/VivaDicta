import AVFoundation
import AppIntents
import UIKit
import UniformTypeIdentifiers
import XCTest

@testable import WhisperLocal

final class HandoffTests: XCTestCase {
    @MainActor private var inertSession: RecordingAudioSession {
        RecordingAudioSession(activate: { _ in }, deactivate: {})
    }

    func testModelStoreKeepsWeightsAndTokenizerAcrossContainerChanges() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let old = root.appending(path: "old/whisper")
        let updated = root.appending(path: "updated/whisper")
        let shared = root.appending(path: "group/Models/whisper")
        let files = ["models/encoder.mlmodelc/model.mil", "models/openai/tokenizer.json"]
        for file in files {
            let item = old.appending(path: file)
            try fm.createDirectory(at: item.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(file.utf8).write(to: item)
        }
        let initial = ModelStore.resolve(legacy: old, shared: shared)
        XCTAssertEqual(initial.path, shared.path)
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        let identifier = try fm.attributesOfItem(atPath: initial.path)[.systemFileNumber] as? NSNumber
        let second = ModelStore.resolve(legacy: updated, shared: shared)
        XCTAssertEqual(initial.path, second.path)
        XCTAssertNotNil(identifier)
        XCTAssertEqual(try fm.attributesOfItem(atPath: second.path)[.systemFileNumber] as? NSNumber, identifier)
        for file in files {
            XCTAssertEqual(try Data(contentsOf: second.appending(path: file)), Data(file.utf8))
        }
        XCTAssertFalse(fm.fileExists(atPath: updated.path))
    }

    func testModelStoreFallsBackWithoutReplacingLegacyFiles() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let old = root.appending(path: "legacy")
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        let file = old.appending(path: "model")
        try Data([1]).write(to: file)
        XCTAssertEqual(ModelStore.resolve(legacy: old, shared: nil).path, old.path)
        XCTAssertEqual(
            ModelStore.resolve(legacy: old, shared: file.appending(path: "sub/folder")).path, old.path)
        XCTAssertEqual(try Data(contentsOf: file), Data([1]))
    }

    @MainActor
    func testKeyboardRequiresFreshSingleUseCommand() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let writer = AppGroupCoordinator(directory: root)
        let reader = AppGroupCoordinator(directory: root)
        XCTAssertNil(reader.keyboardURL(for: .start))
        try writer.prepareKeyboard()
        let now = Date()
        let start = try XCTUnwrap(reader.keyboardURL(for: .start, now: now))
        let id = UUID()
        let changed = try XCTUnwrap(
            URL(string: start.absoluteString.replacingOccurrences(of: "/start/", with: "/\(id)/")))
        XCTAssertNil(writer.consume(changed, now: now))
        XCTAssertNil(writer.consume(start, now: now.addingTimeInterval(11)))
        XCTAssertNil(writer.consume(start, now: now.addingTimeInterval(-2)))
        XCTAssertEqual(writer.consume(start, now: now), .start)
        XCTAssertNil(writer.consume(start, now: now))
        let stop = try XCTUnwrap(reader.keyboardURL(for: .stop(id), now: now))
        XCTAssertEqual(writer.consume(stop, now: now), .stop(id))
        XCTAssertNil(writer.consume(stop, now: now))
    }

    func testBothGesturesAndLegacyActionSupportForegroundRecovery() {
        for modes in [
            CorrectDictation.supportedModes, SummarizeDictation.supportedModes,
            ToggleDictation.supportedModes,
        ] {
            XCTAssertTrue(modes.contains(.background))
            XCTAssertTrue(modes.contains(.foreground(.dynamic)))
        }
    }

    @MainActor
    func testBackgroundSuccessKeepsCurrentApp() async throws {
        var attempts: [RecordingAudioSession.Profile] = []
        try await MicrophoneStart.run(background: true, session: inertSession, start: { attempts.append($0) }) {
            XCTFail("Unexpected app switch")
            return false
        }
        XCTAssertEqual(attempts, [.background])
    }

    @MainActor
    func testRetryAfterAudioSessionFailureStaysInCurrentApp() async throws {
        var attempts: [RecordingAudioSession.Profile] = []
        let session = RecordingAudioSession(
            activate: { profile in
                attempts.append(profile)
                // Reproduce the device's rejection of playback, independent of the attempt number.
                if profile.category == .playAndRecord {
                    throw NSError(
                        domain: NSOSStatusErrorDomain,
                        code: AVAudioSession.ErrorCode.cannotStartPlaying.rawValue)
                }
                XCTAssertEqual(profile.category, .record)
                XCTAssertEqual(profile.mode, .measurement)
                XCTAssertFalse(profile.options.contains(.mixWithOthers))
                XCTAssertTrue(profile.options.contains(.allowBluetoothHFP))
                XCTAssertFalse(profile.options.contains(.bluetoothHighQualityRecording))
            }, deactivate: { XCTFail("No active session to release before a successful retry") })
        try await MicrophoneStart.run(
            background: true, session: session,
            start: { profile in
                XCTAssertEqual(profile, .retry)
            }
        ) {
            XCTFail("No app switch when the second background attempt works")
            return false
        }
        XCTAssertEqual(attempts, [.background, .retry])
    }

    @MainActor
    func testDeniedBackgroundActivationsNeverRecordWithoutForegroundConsent() async throws {
        var attempts: [RecordingAudioSession.Profile] = []
        var prompts = 0
        let session = RecordingAudioSession(
            activate: { profile in
                attempts.append(profile)
                throw NSError(domain: NSOSStatusErrorDomain, code: 561_015_905)
            }, deactivate: { XCTFail("No session was activated") })
        do {
            try await MicrophoneStart.run(
                background: true, session: session,
                start: { _ in
                    XCTFail("No microphone start without a session")
                }
            ) {
                prompts += 1
                return false
            }
            XCTFail("Expected iOS rejection")
        } catch let failure as MicrophoneFailure {
            XCTAssertEqual(failure.step, .session)
            XCTAssertEqual(failure.code, AVAudioSession.ErrorCode.cannotStartPlaying.rawValue)
        }
        XCTAssertEqual(attempts.map(\.category), [.playAndRecord, .record])
        XCTAssertEqual(prompts, 1)
    }

    @MainActor
    func testEngineFailureReusesSessionWhenReactivationWouldBeDenied() async throws {
        var activations = 0
        var reconfigurations = 0
        var diagnostics: [String] = []
        let session = RecordingAudioSession(
            activate: { _ in
                activations += 1
                if activations > 1 { throw NSError(domain: NSOSStatusErrorDomain, code: 561_015_905) }
            }, deactivate: { XCTFail("Do not drop the active session between engine attempts") },
            preferInputOnly: { reconfigurations += 1 })
        try await MicrophoneStart.run(
            background: true, session: session,
            start: { profile in
                if profile == .background { throw MicrophoneFailure(step: .engine, code: 2_003_329_396) }
            }, report: { diagnostics.append($0) }
        ) {
            XCTFail("No foreground switch expected")
            return false
        }
        XCTAssertEqual(activations, 1)
        XCTAssertEqual(reconfigurations, 1)
        XCTAssertEqual(diagnostics, ["background Aufnahmestart 2003329396", "inputOnly OK", "queueReuse OK"])
    }

    @MainActor
    func testReleaseBeforeOpeningAppAndAfterFinalFailure() async throws {
        var events: [String] = []
        let session = RecordingAudioSession(
            activate: { events.append($0.rawValue) }, deactivate: { events.append("release") })
        do {
            try await MicrophoneStart.run(
                background: true, session: session,
                start: { _ in
                    throw MicrophoneFailure(step: .input, code: 1)
                }
            ) {
                events.append("switch")
                return true
            }
            XCTFail("Expected failure")
        } catch is MicrophoneFailure {
            XCTAssertEqual(events, ["background", "release", "switch", "foreground", "release"])
        }
    }

    @MainActor
    func testCancellationDuringRetryDelayDoesNotOpenAppOrStartAgain() async throws {
        var attempts = 0
        var released = 0
        let session = RecordingAudioSession(activate: { _ in }, deactivate: { released += 1 })
        let task = Task { @MainActor in
            try await MicrophoneStart.run(
                background: true, session: session,
                start: { _ in
                    attempts += 1
                    withUnsafeCurrentTask { $0?.cancel() }
                    throw MicrophoneFailure(step: .session, code: 1)
                }
            ) {
                XCTFail("Unexpected app switch")
                return true
            }
        }
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            XCTAssertEqual(attempts, 1)
            XCTAssertEqual(released, 1)
        }
    }

    @MainActor
    func testBackgroundRejectionRetriesOnceAfterActivation() async throws {
        var events: [String] = []
        try await MicrophoneStart.run(
            background: true, session: inertSession,
            start: { profile in
                events.append(profile.rawValue)
                if profile != .foreground { throw MicrophoneFailure(step: .session, code: 561_145_187) }
            }
        ) {
            events.append("activate")
            return true
        }
        XCTAssertEqual(events, ["background", "retry", "activate", "foreground"])
    }

    @MainActor
    func testUnavailableTransitionAndForegroundFailuresNeverLoop() async throws {
        for (background, permitted) in [(true, false), (true, true), (false, true)] {
            var attempts = 0
            var transitions = 0
            do {
                try await MicrophoneStart.run(
                    background: background, session: inertSession,
                    start: { _ in
                        attempts += 1
                        throw MicrophoneFailure(step: .engine, code: 1000 + attempts)
                    }
                ) {
                    transitions += 1
                    return permitted
                }
                XCTFail("Expected failure")
            } catch let failure as MicrophoneFailure {
                XCTAssertEqual(attempts, background ? (permitted ? 3 : 2) : 1)
                XCTAssertEqual(transitions, background ? 1 : 0)
                XCTAssertEqual(failure.code, 1000 + attempts)
                XCTAssertTrue(failure.message.contains("Aufnahmestart"))
            }
        }
    }

    @MainActor
    func testCancelledTransitionDoesNotStartMicrophone() async throws {
        var attempts = 0
        do {
            try await MicrophoneStart.run(
                background: true, session: inertSession,
                start: { _ in
                    attempts += 1
                    throw MicrophoneFailure(step: .input, code: 0)
                }
            ) { throw CancellationError() }
            XCTFail("Expected cancellation")
        } catch is CancellationError {
            XCTAssertEqual(attempts, 2)
        }
    }

    @MainActor
    func testSecondBackTapStopsEvenDuringStartupAndDoesNotRestartDuringDecode() {
        for (phase, action): (Dictation.Phase, Dictation.ShortcutAction) in [
            (.idle, .start), (.starting, .cancelStartup), (.recording, .stop),
            (.decoding, .wait), (.loading, .wait),
        ] {
            XCTAssertEqual(Dictation.shortcutAction(phase: phase, sinceAutomaticStop: nil), action)
        }
        XCTAssertEqual(Dictation.shortcutAction(phase: .idle, sinceAutomaticStop: .milliseconds(500)), .wait)
        XCTAssertEqual(Dictation.shortcutAction(phase: .idle, sinceAutomaticStop: .seconds(2)), .start)
    }

    @MainActor
    func testStopIsVisibleBeforeOutstandingPreviewFinishes() async {
        var events: [String] = []
        let pending = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            events.append("preview done")
        }
        await Dictation.announceStop(before: pending) { events.append("timer removed") }
        XCTAssertEqual(events, ["timer removed", "preview done"])
    }

    func testStaleLiveActivityNeverKeepsCounting() {
        typealias State = RecordingAttributes.ContentState
        XCTAssertEqual(RecordingAttributes.maximumDuration, Double(RecordingActivity.limitSeconds))
        XCTAssertEqual(State(.recording).displayStage(stale: false), .recording)
        XCTAssertEqual(State(.recording).displayStage(stale: true), .failed)
        XCTAssertEqual(State(.starting).displayStage(stale: true), .failed)
        XCTAssertEqual(State(.copied).displayStage(stale: true), .copied)
        XCTAssertEqual(State(.ready).displayStage(stale: true), .expired)
    }

    func testCopyCountdownIsOnlyAvailableWhileActionIsValid() {
        typealias State = RecordingAttributes.ContentState
        let date = Date.now.addingTimeInterval(60)
        for stage: RecordingAttributes.Stage in [.ready, .openToCopy] {
            let item = State(stage, preview: "Test", expires: date)
            XCTAssertTrue(stage.needsCopy)
            XCTAssertEqual(item.expires, date)
            XCTAssertTrue(item.preview.isEmpty)
            XCTAssertEqual(item.displayStage(stale: true), .expired)
        }
        for stage: RecordingAttributes.Stage in [
            .starting, .recording, .transcribing, .correcting, .summarizing, .copied, .expired, .failed,
        ] {
            XCTAssertFalse(stage.needsCopy)
            XCTAssertNil(State(stage, expires: date).expires)
        }
    }

    @MainActor
    func testCopyButtonBelongsToOneTakeAndIsPrivate() {
        let id = UUID().uuidString
        XCTAssertEqual(CopyDictation(id).token, id)
        XCTAssertFalse(CopyDictation.isDiscoverable)
    }

    func testCompactPreviewUsesNewestWordsAndClearsAfterStop() {
        typealias State = RecordingAttributes.ContentState
        XCTAssertEqual(State(.recording, preview: "heute um zehn Uhr.  ").compactPreview, "zehn Uhr.")
        XCTAssertEqual(State(.recording, preview: "Treffpunkt Hauptbahnhof").compactPreview, "Hauptbahnhof")
        XCTAssertEqual(State(.recording, preview: "Hallo").compactPreview, "Hallo")
        XCTAssertTrue(State(.recording, preview: "  \n").compactPreview.isEmpty)
        XCTAssertTrue(State(.ready, preview: "Hallo").compactPreview.isEmpty)
        XCTAssertTrue(State(.transcribing, preview: "Hallo").compactPreview.isEmpty)
    }

    @MainActor
    func testClipboardAllowsDeferredChangeAndRejectsUnconfirmedWrite() async {
        var reads = 0
        let accepted = await DictationClipboard.confirmWrite(previous: 3) {
            reads += 1
            return reads == 2 ? 4 : 3
        }
        XCTAssertTrue(accepted)
        XCTAssertEqual(reads, 2)
        let unconfirmed = await DictationClipboard.confirmWrite(previous: 3) { 3 }
        XCTAssertFalse(unconfirmed)
    }

    @MainActor
    func testCopyLinkIsBoundToOneTakeAndCannotStartRecording() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let channel = AppGroupCoordinator(directory: root)
        try channel.prepareKeyboard()
        let id = UUID().uuidString
        let url = try XCTUnwrap(RecordingAttributes.copyURL(token: id))
        XCTAssertNotEqual(url, RecordingAttributes.copyURL(token: UUID().uuidString))
        XCTAssertNil(RecordingAttributes.copyURL(token: "start"))
        XCTAssertNil(channel.consume(url))
        let now = Date()
        let deadline = now.addingTimeInterval(60)
        let token = try XCTUnwrap(UUID(uuidString: id))
        let result = Handoff(id: token, phase: .result, text: "Test", expires: deadline)
        try channel.publish(result)
        XCTAssertEqual(Dictation.recoverResult(for: url, from: channel, now: now), result)
        XCTAssertNil(Dictation.recoverResult(for: url, from: channel, now: deadline))
        let other = try XCTUnwrap(RecordingAttributes.copyURL(token: UUID().uuidString))
        XCTAssertNil(Dictation.recoverResult(for: other, from: channel, now: now))
        try channel.publish(Handoff(id: token, phase: .recording, text: "Test", expires: deadline))
        XCTAssertNil(Dictation.recoverResult(for: url, from: channel, now: now))
        XCTAssertNil(channel.consume(try XCTUnwrap(AppGroupCoordinator.setupURL)))
    }

    func testActivityPreviewIsBoundedAndRemovedWhenRecordingEnds() throws {
        typealias State = RecordingAttributes.ContentState
        let text = String(repeating: "Wort ", count: 100) + "Ende"
        let draft = State(.recording, preview: text)
        XCTAssertTrue(draft.preview.hasPrefix("… Wort "))
        XCTAssertTrue(draft.preview.hasSuffix("Ende"))
        XCTAssertLessThanOrEqual(draft.preview.count, 58)
        XCTAssertEqual(State(.recording, preview: "Alles da").preview, "Alles da")
        XCTAssertLessThan(try JSONEncoder().encode(draft).count, 1024)
        let veryLongCharacter = "a" + String(repeating: "\u{301}", count: 900)
        XCTAssertTrue(State(.recording, preview: veryLongCharacter).preview.isEmpty)
        for stage: RecordingAttributes.Stage in [
            .starting, .transcribing, .correcting, .summarizing, .copied, .ready, .failed,
        ] {
            XCTAssertTrue(State(stage, preview: text).preview.isEmpty)
        }
    }

    @MainActor
    func testClipboardRejectsSilenceAndReplacesOnlyWithResult() async throws {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        board.string = "Alt"
        let silent = await DictationClipboard.copy(" \n ", to: board)
        XCTAssertFalse(silent)
        XCTAssertEqual(board.string, "Alt")
        let copied = await DictationClipboard.copy("Hallo du!", to: board)
        XCTAssertTrue(copied)
        XCTAssertEqual(board.numberOfItems, 1)
        XCTAssertTrue(board.hasStrings)
        XCTAssertTrue(board.types.contains(UTType.utf8PlainText.identifier))
        XCTAssertTrue(board.types.contains(UTType.plainText.identifier))
        XCTAssertEqual(board.string, "Hallo du!")
    }

    @MainActor
    func testActivityControlsAreBoundToOneTake() {
        let id = UUID().uuidString
        let stop = StopRecording(id)
        let cancel = StopRecording(id, discard: true)
        XCTAssertEqual(stop.token, id)
        XCTAssertFalse(stop.discard)
        XCTAssertEqual(cancel.token, id)
        XCTAssertTrue(cancel.discard)
    }

    func testOnlyCurrentResultInSameDocument() throws {
        let id = UUID()
        let doc = UUID()
        let request = InsertionRequest(take: id, document: doc)
        let now = Date.now
        for state: Handoff.Phase in [.recording, .decoding, .failed, .result] {
            let item = Handoff(id: id, phase: state, text: "Hallo", expires: now.addingTimeInterval(60))
            XCTAssertEqual(request.matches(item, document: doc, now: now), state == .result)
            XCTAssertFalse(request.matches(item, document: UUID(), now: now))
            XCTAssertFalse(request.matches(item, document: doc, now: item.expires))
            XCTAssertFalse(request.matches(item, document: doc, now: now.addingTimeInterval(-3600)))
            XCTAssertFalse(InsertionRequest(take: UUID(), document: doc).matches(item, document: doc))
        }
    }

    func testSharedContainerConfigured() throws {
        let coordinator = AppGroupCoordinator()
        let directory = try XCTUnwrap(coordinator.file?.deletingLastPathComponent())
        let sandbox = directory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: sandbox) }
        let channel = AppGroupCoordinator(directory: sandbox)
        let item = Handoff(id: UUID(), phase: .result, text: "Test", expires: Date.now.addingTimeInterval(60))
        try channel.publish(item)
        XCTAssertEqual(channel.read(), item)
    }

    func testProtectedHandoffAndExpiry() throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let channel = AppGroupCoordinator(directory: root)
        XCTAssertNil(channel.read())
        let value = Handoff(id: UUID(), phase: .result, text: "Test", expires: Date.now.addingTimeInterval(60))
        try channel.publish(value)
        XCTAssertEqual(channel.read(), value)
        XCTAssertNil(channel.read(now: value.expires))
        channel.clear()
        XCTAssertNil(channel.read())
        XCTAssertThrowsError(try AppGroupCoordinator(directory: nil).publish(value))
    }

    func testSpacingKeepsFormalAddressAndNames() {
        let ctx = TextInsertionFormatter.InsertionContext(
            textBefore: "Hallo", textAfter: "heute",
            charBeforeCursor: "o", charAfterCursor: "h")
        XCTAssertEqual(TextInsertionFormatter.formatTextForInsertion("Sie", context: ctx), " Sie ")
        XCTAssertEqual(TextInsertionFormatter.formatTextForInsertion("Anna", context: ctx), " Anna ")
        XCTAssertEqual(TextInsertionFormatter.formatTextForInsertion(",", context: ctx), ", ")
    }

    func testPreviewInputIsOrderedBoundedAndIndependentOfFinalAudio() {
        let capture = CaptureBuffer()
        let audio = (0..<18000).map { Float($0) / 18000 }
        audio.withUnsafeBufferPointer(capture.append)
        var streamed: [Float] = []
        while streamed.count < audio.count {
            let next = capture.chunk(from: streamed.count)
            guard !next.isEmpty else { return XCTFail("Missing preview samples") }
            XCTAssertLessThanOrEqual(next.count, 8000)
            streamed.append(contentsOf: next)
        }
        XCTAssertEqual(streamed, audio)
        XCTAssertTrue(capture.chunk(from: -1).isEmpty)
        XCTAssertTrue(capture.chunk(from: audio.count).isEmpty)
        XCTAssertEqual(capture.take(), audio)
        XCTAssertTrue(capture.chunk(from: 0).isEmpty)
    }

    func testLocalPreviewPCMConversion() throws {
        let from = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let to = try XCTUnwrap(
            AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let converter = try XCTUnwrap(AVAudioConverter(from: from, to: to))
        XCTAssertNil(LocalSpeechPreview.makeInput([], converter: converter))
        for _ in 0..<4 {
            XCTAssertNotNil(
                LocalSpeechPreview.makeInput(Array(repeating: 0.1, count: 1600), converter: converter))
        }
    }

    func testAudioBoundAndReset() {
        let audio = CaptureBuffer()
        let block = [Float](repeating: 0.1, count: 16_000)
        for _ in 0...300 { block.withUnsafeBufferPointer(audio.append) }
        XCTAssertEqual(audio.status.count, 4_800_000)
        XCTAssertEqual(audio.suffix(160_000).count, 160_000)
        XCTAssertEqual(audio.take().count, 4_800_000)
        XCTAssertEqual(audio.status.count, 0)
    }

    #if targetEnvironment(simulator)
        @MainActor
        func testOptionalGermanAudio() async throws {
            let fixture = URL.documentsDirectory.appending(path: "fixture.wav")
            let store = ModelStore()
            let cache = store.whisperModelDirectory.appending(
                path: "models/argmaxinc/whisperkit-coreml/openai_whisper-large-v3-v20240930_626MB")
            try XCTSkipUnless(
                FileManager.default.fileExists(atPath: fixture.path)
                    && ModelStore.complete(at: cache), "Local speech fixture and model required")
            let file = try AVAudioFile(forReading: fixture)
            let buffer = try XCTUnwrap(
                AVAudioPCMBuffer(
                    pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
            try file.read(into: buffer)
            let samples = Array(
                UnsafeBufferPointer(
                    start: try XCTUnwrap(buffer.floatChannelData?[0]), count: Int(buffer.frameLength)))
            let engine = WhisperEngine(modelStore: store)
            let preview = try await engine.preview(samples: samples, language: "de")
            XCTAssertFalse(preview.isEmpty)
            let result = try await engine.transcribe(samples: samples, language: "de")
            XCTAssertTrue(result.localizedStandardContains("Unterlagen"))
            XCTAssertTrue(result.localizedStandardContains("du"))
        }
    #endif
}
