import Foundation
import AVFoundation
import CoreMedia

enum ExtractionMode { case interval(seconds: Double), intervalFrames(count: Int), timestamps([CMTime]) }
@main struct Probe {
 static func main() async throws {
  for name in ["normal", "lowfps"] {
   let url = URL(fileURLWithPath: "/tmp/stills-timing-review.JpxzZB/\(name).mp4")
   let meta = try await VideoMetadataLoader.load(url)
   print("METADATA", name, meta)
   let asset = AVURLAsset(url: url)
   let generator = AVAssetImageGenerator(asset: asset)
   generator.requestedTimeToleranceBefore = .zero
   generator.requestedTimeToleranceAfter = .zero
   let times = TimeListGenerator.times(for: .interval(seconds: 1), duration: meta.duration, fps: meta.nominalFrameRate)
   print("TIMES", times.map { CMTimeGetSeconds($0) })
   for await result in generator.images(for: times) {
    switch result {
    case let .success(requestedTime: r, image: _, actualTime: a): print("OK", CMTimeGetSeconds(r), CMTimeGetSeconds(a))
    case let .failure(requestedTime: r, error: e): print("FAIL", CMTimeGetSeconds(r), e)
    }
   }
   print("TIMECODE denominator", Int(meta.nominalFrameRate.rounded()))
  }
 }
}
