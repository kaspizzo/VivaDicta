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

            var options: AVAudioSession.CategoryOptions {
                switch self {
                case .foreground: [.allowBluetoothHFP, .bluetoothHighQualityRecording]
                case .background: [.mixWithOthers, .allowBluetoothHFP, .bluetoothHighQualityRecording]
                case .retry: [.mixWithOthers, .allowBluetoothHFP]
                }
            }
        }

        private static func configure(_ profile: Profile) throws {
            let session = AVAudioSession.sharedInstance()
            let options = profile.options
            do {
                try session.setCategory(.playAndRecord, mode: .default, options: options)
            } catch {
                guard options.contains(.bluetoothHighQualityRecording) else { throw error }
                try session.setCategory(
                    .playAndRecord, mode: .default,
                    options: options.subtracting(.bluetoothHighQualityRecording))
            }
            try session.setActive(true)
        }

        private static func release() {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
#endif
