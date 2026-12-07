//
//  MKVExportAcceptance.swift
//  Direct-MKV task 4.1, headless. The production view model, the real MKV backend (FFmpeg reader,
//  libmpv player) and the real export pipelines run against the 1.3 fixture run. Every export is
//  judged from the files on disk by the fixture's own marker verifier (`bin/marker-verifier`), never
//  by the app's idea of which picture it wrote.
//
//  WebP: the app links SDWebImageWebPCoder, which a standalone swiftc run cannot. This harness
//  substitutes `MKVExportWebPEncoder` (sRGB conversion, then Homebrew `cwebp`, a fixture-run dependency).
//
//  Usage: MKVExportAcceptance <fixture-run> <evidence-dir>
//

import AppKit
import CoreMedia
import CryptoKit
import Foundation
import Synchronization

// MARK: - Tally

final class Tally: Sendable {
    private let state = Mutex<(checks: Int, failures: Int)>((0, 0))
    func expect(_ condition: Bool, _ label: @autoclosure () -> String) {
        let message = condition ? nil : label()
        state.withLock { state in
            state.checks += 1
            if !condition { state.failures += 1 }
        }
        if let message { print("FAIL \(message)") }
    }
    var totals: (Int, Int) { state.withLock { ($0.checks, $0.failures) } }
}
let tally = Tally()
func expect(_ condition: Bool, _ label: @autoclosure () -> String) { tally.expect(condition, label()) }

// MARK: - Manifest

struct Patch { let name: String; let x, y, w, h: Int; let rgb: [Int]; let tolerance: Int }

struct Fixture {
    let id: String
    let url: URL
    let sha256: String
    let markerTrack: Int
    let pts: [Int64]
    let displayEnd: Int64
    let width: Int
    let height: Int
    let patches: [Patch]
}

func loadManifest(_ run: URL) throws -> [String: Fixture] {
    let data = try Data(contentsOf: run.appendingPathComponent("manifest.json"))
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let fixtures = root["fixtures"] as? [[String: Any]] else { throw CocoaError(.fileReadCorruptFile) }
    var result: [String: Fixture] = [:]
    for fixture in fixtures {
        guard let id = fixture["id"] as? String, let containers = fixture["containers"] as? [String: Any],
              let mkv = containers["mkv"] as? [String: Any], let path = mkv["absolute_path"] as? String,
              let sha = mkv["sha256"] as? String, let selected = mkv["selected_video_index"] as? Int,
              let track = (mkv["video_tracks"] as? [[String: Any]])?.first(where: { $0["index"] as? Int == selected })
        else { continue }
        let display = track["display_size"] as? [Int] ?? [0, 0]
        var patches: [Patch] = []
        if let intended = fixture["intended"] as? [String: Any], let colour = intended["colour"] as? [String: Any] {
            for p in colour["patches"] as? [[String: Any]] ?? [] {
                patches.append(Patch(name: p["name"] as? String ?? "?", x: p["x"] as? Int ?? 0, y: p["y"] as? Int ?? 0,
                                     w: p["w"] as? Int ?? 0, h: p["h"] as? Int ?? 0, rgb: p["rgb"] as? [Int] ?? [],
                                     tolerance: p["tolerance"] as? Int ?? 0))
            }
        }
        result[id] = Fixture(id: id, url: URL(fileURLWithPath: path), sha256: sha,
                             markerTrack: track["marker_track"] as? Int ?? -1,
                             pts: (track["pts"] as? [Int] ?? []).map(Int64.init),
                             displayEnd: Int64(track["display_end_pts"] as? Int ?? -1),
                             width: display[0], height: display[1], patches: patches)
    }
    return result
}

func sha256(_ url: URL) throws -> String {
    SHA256.hash(data: try Data(contentsOf: url)).map { String(format: "%02x", $0) }.joined()
}

// MARK: - Main

@main struct MKVExportAcceptance {
    static func main() async {
        let arguments = CommandLine.arguments
        guard arguments.count == 3 else {
            print("usage: MKVExportAcceptance <fixture-run> <evidence-dir>")
            exit(2)
        }
        let suite = Suite(run: URL(fileURLWithPath: arguments[1], isDirectory: true),
                          evidence: URL(fileURLWithPath: arguments[2], isDirectory: true))
        do {
            try await suite.run()
        } catch {
            expect(false, "suite aborted: \(error)")
        }
        let (checks, failures) = tally.totals
        print("SUMMARY checks=\(checks) failures=\(failures)")
        exit(failures == 0 ? 0 : 1)
    }
}

@MainActor
final class Suite {
    let run: URL
    let evidence: URL
    var fixtures: [String: Fixture] = [:]
    var expectRows: [String] = []
    var patchRows: [String] = []
    var counter = 0

    init(run: URL, evidence: URL) {
        self.run = run
        self.evidence = evidence
    }

    func run() async throws {
        fixtures = try loadManifest(run)
        expect(["A", "B", "F28", "CUT20", "ORIENTED", "SILENT"].allSatisfy { fixtures[$0] != nil }, "manifest lists the readable fixtures (got \(fixtures.keys.sorted()))")
        var before: [String: String] = [:]
        for (id, fixture) in fixtures {
            before[id] = try sha256(fixture.url)
            expect(before[id] == fixture.sha256, "\(id): source matches the manifest SHA-256 before the run")
        }

        try await testF28()
        try await testOffset()
        try await testCut()
        try await testOriented()
        try await testCancellation()
        try await testStaleExport()
        try await testHeldPictureNames()

        for (id, fixture) in fixtures {
            expect(try sha256(fixture.url) == before[id], "\(id): source SHA-256 unchanged after the run")
        }
        try runVerifier()
    }

    // MARK: Helpers

    func makeFolder(_ name: String) throws -> URL {
        counter += 1
        let folder = evidence.appendingPathComponent(String(format: "%02d-%@", counter, name), isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    func until(_ label: String, timeout: Double = 60, _ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        while !condition() {
            if ContinuousClock.now > deadline { expect(false, "timed out: \(label)"); return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    /// A view model on the real MKV backend with a private pasteboard and a pattern that sorts by position.
    func openClip(_ id: String) async -> ExtractionViewModel? {
        guard let fixture = fixtures[id] else { expect(false, "fixture \(id) missing"); return nil }
        let vm = ExtractionViewModel(indexedBackend: MKVBackend(),
                                     pasteboard: NSPasteboard(name: .init("mkv-export-\(UUID().uuidString)")))
        vm.numbering = NumberingSettings(enabled: true,
                                         templater: FilenameTemplater(pattern: "{name}_{counter}_f{frame}", startIndex: 1, zeroPadding: 4))
        vm.overlay = OverlaySettings()
        await vm.load(fixture.url)
        guard await until("\(id) index", { vm.indexedFrameIndex != nil }), let index = vm.indexedFrameIndex else { return nil }
        expect(index.frames.map(\.pts) == fixture.pts && index.displayEnd == fixture.displayEnd,
               "\(id): index PTS and end equal the manifest")
        return vm
    }

    func finish(_ vm: ExtractionViewModel, _ label: String) async {
        _ = await until("\(label) export finished", { !vm.isRunning })
    }

    func files(in folder: URL, ext: String) -> [URL] {
        let all = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return all.filter { $0.pathExtension == ext }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Checks the folder holds exactly `ordinals` (in position order) and queues them for the verifier.
    func check(_ fixture: Fixture, folder: URL, ext: String, ordinals: [Int], label: String,
               frameToken: Bool = true) {
        let found = files(in: folder, ext: ext)
        expect(found.count == ordinals.count, "\(label): \(found.count) files on disk, expected \(ordinals.count)")
        expect(Set(found.map(\.lastPathComponent)).count == found.count, "\(label): names are distinct")
        for (url, ordinal) in zip(found, ordinals) {
            expectRows.append("\(url.path)\t\(fixture.markerTrack)\t\(ordinal)\t\(fixture.width)\t\(fixture.height)\t\(label)")
            if frameToken {
                let name = url.deletingPathExtension().lastPathComponent
                expect(name.hasSuffix("_f" + String(format: "%04d", ordinal)), "\(label): \(name) carries source frame \(ordinal)")
            }
        }
    }

    // MARK: 28 frames, 1 fps

    func testF28() async throws {
        guard let fixture = fixtures["F28"], let vm = await openClip("F28"), let index = vm.indexedFrameIndex else { return }
        expect(index.count == 28, "F28: 28 pictures")
        // Interval every 10 s: 0, 10, 20; the 28 s endpoint adds nothing.
        var folder = try makeFolder("F28-interval-10s")
        vm.setOutputFolder(folder)
        vm.exportFormat = .png
        vm.tab = .interval
        vm.intervalUnit = .seconds
        vm.intervalSeconds = 10
        expect(vm.previewFrameCount == 3 && vm.canExport, "F28: Interval 10 s predicts 3")
        vm.startExtraction()
        await finish(vm, "F28 interval")
        check(fixture, folder: folder, ext: "png", ordinals: [0, 10, 20], label: "F28 every 10 s")
        expect(vm.lastExportedURLs.count == 3 && vm.statusMessage.hasPrefix("Done"), "F28: interval reports 3 written (\(vm.statusMessage))")

        // Every 10 frames: the same pictures.
        folder = try makeFolder("F28-interval-10frames")
        vm.setOutputFolder(folder)
        vm.intervalUnit = .frames
        vm.intervalFrames = 10
        expect(vm.previewFrameCount == 3, "F28: every 10 frames predicts 3")
        vm.startExtraction()
        await finish(vm, "F28 frames")
        check(fixture, folder: folder, ext: "png", ordinals: [0, 10, 20], label: "F28 every 10 frames")

        // Manual: first and last (queued last-first, with a duplicate): 0 and 27, never 28.
        folder = try makeFolder("F28-manual")
        vm.setOutputFolder(folder)
        vm.tab = .manual
        vm.captureFrame(index.frames[27])
        vm.captureFrame(index.frames[0])
        vm.captureFrame(index.frames[27])
        expect(vm.manualCaptures.compactMap { $0.frame?.ordinal } == [0, 27], "F28: queue is deduped and ordered [0, 27]")
        expect(vm.previewFrameCount == 2, "F28: Manual predicts 2")
        vm.startExtraction()
        await finish(vm, "F28 manual")
        check(fixture, folder: folder, ext: "png", ordinals: [0, 27], label: "F28 manual first+last")
        vm.clear()
    }

    // MARK: Offset clip B (pictures at 0.5, 1, 3 s; ends at 4 s)

    func testOffset() async throws {
        guard let fixture = fixtures["B"], let vm = await openClip("B"), let index = vm.indexedFrameIndex else { return }
        expect(index.count == 3, "B: 3 pictures")
        var folder = try makeFolder("B-every-second")
        vm.setOutputFolder(folder)
        vm.exportFormat = .png
        vm.tab = .interval
        vm.intervalUnit = .seconds
        vm.intervalSeconds = 1
        expect(vm.previewFrameCount == 3, "B: every 1 s predicts 3 (gap at 0 and endpoint 4 excluded)")
        vm.startExtraction()
        await finish(vm, "B seconds")
        check(fixture, folder: folder, ext: "png", ordinals: [1, 1, 2], label: "B every 1 s")

        // The default pattern: repeated samples still get distinct names.
        folder = try makeFolder("B-every-second-default-names")
        vm.setOutputFolder(folder)
        vm.numbering = NumberingSettings()
        vm.startExtraction()
        await finish(vm, "B seconds default names")
        check(fixture, folder: folder, ext: "png", ordinals: [1, 1, 2], label: "B every 1 s, default names", frameToken: false)

        folder = try makeFolder("B-every-2nd-frame")
        vm.setOutputFolder(folder)
        vm.numbering = NumberingSettings(enabled: true, templater: FilenameTemplater(pattern: "{name}_{counter}_f{frame}", startIndex: 1, zeroPadding: 4))
        vm.intervalUnit = .frames
        vm.intervalFrames = 2
        expect(vm.previewFrameCount == 2, "B: every 2nd frame predicts 2")
        vm.startExtraction()
        await finish(vm, "B frames")
        check(fixture, folder: folder, ext: "png", ordinals: [0, 2], label: "B every 2nd frame")

        // Overlay and numbering off: source-relative labels, still one file per sample.
        folder = try makeFolder("B-overlay-no-numbering")
        vm.setOutputFolder(folder)
        vm.intervalUnit = .seconds
        vm.overlay = OverlaySettings(enabled: true, position: .bottomLeft, fontPercent: 0.035)
        vm.numbering = NumberingSettings(enabled: false, templater: FilenameTemplater())
        vm.startExtraction()
        await finish(vm, "B overlay")
        let names = files(in: folder, ext: "png").map { $0.deletingPathExtension().lastPathComponent }
        expect(names == ["00-01.000", "00-02.000", "00-03.000"], "B: unnumbered names are the sampled source times (\(names))")
        vm.clear()
    }

    // MARK: Cut at 10: scenes and a marked range

    func testCut() async throws {
        guard let fixture = fixtures["CUT20"], let vm = await openClip("CUT20"), let index = vm.indexedFrameIndex else { return }
        let folder = try makeFolder("CUT20-scenes")
        vm.setOutputFolder(folder)
        vm.exportFormat = .png
        vm.tab = .ranges
        expect(await until("ranges index", { vm.sourceFrameIndex != nil }), "CUT20: range index available")
        expect(vm.indexError == nil, "CUT20: no ranges error for MKV")
        guard let task = vm.detectScenes() else { expect(false, "CUT20: scan starts"); return }
        await task.value
        expect(vm.markedRanges.map(\.bounds) == [0...9, 10...19], "CUT20: scenes 0-9 and 10-19 (got \(vm.markedRanges.map(\.bounds)))")
        vm.selectedRangeIDs = Set(vm.markedRanges.map(\.id))
        vm.rangeIntervalText = "4"
        expect(vm.previewFrameCount == 6 && vm.canExport, "CUT20: predicts 6 files")
        vm.startExtraction()
        await finish(vm, "CUT20 scenes")
        let scene1 = folder.appendingPathComponent("Scene 001", isDirectory: true)
        let scene2 = folder.appendingPathComponent("Scene 002", isDirectory: true)
        check(fixture, folder: scene1, ext: "png", ordinals: [0, 4, 8], label: "CUT20 scene 1", frameToken: false)
        check(fixture, folder: scene2, ext: "png", ordinals: [10, 14, 18], label: "CUT20 scene 2", frameToken: false)
        expect(vm.lastExportedURLs.count == 6, "CUT20: scenes report 6 written (\(vm.statusMessage))")
        vm.clear()

        // A range marked on the playhead, 12 through 18, every 3rd frame, in each format.
        guard let marked = await openClip("CUT20"), let media = marked.indexedFrameIndex else { return }
        marked.tab = .ranges
        guard await until("marked ranges index", { marked.sourceFrameIndex != nil }), let playback = marked.playback else { return }
        func present(_ ordinal: Int) async -> Bool {
            playback.seek(to: media.frames[ordinal])
            return await until("present \(ordinal)", { playback.presentedFrame?.ordinal == ordinal && !playback.isSeeking })
        }
        guard await present(12) else { return }
        marked.markEndpoint(.first)
        guard await present(18) else { return }
        marked.markEndpoint(.last)
        expect(marked.markedRanges.map(\.bounds) == [12...18], "CUT20: marked 12 through 18 from the presented pictures (got \(marked.markedRanges.map(\.bounds)))")
        marked.rangeIntervalText = "3"
        expect(marked.previewFrameCount == 3, "CUT20: range 12-18 step 3 predicts 3")
        for format in ExportFormat.allCases {
            let out = try makeFolder("CUT20-range-\(format.fileExtension)")
            marked.setOutputFolder(out)
            marked.exportFormat = format
            marked.startExtraction()
            await finish(marked, "CUT20 range \(format.rawValue)")
            check(fixture, folder: out.appendingPathComponent("Scene 001", isDirectory: true), ext: format.fileExtension,
                  ordinals: [12, 15, 18], label: "CUT20 range 12-18 step 3 (\(format.rawValue))", frameToken: false)
        }
        _ = index
        marked.clear()
    }

    // MARK: Oriented clip, colours, all four formats

    func testOriented() async throws {
        guard let fixture = fixtures["ORIENTED"], let vm = await openClip("ORIENTED"), let index = vm.indexedFrameIndex else { return }
        expect(fixture.width == 320 && fixture.height == 240 && index.count >= 2, "ORIENTED: 320x240 display, \(index.count) pictures")
        vm.tab = .manual
        vm.captureFrame(index.frames[0])
        vm.captureFrame(index.frames[index.count - 1])
        for format in ExportFormat.allCases {
            let folder = try makeFolder("ORIENTED-\(format.fileExtension)")
            vm.setOutputFolder(folder)
            vm.exportFormat = format
            vm.startExtraction()
            await finish(vm, "ORIENTED \(format.rawValue)")
            expect(vm.previewFrameCount == 2, "ORIENTED \(format.rawValue): predicts 2")
            let ordinals = [0, index.count - 1]
            check(fixture, folder: folder, ext: format.fileExtension, ordinals: ordinals, label: "ORIENTED \(format.rawValue)")
            for (url, ordinal) in zip(files(in: folder, ext: format.fileExtension), ordinals) {
                for patch in fixture.patches {
                    patchRows.append("\(url.path)\tORIENTED \(format.rawValue) #\(ordinal)\t\(patch.name)\t\(patch.x)\t\(patch.y)\t\(patch.w)\t\(patch.h)\t\(patch.rgb[0])\t\(patch.rgb[1])\t\(patch.rgb[2])\t\(patch.tolerance)")
                }
            }
        }
        vm.clear()
    }

    // MARK: Cancellation mid-export

    func testCancellation() async throws {
        guard let fixture = fixtures["SILENT"], let vm = await openClip("SILENT"), let index = vm.indexedFrameIndex else { return }
        let folder = try makeFolder("SILENT-cancel")
        vm.setOutputFolder(folder)
        vm.exportFormat = .webp
        vm.tab = .interval
        vm.intervalUnit = .frames
        vm.intervalFrames = 1
        let total = index.count
        expect(vm.previewFrameCount == total, "SILENT: every frame predicts \(total)")
        vm.startExtraction()
        guard await until("some files written", { (vm.progress?.completed ?? 0) >= 5 }) else { return }
        vm.cancel()
        await finish(vm, "SILENT cancel")
        let onDisk = files(in: folder, ext: "webp")
        expect(onDisk.count >= 5 && onDisk.count < total, "cancel kept \(onDisk.count) completed files of \(total)")
        expect(vm.lastExportedURLs.map(\.path).sorted() == onDisk.map(\.path).sorted(), "cancel reports exactly the files on disk")
        expect(vm.statusMessage.contains("Cancelled") && vm.statusMessage.contains("\(onDisk.count) of \(total) written"),
               "cancel reports actual counts (\(vm.statusMessage))")
        // Completed files are the first N pictures, intact.
        check(fixture, folder: folder, ext: "webp", ordinals: Array(0..<onDisk.count), label: "SILENT cancelled export")
        vm.clear()
    }

    // MARK: A stale export cannot touch a newly opened clip

    func testStaleExport() async throws {
        guard let vm = await openClip("SILENT"), let f28 = fixtures["F28"] else { return }
        let folder = try makeFolder("SILENT-stale")
        vm.setOutputFolder(folder)
        vm.exportFormat = .webp
        vm.tab = .interval
        vm.intervalUnit = .frames
        vm.intervalFrames = 1
        vm.startExtraction()
        guard await until("export running", { (vm.progress?.completed ?? 0) >= 2 }) else { return }
        await vm.load(f28.url)
        let generation = vm.clipGeneration
        try? await Task.sleep(for: .milliseconds(1500))
        expect(vm.clipGeneration == generation && !vm.isRunning, "stale export left the new clip idle")
        expect(!vm.statusMessage.hasPrefix("Cancelled") && !vm.statusMessage.hasPrefix("Done") && vm.lastExportedURLs.isEmpty,
               "stale export reported nothing on the new clip (\(vm.statusMessage))")
        vm.clear()
    }

    // MARK: Held picture: the default names stay distinct and carry the sample time

    func testHeldPictureNames() async throws {
        guard let fixture = fixtures["A"], let vm = await openClip("A"), let index = vm.indexedFrameIndex else { return }
        // Fixture A holds ordinal 12 for 2 s: every 0.5 s samples it four times, then moves on.
        let folder = try makeFolder("A-every-half-second")
        vm.setOutputFolder(folder)
        vm.exportFormat = .png
        vm.tab = .interval
        vm.intervalUnit = .seconds
        vm.intervalSeconds = 0.5
        let expected = OrdinalSelection.everySeconds(MediaRational(numerator: 1, denominator: 2)!, in: index)!.entries.map { $0.frame.ordinal! }
        expect(vm.previewFrameCount == expected.count, "A: every 0.5 s predicts \(expected.count)")
        vm.startExtraction()
        await finish(vm, "A half seconds")
        check(fixture, folder: folder, ext: "png", ordinals: expected, label: "A every 0.5 s")
        expect(expected.filter { $0 == 12 }.count >= 3, "A: the held picture repeats (\(expected))")
        vm.clear()
    }

    // MARK: Verifier

    func runVerifier() throws {
        let verifier = run.appendingPathComponent("bin/marker-verifier")
        func check(_ mode: String, _ rows: [String], _ name: String) throws {
            let tsv = evidence.appendingPathComponent(name)
            try (rows.joined(separator: "\n") + "\n").write(to: tsv, atomically: true, encoding: .utf8)
            let process = Process()
            process.executableURL = verifier
            process.arguments = [mode, tsv.path]
            let log = evidence.appendingPathComponent(name + ".log")
            FileManager.default.createFile(atPath: log.path, contents: nil)
            let handle = try FileHandle(forWritingTo: log)
            process.standardOutput = handle
            process.standardError = handle
            try process.run()
            process.waitUntilExit()
            try handle.close()
            expect(process.terminationStatus == 0, "marker-verifier \(mode): \(rows.count) rows (exit \(process.terminationStatus), see \(log.path))")
            print("VERIFIER \(mode) rows=\(rows.count) exit=\(process.terminationStatus)")
        }
        try check("expect", expectRows, "expect.tsv")
        // Control: the same files claimed to be the neighbouring ordinal must be rejected.
        let shifted = expectRows.map { row -> String in
            var cells = row.components(separatedBy: "\t")
            cells[2] = String((Int(cells[2]) ?? 0) + 1)
            return cells.joined(separator: "\t")
        }
        try check("reject", shifted, "reject-neighbour.tsv")
        try check("patches-expect", patchRows, "patches.tsv")
    }
}
