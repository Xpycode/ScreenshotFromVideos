import AppKit
import SwiftUI

struct RangeInspector: View {
    @Bindable var vm: ExtractionViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Range boundaries")
            HStack(alignment: .top, spacing: 10) {
                endpoint(.first)
                endpoint(.last)
            }

            if vm.isIndexing {
                Text("Indexing source frames…")
                    .font(.caption)
            } else if let message = vm.indexError ?? vm.rangeMessage {
                Text(message)
                    .font(.caption)
            }

            heading("Marked ranges")
                .padding(.top, 4)
            if vm.markedRanges.isEmpty {
                Text(vm.player == nil ? "Open a video to mark a range."
                     : "Move the playhead and mark the first and last frames.")
                    .font(.caption)
            } else {
                RangeList(ranges: vm.markedRanges, selection: $vm.selectedRangeIDs)
                    .frame(height: CGFloat(min(vm.markedRanges.count, 5)) * RangeList.rowHeight + 4)
                Text(selectionHint)
                    .font(.caption)
            }

            HStack(spacing: 6) {
                Text("Every")
                RangeIntervalField(text: $vm.rangeIntervalText)
                    .frame(width: 60, height: 22)
                Text("frames")
            }
            .font(.callout)
            .foregroundStyle(Theme.primaryText)
            .padding(.top, 4)

            if !vm.rangeIntervalIsValid {
                Text("Enter a positive whole number for the frame interval.")
                    .font(.caption)
            }
        }
        .foregroundStyle(Theme.secondaryText)
    }

    private var selectionHint: String {
        switch vm.selectedRangeIDs.count {
        case 0: "Select a range to export."
        case 1: "Command-click to select or deselect individual ranges."
        default: "Select one range to inspect or adjust its boundaries."
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.8)
    }

    private func endpoint(_ endpoint: RangeEndpoint) -> some View {
        let first = endpoint == .first
        let name = first ? "First" : "Last"
        let frame = vm.endpointFrame(endpoint)
        let generation = vm.clipGeneration
        return VStack(alignment: .leading, spacing: 4) {
            RangeButton(title: "Mark \(name)",
                        help: first ? "Start a range at the playhead (I on the strip)"
                                    : "Mark the last frame at the playhead (O on the strip)") {
                vm.markEndpoint(endpoint)
            }
            .disabled(vm.sourceFrameIndex == nil || (!first && vm.endpointFrame(.first) == nil))
            .fixedSize()

            ZStack {
                Theme.emptyCell
                if let frame {
                    ExactPreview {
                        try await vm.previewImage(for: frame, generation: generation)
                    }
                    .id(PreviewID(generation: generation, ordinal: frame.ordinal))
                } else {
                    Text(vm.selectedRangeIDs.count > 1 ? "Multiple ranges" : "No \(name.lowercased()) frame")
                        .font(.caption)
                }
            }
            .frame(height: 74)
            .clipShape(RoundedRectangle(cornerRadius: 4))

            if let frame {
                Text("Frame \(frame.ordinal)")
                    .foregroundStyle(Theme.primaryText)
                Text(TimestampFormatter.sourceString(from: frame.presentationTime))
            }

            HStack(spacing: 3) {
                stepButton(endpoint, by: -1, name: name)
                stepButton(endpoint, by: 1, name: name)
            }
        }
        .font(.caption.monospacedDigit())
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func stepButton(_ endpoint: RangeEndpoint, by delta: Int, name: String) -> some View {
        let direction = delta < 0 ? "earlier" : "later"
        return RangeButton(
            title: "\(name) frame one frame \(direction)",
            symbol: delta < 0 ? "chevron.left" : "chevron.right",
            help: "Move the \(name.lowercased()) boundary one source frame \(direction)"
        ) {
            vm.stepEndpoint(endpoint, by: delta)
        }
        .disabled(!vm.canStepEndpoint(endpoint, by: delta))
        .fixedSize()
    }

    private struct PreviewID: Hashable {
        let generation: UUID
        let ordinal: Int
    }
}

/// A new view identity for each clip and ordinal keeps the image and label in sync.
private struct ExactPreview: View {
    let load: @MainActor () async throws -> CGImage
    @State private var image: CGImage?
    @State private var error: String?

    var body: some View {
        Group {
            if let image {
                Image(decorative: image, scale: 1)
                    .resizable()
                    .scaledToFit()
            } else if let error {
                Text("Preview unavailable")
                    .font(.caption)
                    .help(error)
            } else {
                ProgressView().controlSize(.small)
            }
        }
        .task {
            do {
                let exactImage = try await load()
                try Task.checkCancellation()
                image = exactImage
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

private struct RangeButton: NSViewRepresentable {
    let title: String
    var symbol: String?
    let help: String
    @Environment(\.isEnabled) private var isEnabled
    let action: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(action) }

    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: title, target: context.coordinator, action: #selector(Coordinator.press))
        button.bezelStyle = .rounded
        button.controlSize = .small
        if let symbol {
            button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            button.imagePosition = .imageOnly
        }
        button.setAccessibilityLabel(title)
        return button
    }

    func updateNSView(_ button: NSButton, context: Context) {
        context.coordinator.action = action
        button.toolTip = help
        button.isEnabled = isEnabled
    }

    @MainActor final class Coordinator: NSObject {
        var action: () -> Void
        init(_ action: @escaping () -> Void) { self.action = action }
        @objc func press() { action() }
    }
}

/// Publish every edit, including an empty field or pasted invalid input.
private struct RangeIntervalField: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator($text) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.delegate = context.coordinator
        field.setAccessibilityLabel("Every X frames")
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.text = $text
        if field.stringValue != text { field.stringValue = text }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        init(_ text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            text.wrappedValue = field.stringValue
        }
    }
}

private struct RangeList: NSViewRepresentable {
    static let rowHeight: CGFloat = 23
    let ranges: [MarkedRange]
    @Binding var selection: Set<UUID>

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = NSTableView()
        table.autoresizingMask = [.width]
        table.headerView = nil
        table.style = .plain
        table.rowHeight = Self.rowHeight
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("range"))
        table.addTableColumn(column)
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.setAccessibilityLabel("Marked ranges")
        let scroll = NSScrollView()
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        let coordinator = context.coordinator
        let rowsChanged = coordinator.parent.ranges != ranges
        coordinator.parent = self
        coordinator.isUpdating = true
        defer { coordinator.isUpdating = false }
        if rowsChanged || table.numberOfRows != ranges.count { table.reloadData() }
        let rows = IndexSet(ranges.indices.filter { selection.contains(ranges[$0].id) })
        if table.selectedRowIndexes != rows {
            table.selectRowIndexes(rows, byExtendingSelection: false)
            if let last = rows.last { table.scrollRowToVisible(last) }
        }
    }

    @MainActor final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: RangeList
        var isUpdating = false
        init(_ parent: RangeList) { self.parent = parent }

        func numberOfRows(in tableView: NSTableView) -> Int { parent.ranges.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard parent.ranges.indices.contains(row) else { return nil }
            let bounds = parent.ranges[row].bounds
            let field = NSTextField(labelWithString: "Range \(row + 1)    ·    Frames \(bounds.lowerBound)–\(bounds.upperBound)")
            field.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
            field.lineBreakMode = .byTruncatingTail
            return field
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isUpdating, let table = notification.object as? NSTableView else { return }
            parent.selection = Set(table.selectedRowIndexes.compactMap { row in
                parent.ranges.indices.contains(row) ? parent.ranges[row].id : nil
            })
        }
    }
}
