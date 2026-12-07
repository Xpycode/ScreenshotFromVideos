//
//  RightPaneView.swift
//  ScreenshotFromVideos
//
//  Inspector side of the HSplitView shell. Sections (each separated by a
//  Divider with vertical padding):
//    1. Mode picker (Interval / Manual / Scenes & Ranges)
//    2. Controls for the selected mode
//    3. Output folder
//    4. Format
//    5. Options (toggles + DisclosureGroup for advanced)
//    6. Export footer (progress, per-frame caption, Export / Cancel)
//
//  Pane is width-constrained per cookbook 02-layout-templates.md (right
//  inspector ≈ 320–480 pt).
//

import SwiftUI
import CoreMedia

struct RightPaneView: View {
    @Environment(\.workspaceTheme) private var theme

    @Bindable var vm: ExtractionViewModel

    var body: some View {
        VStack(spacing: 0) {
            modeSection
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.top, 16)
                .padding(.bottom, 8)
            Divider()
                .padding(.horizontal, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    switch vm.tab {
                    case .interval:
                        intervalSection
                    case .manual:
                        manualSection
                    case .ranges:
                        RangeInspector(vm: vm)
                    }
                    sectionDivider

                    outputSection
                    sectionDivider

                    formatSection
                    sectionDivider

                    optionsSection
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 16)
            }

            exportFooter
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(theme.secondaryBackground)
        }
        .frame(minWidth: 320, idealWidth: 360, maxWidth: 480)
        .background(theme.primaryBackground)
    }

    private var sectionDivider: some View {
        Divider().padding(.vertical, 8)
    }

    // MARK: - 1. Mode

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionLabel("Mode")
            FCPSegmented(
                items: [
                    ("Interval", ExtractionTab.interval),
                    ("Manual", ExtractionTab.manual),
                    ("Scenes & Ranges", ExtractionTab.ranges),
                ],
                selection: $vm.tab
            )
        }
    }

    // MARK: - 2. Interval

    private var intervalSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Interval")

            FCPSegmented(
                items: [
                    ("Seconds", IntervalUnit.seconds),
                    ("Frames", IntervalUnit.frames),
                ],
                selection: $vm.intervalUnit
            )

            HStack(spacing: 8) {
                switch vm.intervalUnit {
                case .seconds:
                    NumberScrubber("Seconds", seconds: $vm.intervalSeconds)
                    Text("seconds")
                        .font(.callout)
                        .foregroundStyle(theme.secondaryText)
                case .frames:
                    NumberScrubber("Frames", value: $vm.intervalFrames)
                    Text("frames")
                        .font(.callout)
                        .foregroundStyle(theme.secondaryText)
                }
            }

            if let hint = intervalHint {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(theme.secondaryText)
            }
        }
    }

    private var intervalHint: String? {
        guard let fps = vm.metadata?.nominalFrameRate, fps.isFinite, fps > 0,
              let nominalFPS = Int(exactly: Double(fps.rounded())) else { return nil }
        let fpsLabel = fps < 1 ? String(fps) : String(nominalFPS)
        switch vm.intervalUnit {
        case .seconds:
            guard vm.intervalSeconds > 0 else { return nil }
            guard let frames = Int(exactly: (vm.intervalSeconds * Double(fps)).rounded()) else { return nil }
            return "≈ every \(frames) frames at \(fpsLabel) fps"
        case .frames:
            guard vm.intervalFrames > 0 else { return nil }
            let seconds = Double(vm.intervalFrames) / Double(fps)
            guard seconds.isFinite else { return nil }
            return String(format: "≈ every %.2fs at %@ fps", seconds, fpsLabel)
        }
    }

    // MARK: - 3. Manual timestamps

    private var manualSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Manual timestamps")

            if vm.manualTimes.isEmpty {
                Text("Scrub the player and press Q to add frames to the queue.")
                    .font(.callout)
                    .foregroundStyle(theme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 2) {
                    ForEach(Array(vm.manualCaptures.enumerated()), id: \.offset) { index, capture in
                        HStack {
                            if let frame = capture.frame {
                                // MKV: the queued picture's own key (ordinal and exact source time).
                                Text("frame \(frame.ordinal.map(String.init) ?? "—") · \(TimestampFormatter.sourceString(from: capture.time))")
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(theme.primaryText)
                                    .help("Captured picture (frame number · minutes:seconds.milliseconds)")
                            } else {
                                Text(TimestampFormatter.timecode(from: capture.time, fps: vm.metadata?.nominalFrameRate ?? 30))
                                    .font(.system(size: 12).monospacedDigit())
                                    .foregroundStyle(theme.primaryText)
                                    .help("Captured position (hours:minutes:seconds:frames)")
                            }
                            Spacer()
                            Button {
                                vm.removeManualTime(at: index)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(theme.secondaryText)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(theme.secondaryBackground)
                        .cornerRadius(4)
                    }
                }
            }
        }
    }

    // MARK: - 4. Output

    private var outputSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            sectionLabel("Output folder")

            HStack(spacing: 8) {
                Text(vm.outputFolder?.path ?? "no folder chosen")
                    .font(.caption)
                    .foregroundStyle(vm.outputFolder == nil ? theme.secondaryText : theme.primaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Change…") {
                    if let url = FilePickers.pickOutputFolder() {
                        vm.setOutputFolder(url)
                    }
                }
                .buttonStyle(FCPButtonStyle())
            }
        }
    }

    // MARK: - 5. Options

    private var optionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Options")

            Toggle("Burn timestamp into image", isOn: $vm.overlay.enabled)
            Toggle("Number filenames sequentially", isOn: $vm.numbering.enabled)

            DisclosureGroup("Options…") {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Timestamp position")
                            .font(.caption)
                            .foregroundStyle(theme.secondaryText)
                        FCPSegmented(
                            items: [
                                ("\u{2196}", OverlayPosition.topLeft),
                                ("\u{2197}", OverlayPosition.topRight),
                                ("\u{2199}", OverlayPosition.bottomLeft),
                                ("\u{2198}", OverlayPosition.bottomRight),
                            ],
                            selection: $vm.overlay.position
                        )
                        .disabled(!vm.overlay.enabled)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("Font size")
                                .font(.caption)
                                .foregroundStyle(theme.secondaryText)
                            Spacer()
                            Text("\(vm.overlay.fontPercent * 100, specifier: "%.1f")% of height")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(theme.secondaryText)
                        }
                        Slider(value: $vm.overlay.fontPercent, in: 0.01...0.08)
                            .disabled(!vm.overlay.enabled)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Filename pattern")
                            .font(.caption)
                            .foregroundStyle(theme.secondaryText)
                        TextField("Pattern", text: $vm.numbering.templater.pattern)
                            .textFieldStyle(.roundedBorder)
                            .disabled(!vm.numbering.enabled)
                            .help(filenameTokensHelp)
                        filenameTokenButtons
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    /// Tap-to-insert chips so users don't have to remember token spelling.
    /// Appends to the pattern (SwiftUI TextField doesn't expose the caret).
    private var filenameTokenButtons: some View {
        let tokens = ["{name}", "{counter}", "{index}", "{timecode}",
                      "{frame}", "{seconds}", "{date}", "{time}"]
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(stride(from: 0, to: tokens.count, by: 4)), id: \.self) { start in
                HStack(spacing: 6) {
                    ForEach(tokens[start..<min(start + 4, tokens.count)], id: \.self) { token in
                        Button(token) {
                            vm.numbering.templater.pattern += token
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .font(.caption.monospaced())
                    }
                }
            }
        }
        .disabled(!vm.numbering.enabled)
        .padding(.top, 2)
    }

    private var filenameTokensHelp: String {
        """
        Available tokens:
        {name} — source video filename
        {counter} — zero-padded counter (0001, 0002…)
        {index} — un-padded 1-based index
        {timecode} — source frame timecode (00-01-23-15)
        {frame} — absolute source frame number
        {seconds} — source timestamp (00-01-23-456)
        {date} — YYYY-MM-DD at export time
        {time} — HH-MM-SS at export time
        """
    }

    // MARK: - 5b. Format

    private var formatSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionLabel("Format")

            HStack(spacing: 6) {
                ForEach(ExportFormat.allCases) { fmt in
                    Button(fmt.rawValue) { vm.exportFormat = fmt }
                        .buttonStyle(.bordered)
                        .tint(vm.exportFormat == fmt ? .accentColor : .secondary)
                        .controlSize(.small)
                }
            }

            if vm.exportFormat.hasLosslessOption {
                Toggle("Lossless", isOn: $vm.exportLossless)
                    .controlSize(.small)
                    .help("Lossless WebP — visually identical to the source (within ~2%), typically ~55% smaller than PNG. The Quality slider becomes encoding effort: higher = smaller file, slower encode.")
            }

            if vm.exportFormat.supportsCompression {
                // In WebP lossless mode the slider means encoding effort, not
                // quality — so it flips its label AND binds to a separate value
                // (exportEffort) so JPG/HEIC/WebP-lossy quality isn't clobbered.
                let isEffort = vm.exportFormat == .webp && vm.exportLossless
                let value = isEffort ? $vm.exportEffort : $vm.exportQuality
                HStack(spacing: 8) {
                    Text(isEffort ? "Effort" : "Quality")
                        .font(.callout)
                        .foregroundStyle(theme.secondaryText)
                    Slider(value: value, in: 0.1...1.0, step: 0.05)
                        .controlSize(.small)
                    Text("\(Int((value.wrappedValue * 100).rounded()))%")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(theme.secondaryText)
                        .frame(width: 40, alignment: .trailing)
                }
            }
        }
    }

    // MARK: - 6. Export footer

    private var exportFooter: some View {
        VStack(alignment: .leading, spacing: 8) {
            clipFacts

            if vm.metadata != nil && !vm.isRunning {
                let n = vm.previewFrameCount
                Text(vm.tab == .ranges
                     ? "\(n) image file\(n == 1 ? "" : "s") will be exported"
                     : "\(n) frame\(n == 1 ? "" : "s") will be exported")
                    .font(.caption)
                    .foregroundStyle(theme.secondaryText)
            }

            if vm.isRunning, let p = vm.progress {
                ProgressView(value: vm.progressFraction)
                    .progressViewStyle(.linear)
                Text("\(p.completed)/\(p.total) — \(p.lastWritten?.lastPathComponent ?? "")")
                    .font(.caption)
                    .foregroundStyle(theme.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } else if vm.isRunning {
                ProgressView(value: 0)
                    .progressViewStyle(.linear)
            } else if !vm.statusMessage.isEmpty {
                Text(vm.statusMessage)
                    .font(.caption)
                    .foregroundStyle(theme.secondaryText)
                    .lineLimit(3)
                    .accessibilityIdentifier("status-message")
            }

            HStack(spacing: 8) {
                Button("Export") {
                    vm.startExtraction()
                }
                .buttonStyle(FCPButtonStyle(isOn: vm.canExport))
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(!vm.canExport)

                if vm.isRunning {
                    Button("Cancel", role: .destructive) {
                        vm.cancel()
                    }
                    .buttonStyle(FCPButtonStyle())
                    .keyboardShortcut(.cancelAction)
                } else if vm.hasExportToReveal {
                    Button {
                        vm.revealInFinder()
                    } label: {
                        Label("Show in Finder", systemImage: "folder")
                            .labelStyle(.titleAndIcon)
                    }
                    .buttonStyle(FCPButtonStyle())
                    .help("Reveal the exported frames in Finder")
                }

                Spacer()
            }
        }
    }

    /// Standing facts about the loaded MKV clip: its frame index while it builds, and a
    /// cut-short recording (decision §24), which keeps showing while the clip is open.
    @ViewBuilder
    private var clipFacts: some View {
        if let progress = vm.indexedScanProgress {
            Text("Indexing frames… \(Int((progress * 100).rounded(.down)))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(theme.secondaryText)
                .accessibilityIdentifier("index-progress")
        }
        if let notice = vm.clipNotice {
            Label(notice, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
                .help("The file ends before its declared length. Only the pictures before that point can be shown, copied or exported.")
                .accessibilityIdentifier("clip-notice")
        }
    }

    // MARK: - Helpers

    private func sectionLabel(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 10, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(theme.secondaryText)
    }
}
