import Foundation

struct ModelStore {
    let bundleId: String

    init(bundleId: String = "io.github.kaspizzo.WhisperLocal") {
        self.bundleId = bundleId
    }

    var baseDirectory: URL {
        let appSupport = URL.applicationSupportDirectory
        var url = appSupport.appendingPathComponent(bundleId).appendingPathComponent("Models")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try? url.setResourceValues(attributes)
        return url
    }

    var whisperModelDirectory: URL {
        let url = baseDirectory.appendingPathComponent("whisper")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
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
