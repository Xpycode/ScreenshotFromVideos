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
 static func run(_ request: ExtractionRequest, onProgress: @escaping @MainActor (Progress) -> Void) async throws -> Outcome {
  fatalError("Manual capture test must never start extraction")
 }
}
@main struct ManualCaptureBoundaryTests {
 @MainActor static func main() {
  var failures = 0
  var checks = 0
  func expect(_ condition: Bool, _ label: String) {
   checks += 1
   if !condition { print("FAIL \(label)"); failures += 1 }
  }
  let vm = ExtractionViewModel()
  // Metadata is injected: media loading and AVPlayer startup are outside this headless test.
  vm.metadata = VideoMetadata(duration: 2, width: 64, height: 64, nominalFrameRate: 30)
  vm.tab = .manual
  func t(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 60_000) }
  for time in [t(2), t(2.1), t(1.9999), t(-1), .invalid, .positiveInfinity] {
   vm.captureFrame(at: time)
   expect(vm.manualTimes.isEmpty, "invalid capture must not enter visible list: \(time)")
  }
  expect(!vm.statusMessage.isEmpty, "rejection uses existing status surface")
  for time in [t(1), t(0), t(1), t(1.999)] { vm.captureFrame(at: time) }
  expect(vm.manualTimes == [t(0), t(1), t(1.999)], "sort and exact dedup retain original timestamps")
  expect(vm.previewFrameCount == 3, "preview matches valid queue")
  vm.captureFrame(at: t(1.0005))
  expect(vm.capturedCount == 4, "pre-existing exact capture dedup policy remains")
  expect(vm.previewFrameCount == 3, "pre-existing 1ms export dedup policy remains")
  vm.manualTimes = []
  vm.metadata = VideoMetadata(duration: 8.608333333333333, width: 740, height: 2160, nominalFrameRate: 42.31884)
  let fps: Float = 42.31884
  let pairs = [(3,4),(3,5),(3,6),(3,7),(4,30),(4,31),(4,32),(4,33),(5,31),(5,32),(5,33),(5,34)]
  let requests = pairs.map { CMTime(seconds: Double($0.0 * 42 + $0.1) / Double(fps), preferredTimescale: 600) }
  for time in requests.reversed() { vm.captureFrame(at: time) }
  expect(vm.manualTimes == requests && vm.previewFrameCount == 12, "twelve original captures retain requested labels")
  expect(vm.player == nil, "no AVPlayer startup")
  print("\(failures == 0 ? "PASS" : "FAIL"): \(checks) manual capture checks; \(failures) failures")
  exit(failures == 0 ? 0 : 1)
 }
}
