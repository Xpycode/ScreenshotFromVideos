//
//  ContentView.swift
//  ScreenshotFromVideos
//
//  HSplitView shell wiring the left (player + capture) and right
//  (settings + export) panes to a single ExtractionViewModel. The drop
//  target lives here so a video file dropped anywhere in the window
//  routes to `vm.load`, and a folder drop routes to `vm.setOutputFolder`.
//

import SwiftUI

struct ContentView: View {
    let vm: ExtractionViewModel

    @AppStorage(AppearancePreference.storageKey) private var appearance: AppearancePreference = .dark
    @AppStorage(AppearancePreference.greyKey) private var grey = AppearancePreference.defaultGrey

    var body: some View {
        HSplitView {
            LeftPaneView(vm: vm)
            RightPaneView(vm: vm)
        }
        .autosaveSplitView(named: "MainSplit")
        .frame(minWidth: 720, minHeight: 480)
        .toolbarRole(.editor)
        .environment(\.workspaceTheme, Theme(customGrey: appearance == .custom ? grey : nil))
        #if DEBUG
        // Atlas cannot deliver Finder drops or reliably complete native file panels.
        // Set up only the two pickers' inputs for disposable interface checks.
        .task {
            let environment = ProcessInfo.processInfo.environment
            if let source = environment["STILLS_TEST_MOVIE"],
               let destination = environment["STILLS_TEST_OUTPUT"] {
                vm.setOutputFolder(URL(fileURLWithPath: destination, isDirectory: true))
                await vm.load(URL(fileURLWithPath: source))
            }
            // Same drop routing as a Finder drop, for files Atlas cannot drag (3.1 evidence).
            if let dropped = environment["STILLS_TEST_DROP"] {
                let url = URL(fileURLWithPath: dropped)
                let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
                if VideoFileTypes.isOpenable(url, contentType: type) {
                    await vm.load(url)
                } else {
                    vm.reportUnsupportedFiles([url])
                }
            }
        }
        #endif
        .videoDropTarget(
            onFolder: { url in vm.setOutputFolder(url) },
            onVideos: { urls in
                if let first = urls.first {
                    Task { await vm.load(first) }
                }
            },
            onRejected: { urls in vm.reportUnsupportedFiles(urls) }
        )
    }
}

#Preview {
    ContentView(vm: ExtractionViewModel())
}
