import Foundation
import CoreMedia
enum OverlayPosition: String { case bottomLeft, bottomRight, topLeft, topRight }
enum Preferences {
 static func outputFolder() -> URL? { nil }
 static func setOutputFolder(_ value: URL?) {}
 static func tab() -> ExtractionTab { .interval }
 static func setTab(_ value: ExtractionTab) {}
 static func intervalUnit() -> IntervalUnit { .seconds }
 static func setIntervalUnit(_ value: IntervalUnit) {}
 static func intervalSeconds() -> Double { 1 }
 static func setIntervalSeconds(_ value: Double) {}
 static func intervalFrames() -> Int { 30 }
 static func setIntervalFrames(_ value: Int) {}
 static func overlay() -> OverlaySettings { .init() }
 static func setOverlay(_ value: OverlaySettings) {}
 static func numbering() -> NumberingSettings { .init() }
 static func setNumbering(_ value: NumberingSettings) {}
 static func exportFormat() -> ExportFormat { .png }
 static func setExportFormat(_ value: ExportFormat) {}
 static func exportQuality() -> Double { 0.85 }
 static func setExportQuality(_ value: Double) {}
 static func exportLossless() -> Bool { false }
 static func setExportLossless(_ value: Bool) {}
 static func exportEffort() -> Double { 0.5 }
 static func setExportEffort(_ value: Double) {}
}

// Controlled metadata failure exercises replacement without AVPlayer startup.
struct VideoMetadata {
 let duration: Double
 let width: Int
 let height: Int
 let nominalFrameRate: Float
}
@MainActor enum VideoMetadataLoader {
 static var pending: [String: CheckedContinuation<VideoMetadata, any Error>] = [:]
 static var arrivals: [String: CheckedContinuation<Void, Never>] = [:]
 static func load(_ url: URL) async throws -> VideoMetadata {
  let key = url.lastPathComponent
  guard key.hasPrefix("async-") else { throw JobFailure.expected }
  return try await withCheckedThrowingContinuation {
   pending[key] = $0
   arrivals.removeValue(forKey: key)?.resume()
  }
 }
 static func started(_ key: String) async {
  if pending[key] != nil { return }
  await withCheckedContinuation { arrivals[key] = $0 }
 }
 static func fail(_ key: String) {
  pending.removeValue(forKey: key)!.resume(throwing: JobFailure.expected)
 }
}

// The real VM is compiled unchanged; preferences, metadata and pipeline are replaced.
// No media/player, defaults, clipboard, Finder, or output files are accessed.
@MainActor enum ExtractionPipeline {
 struct Progress: Sendable { let completed: Int; let total: Int; let lastWritten: URL? }
 struct Outcome: Sendable { let written: [URL]; let total: Int; let failedCount: Int; let firstFailure: String? }
 struct Pending {
  let continuation: CheckedContinuation<Outcome, any Error>
  let progress: @MainActor (Progress) -> Void
 }
 static var pending: [String: Pending] = [:]
 static var arrivals: [String: CheckedContinuation<Void, Never>] = [:]
 static var cancelled: [String: Bool] = [:]
 static var beforeReturn: (@MainActor () -> Void)?
 static func run(_ request: ExtractionRequest, onProgress: @escaping @MainActor (Progress) -> Void) async throws -> Outcome {
  let key = request.sourceURL.lastPathComponent
  do {
   let result: Outcome = try await withCheckedThrowingContinuation {
    pending[key] = Pending(continuation: $0, progress: onProgress)
    arrivals.removeValue(forKey: key)?.resume()
   }
   cancelled[key] = Task.isCancelled
   // Deliberately return success despite cancellation. This models cancellation
   // at the pipeline-to-receiver handoff after its final cancellation check.
   let hook = beforeReturn
   beforeReturn = nil
   hook?()
   return result
  } catch {
   cancelled[key] = Task.isCancelled
   throw error
  }
 }
 static func started(_ key: String) async {
  if pending[key] != nil { return }
  await withCheckedContinuation { arrivals[key] = $0 }
 }
 static func finish(_ key: String, _ result: Result<Outcome, any Error>) {
  pending.removeValue(forKey: key)!.continuation.resume(with: result)
 }
}

enum JobFailure: LocalizedError {
 case expected
 var errorDescription: String? { "Controlled failure" }
}

@main struct ExtractionJobStateTests {
 @MainActor static func main() async {
  var checks = 0
  var failures = 0
  func expect(_ condition: Bool, _ label: String) {
   checks += 1
   if !condition { failures += 1; print("FAIL \(label)") }
  }
  let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString)
  func ready(_ vm: ExtractionViewModel, _ key: String) {
   vm.sourceURL = root.appendingPathComponent(key)
   vm.outputFolder = root
  }
  func success(_ key: String) -> ExtractionPipeline.Outcome {
   .init(written: [root.appendingPathComponent(key + ".png")], total: 1, failedCount: 0, firstFailure: nil)
  }
  // Each terminal path must leave B untouched, including its cancellation handle.
  for kind in ["success", "error", "cancellation"] {
   let vm = ExtractionViewModel()
   let a = "A-" + kind
   let b = "B-" + kind
   ready(vm, a)
   vm.startExtraction()
   let taskA = vm.job!
   await ExtractionPipeline.started(a)
   let oldProgress = ExtractionPipeline.pending[a]!.progress
   vm.cancel()
   vm.clear()
   ready(vm, b)
   vm.startExtraction()
   let taskB = vm.job!
   await ExtractionPipeline.started(b)
   let bURL = root.appendingPathComponent(b + ".png")
   ExtractionPipeline.pending[b]!.progress(.init(completed: 2, total: 5, lastWritten: bURL))
   oldProgress(.init(completed: 99, total: 100, lastWritten: root.appendingPathComponent("stale.png")))
   expect(vm.progress?.completed == 2 && vm.progress?.total == 5 && vm.progress?.lastWritten == bURL, "\(kind): stale progress cannot alter B")
   let result: Result<ExtractionPipeline.Outcome, any Error>
   switch kind {
   case "success": result = .success(success(a))
   case "error": result = .failure(JobFailure.expected)
   default: result = .failure(CancellationError())
   }
   ExtractionPipeline.finish(a, result)
   await taskA.value
   expect(vm.isRunning && vm.statusMessage == "Extracting…", "\(kind): stale completion leaves B busy/status")
   expect(vm.lastError == nil && vm.lastExportedURLs.isEmpty, "\(kind): stale completion leaves B error/URLs")
   expect(vm.progress?.completed == 2, "\(kind): B progress survives completion")
   vm.cancel()
   ExtractionPipeline.pending[b]!.progress(.init(completed: 4, total: 5, lastWritten: nil))
   expect(vm.progress?.completed == 2, "\(kind): queued progress after cancellation is ignored")
   ExtractionPipeline.finish(b, .failure(CancellationError()))
   await taskB.value
   expect(ExtractionPipeline.cancelled[b] == true, "\(kind): successor handle remains cancelable")
   expect(!vm.isRunning && vm.job == nil && vm.statusMessage.hasPrefix("Cancelled"), "\(kind): current cancellation completes normally")
  }
  // Clear also suppresses an old result when there is no successor.
  let cleared = ExtractionViewModel()
  ready(cleared, "cleared")
  cleared.startExtraction()
  let clearedTask = cleared.job!
  await ExtractionPipeline.started("cleared")
  cleared.clear()
  ExtractionPipeline.finish("cleared", .success(success("cleared")))
  await clearedTask.value
  expect(cleared.statusMessage.isEmpty && cleared.lastExportedURLs.isEmpty && !cleared.isRunning && cleared.job == nil, "clear alone invalidates success")

  let replacement = ExtractionViewModel()
  ready(replacement, "before-load")
  replacement.startExtraction()
  let replacedTask = replacement.job!
  await ExtractionPipeline.started("before-load")
  let replacedProgress = ExtractionPipeline.pending["before-load"]!.progress
  await replacement.load(root.appendingPathComponent("replacement.mov"))
  let loadingStatus = replacement.statusMessage
  replacedProgress(.init(completed: 9, total: 10, lastWritten: nil))
  ExtractionPipeline.finish("before-load", .success(success("before-load")))
  await replacedTask.value
  expect(ExtractionPipeline.cancelled["before-load"] == true, "load cancels replaced export")
  expect(replacement.statusMessage == loadingStatus && replacement.lastError == "Controlled failure", "replaced export cannot overwrite loading result")
  expect(!replacement.isRunning && replacement.job == nil && replacement.progress == nil && replacement.lastExportedURLs.isEmpty, "replacement detaches all export state")
  expect(replacement.player == nil, "controlled loading failure never creates player")

  // Hold metadata at an explicit gate to exercise load/export interleaving.
  let loading = ExtractionViewModel()
  ready(loading, "retained-source")
  expect(loading.canExport, "loaded source initially exportable")
  let loadingTask = Task { await loading.load(root.appendingPathComponent("async-block-export")) }
  await VideoMetadataLoader.started("async-block-export")
  expect(!loading.canExport, "pending replacement disables export")
  loading.startExtraction()
  expect(loading.job == nil && !loading.isRunning, "pending replacement rejects direct start")
  // Drain an unexpected launch too, so a regression fails without leaking tasks.
  if let unexpected = loading.job {
   await ExtractionPipeline.started("retained-source")
   ExtractionPipeline.finish("retained-source", .failure(JobFailure.expected))
   await unexpected.value
  }
  VideoMetadataLoader.fail("async-block-export")
  await loadingTask.value
  expect(loading.canExport && loading.statusMessage.hasPrefix("Failed to load:"), "current failed load releases export gate")

  let clearedLoad = Task { await loading.load(root.appendingPathComponent("async-cleared")) }
  await VideoMetadataLoader.started("async-cleared")
  loading.clear()
  ready(loading, "after-load-clear")
  loading.startExtraction()
  let afterClear = loading.job!
  await ExtractionPipeline.started("after-load-clear")
  VideoMetadataLoader.fail("async-cleared")
  await clearedLoad.value
  expect(loading.isRunning && loading.statusMessage == "Extracting…" && loading.lastError == nil, "cleared load cannot alter successor export")
  loading.cancel()
  ExtractionPipeline.finish("after-load-clear", .failure(CancellationError()))
  await afterClear.value
  expect(ExtractionPipeline.cancelled["after-load-clear"] == true, "cleared load preserves successor cancellation")

  let olderLoad = Task { await loading.load(root.appendingPathComponent("async-older")) }
  await VideoMetadataLoader.started("async-older")
  let newerLoad = Task { await loading.load(root.appendingPathComponent("async-newer")) }
  await VideoMetadataLoader.started("async-newer")
  VideoMetadataLoader.fail("async-older")
  await olderLoad.value
  expect(loading.statusMessage == "Loading…" && loading.lastError == nil && !loading.canExport, "old load cannot publish or release newer load gate")
  VideoMetadataLoader.fail("async-newer")
  await newerLoad.value
  expect(loading.statusMessage.hasPrefix("Failed to load:") && loading.canExport, "latest load owns result and releases gate")
  expect(loading.player == nil && VideoMetadataLoader.pending.isEmpty && VideoMetadataLoader.arrivals.isEmpty, "load tests drain continuations without player startup")

  // Rapid repeated clear/start with every obsolete pipeline held at its gate.
  let rapid = ExtractionViewModel()
  var obsolete: [Task<Void, Never>] = []
  for i in 0..<20 {
   ready(rapid, "rapid-\(i)")
   rapid.startExtraction()
   obsolete.append(rapid.job!)
   await ExtractionPipeline.started("rapid-\(i)")
   rapid.clear()
  }
  ready(rapid, "rapid-current")
  rapid.startExtraction()
  let current = rapid.job!
  await ExtractionPipeline.started("rapid-current")
  // Release every suspended old task and await its exact completion.
  for i in 0..<20 {
   ExtractionPipeline.finish("rapid-\(i)", .success(success("obsolete")))
   await obsolete[i].value
  }
  expect(rapid.isRunning && rapid.statusMessage == "Extracting…" && rapid.lastExportedURLs.isEmpty, "rapid clear/start preserves latest job")
  rapid.cancel()
  ExtractionPipeline.finish("rapid-current", .failure(CancellationError()))
  await current.value
  expect(ExtractionPipeline.cancelled["rapid-current"] == true, "rapid successor remains cancelable")

  for kind in ["normal-success", "normal-error", "partial", "total-failure", "late-cancel"] {
   let vm = ExtractionViewModel()
   ready(vm, kind)
   vm.startExtraction()
   let task = vm.job!
   await ExtractionPipeline.started(kind)
   switch kind {
   case "normal-error": ExtractionPipeline.finish(kind, .failure(JobFailure.expected))
   case "partial": ExtractionPipeline.finish(kind, .success(.init(written: success(kind).written, total: 2, failedCount: 1, firstFailure: "decode")))
   case "total-failure": ExtractionPipeline.finish(kind, .success(.init(written: [], total: 2, failedCount: 2, firstFailure: "decode")))
   default:
    if kind == "late-cancel" { ExtractionPipeline.beforeReturn = { vm.cancel() } }
    ExtractionPipeline.finish(kind, .success(success(kind)))
   }
   await task.value
   expect(!vm.isRunning && vm.job == nil, "\(kind): terminal state clears own handle")
   switch kind {
   case "normal-error": expect(vm.lastError == "Controlled failure" && vm.statusMessage == "Failed: Controlled failure", "current error reported")
   case "late-cancel": expect(vm.statusMessage.hasPrefix("Cancelled") && vm.lastExportedURLs.isEmpty && vm.lastError == nil, "receiver rejects success cancelled at handoff")
   case "partial": expect(vm.statusMessage.contains("1 of 2") && vm.lastExportedURLs == success(kind).written, "partial outcome preserved")
   case "total-failure": expect(vm.statusMessage.hasPrefix("Failed:") && vm.lastError != nil, "total failure preserved")
   default: expect(vm.statusMessage == "Done — wrote 1 PNG" && vm.lastExportedURLs == success(kind).written, "normal success publishes URLs/status")
   }
   expect(vm.player == nil, "\(kind): no player created")
  }
  expect(ExtractionPipeline.pending.isEmpty && ExtractionPipeline.arrivals.isEmpty, "all controlled continuations drained")
  print("\(failures == 0 ? "PASS" : "FAIL"): \(checks) extraction job state checks; \(failures) failures")
  exit(failures == 0 ? 0 : 1)
 }
}
