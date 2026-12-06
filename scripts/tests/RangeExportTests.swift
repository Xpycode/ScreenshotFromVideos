import AVFoundation
import ImageIO

@main struct RangeExportTests {
    static func main() async {
        do { try await run() }
        catch {
            FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func png(_ url: URL) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ExportCheckError("Unreadable image: \(url.path)")
        }
        return image
    }

    static func ids(_ folder: URL) throws -> [Int] {
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        return try files.sorted { $0.lastPathComponent < $1.lastPathComponent }.map { try exportedFrameID(png($0)) }
    }

    static func run() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let fm = FileManager.default
        var sources: [String: SourceFrameIndex] = [:]
        for fixture in NumberedMovieFixture.all {
            let url = try await fixture.write(in: root)
            let index = try await SourceFrameIndex.build(for: url)
            try checkExport(index.frames.map(\.presentationTime) == fixture.times, "Authored timestamps disagree")
            sources[fixture.name] = index
        }
        let cut = sources["cut"]!
        let variable = sources["variable"]!
        let late = sources["late"]!
        try checkExport(TimestampFormatter.sourceString(from: CMTime(value: 6, timescale: 5)) == "00:01.200",
                        "Exact source milliseconds")
        let slowName = FilenameTemplater(pattern: "{timecode}_{frame}").filename(
            originalName: "slow", index: 0, time: CMTime(seconds: 10, preferredTimescale: 1),
            fps: 0.2, sourceOrdinal: 2)
        try checkExport(slowName == "00-00-10-00_0002", "Sub-one-FPS source timecode and ordinal")
        func request(_ index: SourceFrameIndex, _ ranges: [ClosedRange<Int>], _ step: String,
                     pattern: String = "{counter}_{frame}_{seconds}") throws -> GroupedExtractionRequest {
            let folder = root.appendingPathComponent(UUID().uuidString)
            try fm.createDirectory(at: folder, withIntermediateDirectories: false)
            return GroupedExtractionRequest(plan: try RangeExportPlan(index: index, selectedRanges: ranges, interval: step),
                outputFolder: folder, numbering: NumberingSettings(enabled: true,
                    templater: FilenameTemplater(pattern: pattern, startIndex: 7, zeroPadding: 3)))
        }
        func verify(_ req: GroupedExtractionRequest, _ expected: [[Int]]) async throws {
            let outcome = try await ExtractionPipeline.run(req) { _ in }
            try checkExport(!outcome.wasCancelled && outcome.failedCount == 0 &&
                outcome.written.count == req.plan.fileCount && outcome.total == req.plan.fileCount,
                "Unexpected outcome: \(String(describing: outcome.firstFailure))")
            let folders = try fm.contentsOfDirectory(at: req.outputFolder, includingPropertiesForKeys: nil)
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            try checkExport(folders.map(\.lastPathComponent) == expected.indices.map {
                SceneOutputFolder.defaultLabel(forSceneNumber: $0 + 1)
            }, "Folder names/count")
            for (scene, folder) in folders.enumerated() {
                try checkExport(try ids(folder) == expected[scene], "Exported IDs in \(folder.path)")
                for (offset, frame) in req.plan.groups[scene].entries.enumerated() {
                    let seconds = TimestampFormatter.sourceString(from: frame.frame.presentationTime)
                        .replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: ".", with: "-")
                    let name = String(format: "%03d_%03d_%@.png", offset + 7, frame.frame.ordinal, seconds)
                    try checkExport(fm.fileExists(atPath: folder.appendingPathComponent(name).path), "Missing \(name)")
                }
            }
        }

        let six = try request(cut, [10...19, 0...9], "4")
        try await verify(six, [[0, 4, 8], [10, 14, 18]])
        let repeated = try await ExtractionPipeline.run(six) { _ in }
        try checkExport(Set(repeated.written.map { $0.deletingLastPathComponent().lastPathComponent }) ==
            Set(["Scene 001 (2)", "Scene 002 (2)"]), "Repeat export destinations")
        try await verify(request(cut, [4...12, 0...8], "4"), [[0, 4, 8], [4, 8, 12]])
        try await verify(request(variable, [12...22], "4"), [[12, 16, 20]])
        try await verify(request(variable, [0...25], "1"), [Array(0...25)])
        try await verify(request(late, [0...19], "1"), [Array(0...19)])
        try await verify(request(sources["reordered"]!, [13...40], "4"), [[13, 17, 21, 25, 29, 33, 37]])
        try await verify(request(cut, [10...19], "4"), [[10, 14, 18]])
        try await verify(request(cut, [5...5, 6...8], "999"), [[5], [6]])
        print("PASS six-image export, repeated destinations, overlap, manual ranges, all variable and late frame IDs")

        let unsafe = try request(cut, [0...8], "4", pattern: "../../escaped:/name")
        let safe = try await ExtractionPipeline.run(unsafe) { _ in }
        let expectedFolder = unsafe.outputFolder.appendingPathComponent("Scene 001", isDirectory: true).standardizedFileURL
        try checkExport(safe.written.count == 3 && Set(safe.written).count == 3, "Duplicate safe names")
        for file in safe.written {
            try checkExport(file.standardizedFileURL.deletingLastPathComponent() == expectedFolder, "Name escaped its group")
        }
        for ordinal in [4, 8] {
            try checkExport(safe.written.contains { $0.deletingPathExtension().lastPathComponent.hasSuffix("_\(ordinal)") },
                            "Duplicate name lacks source ordinal")
        }
        let failing = try request(cut, [0...8], "4")
        let failure = try await ExtractionPipeline.run(failing, writeImage: { image, url, format, quality, lossless in
            if try exportedFrameID(image) == 4 {
                try Data("partial".utf8).write(to: url)
                throw ExportCheckError("Simulated disk failure")
            }
            try ImageExportService.writeImage(image, to: url, format: format, quality: quality, lossless: lossless)
        }) { _ in }
        try checkExport(failure.failedCount == 1 && failure.firstFailure?.contains("Simulated disk failure") == true &&
            !failure.wasCancelled && failure.written.count == 2, "Failure accounting")
        try checkExport(try ids(failure.written[0].deletingLastPathComponent()) == [0, 8], "Partial write leaked")
        try checkExport(failure.written.last?.lastPathComponent.hasPrefix("009_008") == true, "Failed write shifted numbers")

        let stopped = try request(cut, [0...19], "4")
        let cancelled = try await Task {
            try await ExtractionPipeline.run(stopped, writeImage: { image, url, format, quality, lossless in
                let id = try exportedFrameID(image)
                if id == 4 { throw ExportCheckError("First failure before cancel") }
                try ImageExportService.writeImage(image, to: url, format: format, quality: quality, lossless: lossless)
                if id == 8 { withUnsafeCurrentTask { $0?.cancel() } }
            }) { _ in }
        }.value
        try checkExport(cancelled.wasCancelled && cancelled.written.count == 2 && cancelled.failedCount == 1 &&
            cancelled.total == 5 && cancelled.firstFailure != nil, "Cancellation accounting")
        try checkExport(try ids(cancelled.written[0].deletingLastPathComponent()) == [0, 8], "Cancelled output on disk")
        print("PASS path containment, duplicate filenames, injected partial write, numbering gaps and cancellation totals")

        try await testRotationAndOverlay(root: root)

        // Replace the disposable clip with a different video after freezing its plan.
        // Frame 1 is half a millisecond after frame 0, between two replacement-frame timestamps.
        let mismatch = try request(variable, [0...1], "1")
        let missingFirst = try request(variable, [1...1], "1")
        try fm.removeItem(at: variable.sourceURL)
        try fm.copyItem(at: cut.sourceURL, to: variable.sourceURL)
        let short = try await ExtractionPipeline.run(mismatch) { _ in }
        try checkExport(short.failedCount == 1 && short.written.count == 1 &&
            short.firstFailure != nil && !short.wasCancelled, "Missing exact PTS must fail")
        try checkExport(try ids(short.written[0].deletingLastPathComponent()) == [0], "Wrote mismatched pixels")
        let first = try await ExtractionPipeline.run(missingFirst) { _ in }
        try checkExport(first.failedCount == 1 && first.written.isEmpty, "A clipped leading sample matched a missing timestamp")
        print("PASS unavailable source PTS counted as a file failure, including at the first requested frame")
    }

    static func testRotationAndOverlay(root: URL) async throws {
        let collection = root.appendingPathComponent("rotated")
        try FileManager.default.createDirectory(at: collection, withIntermediateDirectories: false)
        let rotation = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: CGFloat(NumberedMovieFixture.height), ty: 0)
        let rotated = try await NumberedMovieFixture.all[0].write(in: collection, transform: rotation)
        let index = try await SourceFrameIndex.build(for: rotated)
        let time = index.frames[14].presentationTime
        let plan = try RangeExportPlan(index: index, selectedRanges: [14...14], interval: "1")
        let req = GroupedExtractionRequest(plan: plan, outputFolder: root,
            overlay: OverlaySettings(enabled: true, position: .bottomRight, fontPercent: 0.1))
        let outcome = try await ExtractionPipeline.run(req) { _ in }
        guard let file = outcome.written.first else { throw ExportCheckError("Rotated write failed") }
        let image = try png(file)
        let reference = try await FrameExtractor.generate(from: AVURLAsset(url: rotated), at: time)
        try checkExport(image.width == reference.width && image.height == reference.height &&
            image.width == NumberedMovieFixture.height, "Rotation dimensions")
        let annotated = ImageExportService.applyTextOverlay(reference, text: "00:00.466",
            position: .bottomRight, fontSize: CGFloat(image.height) * 0.1)
        let a = try grayPixels(image, width: image.width, height: image.height)
        let b = try grayPixels(annotated, width: image.width, height: image.height)
        let original = try grayPixels(reference, width: image.width, height: image.height)
        try checkExport(zip(a, b).filter { abs(Int($0) - Int($1)) > 12 }.count < 12, "Rotated/overlay pixels differ")
        try checkExport(zip(a, original).filter { abs(Int($0) - Int($1)) > 30 }.count > 30, "Overlay missing")
        print("PASS preferred rotation and original-time overlay pixels match generator reference")
    }
}
