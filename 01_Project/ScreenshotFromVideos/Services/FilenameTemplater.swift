//
//  FilenameTemplater.swift
//  ScreenshotFromVideos
//
//  Distilled from CropBatch/Models/ExportSettings.swift (RenameSettings.processPattern).
//

import Foundation
import CoreMedia

/// Invalid expanded names are rejected, never silently rewritten.
enum FilenameValidationError: LocalizedError, Equatable {
    case emptyComponent
    case dotComponent
    case forbiddenCharacter
    case outsideOutputFolder

    var errorDescription: String? {
        switch self {
        case .emptyComponent: return "Filename pattern produced an empty name."
        case .dotComponent: return "Filename pattern cannot produce a single dot or double dot."
        case .forbiddenCharacter: return "Filename pattern produced a slash, colon, or control character."
        case .outsideOutputFolder: return "Filename must stay inside the selected output folder."
        }
    }
}

struct FilenameTemplater: Equatable {
    var pattern: String = "{name}_{timecode}"
    var startIndex: Int = 1
    var zeroPadding: Int = 4

    /// Validate the expanded basename and every final collision candidate.
    static func validateComponent(_ component: String) throws {
        guard !component.isEmpty else { throw FilenameValidationError.emptyComponent }
        guard component != ".", component != ".." else { throw FilenameValidationError.dotComponent }
        guard !component.unicodeScalars.contains(where: {
            $0 == "/" || $0 == ":" || CharacterSet.controlCharacters.contains($0)
        }) else { throw FilenameValidationError.forbiddenCharacter }
    }

    /// Available tokens for `pattern`:
    /// `{name}` — source video filename (no extension)
    /// `{counter}` — zero-padded sequential counter (0001, 0002, …)
    /// `{index}` — un-padded 1-based index
    /// `{timecode}` — source-clip frame timecode, filename-safe (00-01-23-15)
    /// `{frame}` — absolute source frame number from the start of the clip
    /// `{seconds}` — source-clip timestamp, filename-safe (00-01-23-456)
    /// `{date}` — YYYY-MM-DD at the moment of formatting
    /// `{time}` — HH-MM-SS at the moment of formatting
    ///
    /// `time`/`fps` describe the source frame this export came from, so the
    /// time-based tokens read identically to the strip's transport bar.
    func filename(originalName: String, index: Int, time: CMTime, fps: Float, sourceOrdinal: Int? = nil) -> String {
        let now = Date()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let dateString = formatter.string(from: now)
        formatter.dateFormat = "HH-mm-ss"
        let timeString = formatter.string(from: now)

        let paddedCounter = String(format: "%0\(zeroPadding)d", startIndex + index)

        let timecodeString = TimestampFormatter.timecode(from: time, fps: fps)
            .replacingOccurrences(of: ":", with: "-")
        let frameNumber = sourceOrdinal ?? TimestampFormatter.frameNumber(from: time, fps: fps)
        let frameString = String(format: "%0\(zeroPadding)d", frameNumber)
        let timestamp = sourceOrdinal == nil ? TimestampFormatter.string(from: time) : TimestampFormatter.sourceString(from: time)
        let secondsString = timestamp
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: ".", with: "-")

        return pattern
            .replacingOccurrences(of: "{name}", with: originalName)
            .replacingOccurrences(of: "{counter}", with: paddedCounter)
            .replacingOccurrences(of: "{index}", with: "\(index + 1)")
            .replacingOccurrences(of: "{timecode}", with: timecodeString)
            .replacingOccurrences(of: "{frame}", with: frameString)
            .replacingOccurrences(of: "{seconds}", with: secondsString)
            .replacingOccurrences(of: "{date}", with: dateString)
            .replacingOccurrences(of: "{time}", with: timeString)
    }
}

extension NumberingSettings {
    /// Reserve names in planned order so a missing image cannot renumber later entries.
    func basenames(for group: RangeExportPlan.Group, source: URL, fps: Float) throws -> [String] {
        let original = source.deletingPathExtension().lastPathComponent
        var used = Set<String>()
        return try group.entries.map { entry in
            try Task.checkCancellation()
            let frame = entry.frame
            let raw = enabled ? templater.filename(originalName: original, index: entry.position,
                time: frame.presentationTime, fps: fps, sourceOrdinal: frame.ordinal)
                : TimestampFormatter.sourceString(from: frame.presentationTime)
            let base = Self.safeBasename(raw)
            var name = base
            var attempt = 0
            while !used.insert(name.precomposedStringWithCanonicalMapping.lowercased()).inserted {
                attempt += 1
                name = attempt == 1 ? "\(base)_\(frame.ordinal)" : "\(base)_\(frame.ordinal)_\(attempt)"
            }
            return name
        }
    }

    private static func safeBasename(_ raw: String) -> String {
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/:\\"))
        let clean = raw.components(separatedBy: forbidden).joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        // Leave room under NAME_MAX for the ordinal, collision suffix and extension.
        var result = ""
        var byteCount = 0
        for character in clean {
            let size = character.utf8.count
            guard byteCount + size <= 180 else { break }
            result.append(character)
            byteCount += size
        }
        return result.isEmpty ? "Frame" : result
    }
}
