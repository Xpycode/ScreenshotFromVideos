import Foundation
import AVFoundation
import CoreMedia

enum ExtractionMode { case interval(seconds: Double), intervalFrames(count: Int), timestamps([CMTime]) }
@main struct Probe {
 static func main() async throws {
  let url = URL(fileURLWithPath: "/Users/sim/Desktop/Screen Recording 2026-11-14 at 01.07.17.mov")
  let meta = try await VideoMetadataLoader.load(url)
  print("METADATA", meta)
  let asset = AVURLAsset(url: url)
  let track = try await asset.loadTracks(withMediaType: .video)[0]
  print("TRACK", try await track.load(.timeRange), "minFrameDuration", try await track.load(.minFrameDuration))
  let reader = try AVAssetReader(asset: asset)
  let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
  reader.add(output)
  reader.startReading()
  var pts: [CMTime] = []
  while let sample = output.copyNextSampleBuffer() { pts.append(CMSampleBufferGetPresentationTimeStamp(sample)) }
  print("SAMPLES", pts.count, "status",reader.status.rawValue)
  pts.sort { CMTimeCompare($0,$1) < 0 }
  let pairs = [(3,4),(3,5),(3,6),(3,7),(4,30),(4,31),(4,32),(4,33),(5,31),(5,32),(5,33),(5,34)]
  let f = Int(meta.nominalFrameRate.rounded())
  let frameIDs = pairs.map { $0.0 * f + $0.1 }
  let targets = pairs.map { String(format:"00:00:%02d:%02d", $0.0, $0.1) }
  var direct: [CMTime] = []
  for (i,frame) in frameIDs.enumerated() {
   let reconstructed = Double(frame)/Double(meta.nominalFrameRate)
   let matching = pts.filter { TimestampFormatter.timecode(from:$0,fps:meta.nominalFrameRate) == targets[i] }
   print("TARGET",targets[i],"frame",frame,"reconstructed",reconstructed,"matching",matching.map { "\($0.value)/\($0.timescale)=\(CMTimeGetSeconds($0))" })
   if let closest = pts.min(by: { abs(CMTimeGetSeconds($0)-reconstructed) < abs(CMTimeGetSeconds($1)-reconstructed) }) { direct.append(closest) }
  }
  let reconstructed = TimeListGenerator.times(for: .timestamps(frameIDs.map { CMTime(seconds:Double($0)/Double(meta.nominalFrameRate),preferredTimescale:600) }), duration:meta.duration, fps:meta.nominalFrameRate)
  _ = TimeListGenerator.times(for:.timestamps(direct),duration:meta.duration,fps:meta.nominalFrameRate)
  for (name,times) in [("production",reconstructed),("pair",Array(reconstructed[2...3])),("duplicateExactRequest",[reconstructed[2],reconstructed[2]])] {
   print("BEGIN",name)
   let g=AVAssetImageGenerator(asset:asset)
   g.requestedTimeToleranceBefore = .zero
   g.requestedTimeToleranceAfter = .zero
   var failed:[CMTime]=[]
   for await result in g.images(for:times) {
    switch result {
    case let .success(requestedTime:r,image:_,actualTime:a): print("OK",name,r.value,r.timescale,CMTimeGetSeconds(r),"actual",a.value,a.timescale,CMTimeGetSeconds(a))
    case let .failure(requestedTime:r,error:e): print("FAIL",name,r.value,r.timescale,CMTimeGetSeconds(r),e); failed.append(r)
    }
   }
   for t in failed {
    let retry=AVAssetImageGenerator(asset:asset)
    retry.requestedTimeToleranceBefore = .zero
    retry.requestedTimeToleranceAfter = .zero
    do { let (_,a)=try await retry.image(at:t); print("RETRY OK",name,CMTimeGetSeconds(t),"actual",CMTimeGetSeconds(a)) }
    catch { print("RETRY FAIL",name,CMTimeGetSeconds(t),error) }
   }
  }
  let single=AVAssetImageGenerator(asset:asset)
  single.requestedTimeToleranceBefore = .zero
  single.requestedTimeToleranceAfter = .zero
  for t in reconstructed {
   do { let (_,a)=try await single.image(at:t); print("SINGLE SAME GENERATOR OK",CMTimeGetSeconds(t),"actual",CMTimeGetSeconds(a)) }
   catch { print("SINGLE SAME GENERATOR FAIL",CMTimeGetSeconds(t),error) }
  }
 }
}
