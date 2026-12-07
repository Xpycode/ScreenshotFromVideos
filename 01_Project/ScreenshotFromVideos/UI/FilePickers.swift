//
//  FilePickers.swift
//  ScreenshotFromVideos
//
//  NSOpenPanel helpers. Distilled from CropBatch/Views/ActionButtonsView.swift
//  and VideoWallpaper/UI/SourceFoldersView.swift.
//

import AppKit
import UniformTypeIdentifiers

/// File types the app opens: everything AVFoundation calls a movie, plus Matroska (MKV), which
/// the bundled reader opens. The app declares `org.matroska.mkv` as an imported type, so it
/// resolves on Macs where no other app declares it.
enum VideoFileTypes {
    static let matroska = UTType(importedAs: "org.matroska.mkv", conformingTo: .movie)

    /// Extensions opened through the MKV backend even when the system types them differently.
    static let matroskaExtensions: Set<String> = ["mkv"]

    static var pickable: [UTType] { [.movie, matroska] }

    /// True when a file should be offered to `load`: a movie by type, or Matroska by extension.
    static func isOpenable(_ url: URL, contentType: UTType?) -> Bool {
        if matroskaExtensions.contains(url.pathExtension.lowercased()) { return true }
        guard let contentType else { return false }
        return contentType.conforms(to: .movie) || contentType.conforms(to: matroska)
    }
}

@MainActor
enum FilePickers {
    #if DEBUG
    private static var testPickCount = 0
    #endif

    /// Modal panel for picking one or more video files.
    static func pickVideos() -> [URL] {
        #if DEBUG
        // Supply a disposable picker result for helper checks of replacement or reload.
        // STILLS_TEST_OPEN_MOVIE may list several paths separated by "|": each pick returns the
        // next one, so one helper run can alternate MKV and MP4 and open the failure fixtures.
        let environment = ProcessInfo.processInfo.environment
        if let list = environment["STILLS_TEST_OPEN_MOVIE"] {
            let paths = list.split(separator: "|").map(String.init)
            if !paths.isEmpty {
                defer { testPickCount += 1 }
                return [URL(fileURLWithPath: paths[testPickCount % paths.count])]
            }
        }
        if let source = environment["STILLS_TEST_MOVIE"] {
            return [URL(fileURLWithPath: source)]
        }
        #endif
        let panel = NSOpenPanel()
        panel.title = "Choose Videos"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = VideoFileTypes.pickable
        guard panel.runModal() == .OK else { return [] }
        return panel.urls
    }

    /// Modal panel for picking an output folder.
    static func pickOutputFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.title = "Choose Output Folder"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }
}
