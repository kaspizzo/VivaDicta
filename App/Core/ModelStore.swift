import Foundation

struct ModelStore {
    let bundleId: String

    init(bundleId: String = "io.github.kaspizzo.WhisperLocal") {
        self.bundleId = bundleId
    }

    var whisperModelDirectory: URL {
        let path = "\(bundleId)/Models/whisper"
        return Self.resolve(
            legacy: URL.applicationSupportDirectory.appending(path: path),
            shared: AppGroupCoordinator.container?.appending(path: "Library/Application Support/\(path)"))
    }

    /// Keep the absolute URL of the compiled models stable across app updates.
    /// Move the entire download tree, including tokenizer files, only on first use.
    static func resolve(legacy: URL, shared: URL?) -> URL {
        let fm = FileManager.default
        func prepare(_ url: URL) throws -> URL {
            var directory = url
            if !fm.fileExists(atPath: url.path) {
                try fm.createDirectory(at: url, withIntermediateDirectories: true)
            }
            if (try? directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) != true
            {
                var attributes = URLResourceValues()
                attributes.isExcludedFromBackup = true
                try directory.setResourceValues(attributes)
            }
            return directory
        }
        if let shared {
            do {
                let parent = shared.deletingLastPathComponent()
                _ = try prepare(parent)
                if !fm.fileExists(atPath: shared.path), fm.fileExists(atPath: legacy.path) {
                    // Atomic on the same volume. Never replace a populated destination.
                    try fm.moveItem(at: legacy, to: shared)
                }
                return try prepare(shared)
            } catch {
                if fm.fileExists(atPath: shared.path) { return shared }
            }
        }
        return (try? prepare(legacy)) ?? legacy
    }

    /// A cancelled download can leave an empty model directory.
    static func complete(at location: URL) -> Bool {
        let files =
            ["config.json", "generation_config.json"]
            + ["AudioEncoder", "MelSpectrogram", "TextDecoder"].flatMap { name in
                ["coremldata.bin", "model.mil", "weights/weight.bin"].map { "\(name).mlmodelc/\($0)" }
            }
        return files.allSatisfy {
            let resource = try? location.appending(path: $0).resourceValues(forKeys: [.fileSizeKey])
            return (resource?.fileSize ?? 0) > 0
        }
    }
}
