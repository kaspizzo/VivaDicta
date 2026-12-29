import AVFoundation
import UIKit
import XCTest

@testable import WhisperLocal

final class HandoffTests: XCTestCase {
    func testActivityPreviewIsBoundedAndRemovedWhenRecordingEnds() throws {
        typealias State = RecordingAttributes.ContentState
        let text = String(repeating: "Wort ", count: 100) + "Ende"
        let draft = State(.recording, preview: text)
        XCTAssertEqual(draft.preview, String(text.suffix(58)))
        XCTAssertLessThan(try JSONEncoder().encode(draft).count, 1024)
        let veryLongCharacter = "a" + String(repeating: "\u{301}", count: 900)
        XCTAssertTrue(State(.recording, preview: veryLongCharacter).preview.isEmpty)
        for stage: RecordingAttributes.Stage in [
            .transcribing, .correcting, .summarizing, .copied, .ready, .failed,
        ] {
            XCTAssertTrue(State(stage, preview: text).preview.isEmpty)
        }
    }

    @MainActor
    func testClipboardRejectsSilenceAndReplacesOnlyWithResult() throws {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        board.string = "Alt"
        XCTAssertFalse(DictationClipboard.copy(" \n ", to: board))
        XCTAssertEqual(board.string, "Alt")
        XCTAssertTrue(DictationClipboard.copy("Hallo du!", to: board))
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
