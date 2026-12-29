// Copyright © 2026 Anton Novoselov. All rights reserved.

#if !os(macOS)
    import AVFoundation
    import Foundation

    @MainActor struct RecordingAudioSession {
        let activate: @MainActor (Profile) throws -> Void
        let deactivate: @MainActor () -> Void
        var preferInputOnly: @MainActor () throws -> Void = {}
        static let system = RecordingAudioSession(
            activate: configure, deactivate: release,
            preferInputOnly: {
                // Do not reactivate a session that already succeeded.
                try setCategory(.retry, on: AVAudioSession.sharedInstance())
            })

        enum Profile: String {
            case foreground, background, retry

            // The input queue never needs playback, including when iOS rejected
            // the first activation itself with cannotStartPlaying (!pla).
            var category: AVAudioSession.Category { self == .retry ? .record : .playAndRecord }
            var mode: AVAudioSession.Mode { self == .retry ? .measurement : .default }

            var options: AVAudioSession.CategoryOptions {
                switch self {
                case .foreground: [.allowBluetoothHFP, .bluetoothHighQualityRecording]
                case .background: [.mixWithOthers, .allowBluetoothHFP]
                case .retry: [.allowBluetoothHFP]
                }
            }
        }

        private static func setCategory(_ profile: Profile, on session: AVAudioSession) throws {
            let options = profile.options
            do {
                try session.setCategory(profile.category, mode: profile.mode, options: options)
            } catch {
                guard options.contains(.bluetoothHighQualityRecording) else { throw error }
                try session.setCategory(
                    profile.category, mode: profile.mode,
                    options: options.subtracting(.bluetoothHighQualityRecording))
            }
        }

        private static func configure(_ profile: Profile) throws {
            let session = AVAudioSession.sharedInstance()
            try setCategory(profile, on: session)
            try session.setActive(true)
        }

        private static func release() {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
#endif
