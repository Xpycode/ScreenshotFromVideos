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

@MainActor enum ExtractionPipeline {
 struct Progress: Sendable { let completed: Int; let total: Int; let lastWritten: URL? }
 struct Outcome: Sendable { let written: [URL]; let total: Int; let failedCount: Int; let firstFailure: String? }
 static var pending: [String: CheckedContinuation<Void, Never>] = [:]
 static var cancellationObserved: [String: Bool] = [:]
 static func run(_ request: ExtractionRequest, onProgress: @escaping @MainActor (Progress) -> Void) async throws -> Outcome {
  let key = request.sourceURL.lastPathComponent
  await withCheckedContinuation { pending[key] = $0 }
  cancellationObserved[key] = Task.isCancelled
  try Task.checkCancellation()
  return Outcome(written: [], total: 0, failedCount: 0, firstFailure: nil)
 }
 static func release(_ key: String) { pending.removeValue(forKey: key)!.resume() }
}
@main struct Harness {
 @MainActor static func spin(_ condition: () -> Bool) async {
  for _ in 0..<10000 { if condition() { return }; await Task.yield() }
  fatalError("Timed out waiting for controlled state")
 }
 @MainActor static func main() async {
  let vm = ExtractionViewModel()
  vm.sourceURL = URL(fileURLWithPath: "/tmp/sfv-export-review-20261114/A.mov")
  vm.outputFolder = URL(fileURLWithPath: "/tmp/sfv-export-review-20261114")
  vm.startExtraction()
  await spin { ExtractionPipeline.pending["A.mov"] != nil }
  vm.clear()
  vm.sourceURL = URL(fileURLWithPath: "/tmp/sfv-export-review-20261114/B.mov")
  vm.startExtraction()
  await spin { ExtractionPipeline.pending["B.mov"] != nil }
  precondition(vm.isRunning)
  print("B suspended, before A exits: isRunning=\(vm.isRunning)")
  ExtractionPipeline.release("A.mov")
  await spin { vm.statusMessage.hasPrefix("Cancelled") }
  print("B still suspended, after A exits: isRunning=\(vm.isRunning), status=\(vm.statusMessage)")
  precondition(!vm.isRunning)
  vm.cancel()
  ExtractionPipeline.release("B.mov")
  await spin { ExtractionPipeline.cancellationObserved["B.mov"] != nil }
  print("B cancellation observed after vm.cancel(): \(ExtractionPipeline.cancellationObserved["B.mov"]!)")
  precondition(ExtractionPipeline.cancellationObserved["B.mov"] == false)
  await spin { vm.statusMessage.hasPrefix("Done") }
  let folder = URL(fileURLWithPath: "/tmp/sfv-export-review-20261114/output", isDirectory: true)
  let candidate = folder.appendingPathComponent("../0001.png")
  print("Filename URL: \(candidate.path)")
  print("Resolved filename URL: \(candidate.standardizedFileURL.path)")
  precondition(candidate.standardizedFileURL.deletingLastPathComponent() != folder)
  print("PASS: reproduced stale busy state, lost cancellation handle, and folder escape; no export files written")
 }
}
