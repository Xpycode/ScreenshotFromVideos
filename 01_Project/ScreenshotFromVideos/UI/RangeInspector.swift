import AppKit
import SwiftUI

struct RangeInspector: View {
    @Bindable var vm: ExtractionViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if vm.isScanning {
                HStack(spacing: 8) {
                    ProgressView(value: Double(vm.scannedFrameCount),
                                 total: Double(vm.sourceFrameIndex?.frames.count ?? 1))
                        .progressViewStyle(.linear)
                        .accessibilityLabel("Scene detection progress")
                    RangeButton(title: "Cancel", accessibilityTitle: "Cancel scene detection",
                                help: "Cancel scene detection") { vm.cancelSceneScan() }
                        .fixedSize()
                }
            } else {
                RangeButton(title: "Detect scenes", help: "Find suggested ranges at scene cuts") {
                    vm.detectScenes()
                }
                .disabled(vm.sourceFrameIndex == nil)
                .fixedSize()
            }
            if let message = sceneStatus {
                Text(message)
                    .font(.caption)
            }

            heading("Range boundaries")
                .padding(.top, 4)
            HStack(alignment: .top, spacing: 10) {
                endpoint(.first)
                endpoint(.last)
            }

            if let message = vm.rangeMessage {
                Text(message)
                    .font(.caption)
            }

            heading("Ranges")
                .padding(.top, 4)
            if vm.markedRanges.isEmpty {
                Text(vm.sourceFrameIndex == nil ? "No ranges yet." : "Mark the first and last frames, or detect scenes.")
                    .font(.caption)
            } else {
                RangeList(ranges: vm.markedRanges, selection: $vm.selectedRangeIDs,
                          index: vm.sourceFrameIndex, generation: vm.clipGeneration,
                          showSelection: vm.showSelectedRange,
                          loadPreview: vm.previewImage(for:generation:))
                    .frame(height: RangeList.visibleHeight(for: vm.markedRanges))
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

    private var sceneStatus: String? {
        if vm.isIndexing { return "Indexing source frames…" }
        if vm.player == nil { return "Open a video to detect scenes." }
        if vm.isScanning, let total = vm.sourceFrameIndex?.frames.count {
            return "Detecting scenes… \(vm.scannedFrameCount.formatted()) of \(total.formatted()) frames"
        }
        return vm.indexError ?? vm.scanMessage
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
}

private struct PreviewID: Hashable {
    let generation: UUID
    let ordinal: Int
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
    var accessibilityTitle: String?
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
        button.setAccessibilityLabel(accessibilityTitle ?? title)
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

private final class RangeTableView: NSTableView {
    var revisitSelection: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        // AppKit can defer collapsing a multi-selection while tracking the click.
        // Publish the chosen row before an immediate Export can read the previous selection.
        let selectionModifiers: NSEvent.ModifierFlags = [.shift, .command, .option, .control]
        let clicked = row(at: convert(event.locationInWindow, from: nil))
        let plainClick = event.modifierFlags.isDisjoint(with: selectionModifiers)
        let revisiting = plainClick && clicked >= 0 && selectedRowIndexes == IndexSet(integer: clicked)
        if selectedRowIndexes.count > 1, plainClick {
            if clicked >= 0, selectedRowIndexes.contains(clicked) {
                selectRowIndexes(IndexSet(integer: clicked), byExtendingSelection: false)
            }
        }
        super.mouseDown(with: event)
        if revisiting { revisitSelection?() }
    }
}

private struct RangeList: NSViewRepresentable {
    let ranges: [MarkedRange]
    @Binding var selection: Set<UUID>
    let index: SourceFrameIndex?
    let generation: UUID
    let showSelection: @MainActor () -> Void
    let loadPreview: @MainActor (SourceFrameIndex.Frame, UUID) async throws -> CGImage

    static func rowHeight(for range: MarkedRange) -> CGFloat {
        range.detectedBounds == nil ? 23 : 40
    }

    static func visibleHeight(for ranges: [MarkedRange]) -> CGFloat {
        let height = ranges.prefix(5).reduce(CGFloat.zero) { $0 + rowHeight(for: $1) }
        return min(height, 120) + 4
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let table = RangeTableView()
        table.autoresizingMask = [.width]
        table.headerView = nil
        table.style = .plain
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("range"))
        column.isEditable = false
        table.addTableColumn(column)
        table.revisitSelection = { [weak coordinator = context.coordinator] in coordinator?.parent.showSelection() }
        table.delegate = context.coordinator
        table.dataSource = context.coordinator
        table.setAccessibilityLabel("Ranges")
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
        let previous = coordinator.parent
        coordinator.parent = self
        coordinator.isUpdating = true
        defer { coordinator.isUpdating = false }
        if previous.generation != generation || table.numberOfRows != ranges.count {
            table.reloadData()
        } else if previous.ranges != ranges {
            if previous.ranges.elementsEqual(ranges, by: { $0.id == $1.id }) {
                table.enumerateAvailableRowViews { rowView, row in
                    guard ranges.indices.contains(row), previous.ranges[row] != ranges[row],
                          let cell = rowView.view(atColumn: 0) as? NSView else { return }
                    coordinator.configure(cell, at: row)
                }
            } else {
                table.reloadData()
            }
        }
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

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            RangeList.rowHeight(for: parent.ranges[row])
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard parent.ranges.indices.contains(row) else { return nil }
            let view: NSView
            if parent.ranges[row].detectedBounds != nil {
                let identifier = NSUserInterfaceItemIdentifier("sceneSuggestion")
                let cell = tableView.makeView(withIdentifier: identifier, owner: self) as? SceneSuggestionCell
                    ?? SceneSuggestionCell(frame: .zero)
                cell.identifier = identifier
                view = cell
            } else {
                let field = NSTextField(labelWithString: "")
                field.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
                field.lineBreakMode = .byTruncatingTail
                view = field
            }
            configure(view, at: row)
            return view
        }

        func configure(_ view: NSView, at row: Int) {
            let bounds = parent.ranges[row].bounds
            if let cell = view as? SceneSuggestionCell, let index = parent.index {
                let first = index.frames[bounds.lowerBound]
                let last = index.frames[bounds.upperBound]
                let generation = parent.generation
                let load = parent.loadPreview
                cell.configure(first: first, last: last, generation: generation) { try await load(first, generation) }
            } else if let field = view as? NSTextField {
                field.stringValue = "Range \(row + 1)    ·    Frames \(bounds.lowerBound)–\(bounds.upperBound)"
            }
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isUpdating, let table = notification.object as? NSTableView else { return }
            let ids = Set(table.selectedRowIndexes.compactMap { row in
                parent.ranges.indices.contains(row) ? parent.ranges[row].id : nil
            })
            parent.selection = ids
            if ids.count == 1, NSEvent.modifierFlags.isDisjoint(with: [.command, .shift]) {
                parent.showSelection()
            }
        }
    }
}

private final class SceneSuggestionCell: NSTableCellView {
    private let thumbnail = NSImageView()
    private let label = NSTextField(wrappingLabelWithString: "")
    private var previewID: PreviewID?
    private var previewTask: Task<Void, Never>?

    override init(frame: NSRect) {
        super.init(frame: frame)
        thumbnail.imageScaling = .scaleProportionallyUpOrDown
        thumbnail.setAccessibilityElement(false)
        label.maximumNumberOfLines = 2
        label.lineBreakMode = .byTruncatingTail
        label.font = .monospacedDigitSystemFont(ofSize: NSFont.smallSystemFontSize, weight: .regular)
        for view in [thumbnail as NSView, label] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        imageView = thumbnail
        textField = label
        NSLayoutConstraint.activate([
            thumbnail.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            thumbnail.centerYAnchor.constraint(equalTo: centerYAnchor),
            thumbnail.widthAnchor.constraint(equalToConstant: 48),
            thumbnail.heightAnchor.constraint(equalToConstant: 32),
            label.leadingAnchor.constraint(equalTo: thumbnail.trailingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            label.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { return nil }

    func configure(first: SourceFrameIndex.Frame, last: SourceFrameIndex.Frame, generation: UUID,
                   load: @escaping @MainActor () async throws -> CGImage) {
        let title = "Suggested scene · Frames \(first.ordinal)–\(last.ordinal)"
        let start = TimestampFormatter.sourceString(from: first.presentationTime)
        let end = TimestampFormatter.sourceString(from: last.presentationTime)
        label.stringValue = "\(title)\n\(start) – \(end)"
        label.setAccessibilityLabel("\(title), from \(start) through \(end)")
        toolTip = label.accessibilityLabel()
        let id = PreviewID(generation: generation, ordinal: first.ordinal)
        guard previewID != id else { return }
        previewID = id
        previewTask?.cancel()
        thumbnail.image = nil
        previewTask = Task { [weak self] in
            do {
                let image = try await load()
                try Task.checkCancellation()
                self?.thumbnail.image = NSImage(cgImage: image, size: .zero)
            } catch {
                guard !Task.isCancelled else { return }
                self?.thumbnail.image = NSImage(systemSymbolName: "photo",
                                                accessibilityDescription: "Preview unavailable")
                self?.toolTip = error.localizedDescription
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        previewID = nil
        previewTask?.cancel()
        thumbnail.image = nil
    }
}
