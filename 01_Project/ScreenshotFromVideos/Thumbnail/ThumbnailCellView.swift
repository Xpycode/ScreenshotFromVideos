//
//  ThumbnailCellView.swift
//  ScreenshotFromVideos
//
//  One cell in the thumbnail strip. Reads CGImage from ThumbnailCache by the request's ThumbKey,
//  falls back to a placeholder. cacheVersion forces re-eval on cache writes.
//

import SwiftUI
import CoreMedia
import AppKit

struct ThumbnailCellView: View, Equatable {
    @Environment(\.workspaceTheme) private var theme

    let request: ThumbnailRequest
    let widthBucket: Int
    let displaySize: CGSize
    let cache: ThumbnailCache
    let cacheVersion: Int
    let playerIdentity: ObjectIdentifier?
    let captureOwnerIdentity: ObjectIdentifier
    let onTap: (ThumbnailRequest) -> Void
    let onCmdTap: (ThumbnailRequest) -> Void
    let manualPinned: Bool
    let rangeHighlighted: Bool

    // Holds the last successfully-displayed exact-match image so the cell can
    // bridge zoom transitions (new bucket OR new density timestamps) without
    // flashing to a placeholder. Cell-scoped; evaporates on lazy unload.
    @State private var lastImage: CGImage?

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.widthBucket == rhs.widthBucket && lhs.request == rhs.request &&
        lhs.displaySize == rhs.displaySize && lhs.cache === rhs.cache &&
        lhs.cacheVersion == rhs.cacheVersion && lhs.manualPinned == rhs.manualPinned &&
        lhs.rangeHighlighted == rhs.rangeHighlighted &&
        lhs.playerIdentity == rhs.playerIdentity && lhs.captureOwnerIdentity == rhs.captureOwnerIdentity
    }

    var body: some View {
        Group {
            if let img = bestImage() {
                Image(decorative: img, scale: 2)
                    .resizable()
                    .scaledToFill()
                    .frame(width: displaySize.width, height: displaySize.height)
                    .clipped()
            } else {
                // Darker than the strip's secondaryBackground so empty cells
                // read as "loading" rather than "void" while the renderer
                // catches up. The 1pt cell-spacing gap then shows through as
                // a lighter divider, giving the grid a visible structure.
                theme.emptyCell
                    .frame(width: displaySize.width, height: displaySize.height)
            }
        }
        .overlay { if rangeHighlighted { RangeCellHighlight() } }
        .overlay(alignment: .topTrailing) {
            if manualPinned {
                Circle()
                    .fill(Theme.accent)
                    .frame(width: 7, height: 7)
                    .padding(3)
            }
        }
        .onAppear { syncLastImage() }
        .onChange(of: cacheVersion) { _, _ in syncLastImage() }
        .onChange(of: cellIdentity) { _, _ in syncLastImage() }
        // contentShape pins the hit region to the full cell frame — SwiftUI
        // hit-tests by layout shape, but the conditional Group can collapse
        // its implicit hit region during the placeholder branch.
        .contentShape(Rectangle())
        .onTapGesture {
            // The click's own modifiers (the global state is the fallback), so a posted
            // Command-click is honoured the same way as one from the mouse.
            let modifiers = NSApp.currentEvent?.modifierFlags ?? NSEvent.modifierFlags
            if modifiers.contains(.command) {
                onCmdTap(request)
            } else {
                onTap(request)
            }
        }
    }

    private var exactKey: ThumbKey {
        request.key(widthBucket: widthBucket)
    }

    private var cellIdentity: ThumbKey { exactKey }

    private func bestImage() -> CGImage? {
        if let img = cache.image(for: exactKey) { return img }
        // Same time at other buckets — SwiftUI's scaledToFill handles the resize.
        // Wider first: scaling down is visually free.
        for bucket in [240, 120, 60] where bucket != widthBucket {
            if let img = cache.image(for: request.key(widthBucket: bucket)) {
                return img
            }
        }
        // Last resort: the image we showed before the cell rebound to new (time, bucket).
        // Almost certainly stale, but visually adjacent — beats a grey placeholder.
        return lastImage
    }

    private func syncLastImage() {
        if let exact = cache.image(for: exactKey) {
            lastImage = exact
        }
    }
}
