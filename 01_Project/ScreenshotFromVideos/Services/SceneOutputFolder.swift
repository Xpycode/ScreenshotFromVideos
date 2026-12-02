import Foundation

enum SceneOutputFolder {
    /// Scene numbers start at one and follow the order of the ranges in the source.
    static func defaultLabel(forSceneNumber number: Int) -> String {
        String(format: "Scene %03ld", number)
    }

    static func create(in parent: URL, label: String) throws -> URL {
        guard parent.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
        guard !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              label != ".", label != "..", !label.utf8.contains(0), !label.utf8.contains(0x2F)
        else { throw CocoaError(.fileWriteInvalidFileName) }

        var attempt = 1
        while true {
            let name = attempt == 1 ? label : "\(label) (\(attempt))"
            let folder = parent.appendingPathComponent(name, isDirectory: true)
            do {
                // Claim the name in one filesystem operation, including on simultaneous exports.
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                return folder
            } catch CocoaError.fileWriteFileExists {
                attempt += 1
            }
        }
    }
}
