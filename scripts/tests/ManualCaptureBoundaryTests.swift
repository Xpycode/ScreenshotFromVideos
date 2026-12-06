import Foundation
import CoreMedia
// Compiled against the production view model, Preferences and pipeline; capture never starts extraction.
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
  vm.metadata = VideoMetadata(duration: 2, width: 64, height: 64, nominalFrameRate: 30, minimumFrameDuration: nil, lastNominalFrame: nil)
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
  vm.metadata = VideoMetadata(duration: 8.608333333333333, width: 740, height: 2160, nominalFrameRate: 42.31884, minimumFrameDuration: nil, lastNominalFrame: nil)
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
