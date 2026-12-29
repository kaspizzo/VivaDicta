// Copyright © 2026 Anton Novoselov. All rights reserved.

#if !os(macOS)
    import AVFoundation
    import Foundation

    @MainActor struct RecordingAudioSession {
        let activate: @MainActor (Profile) throws -> Void
        let deactivate: @MainActor () -> Void
        static let system = RecordingAudioSession(activate: configure, deactivate: release)

        enum Profile: String {
            case foreground, background, retry

            // .record is nonmixable and iOS can reject its background activation
            // with !int. Keep the session mixable even for an input-only queue.
            var category: AVAudioSession.Category { .playAndRecord }
            var mode: AVAudioSession.Mode { self == .retry ? .measurement : .default }

            var options: AVAudioSession.CategoryOptions {
                switch self {
                case .foreground: [.allowBluetoothHFP, .bluetoothHighQualityRecording]
                case .background: [.mixWithOthers, .allowBluetoothHFP]
                case .retry: [.mixWithOthers]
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
            do {
                try setCategory(profile, on: session)
            } catch {
                throw MicrophoneFailure(step: .configuration, code: (error as NSError).code)
            }
            try session.setActive(true)
        }

        private static func release() {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
#endif
