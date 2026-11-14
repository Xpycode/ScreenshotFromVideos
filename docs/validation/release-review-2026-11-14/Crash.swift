import Foundation
import CoreMedia
@main struct Crash {
 static func main() {
  print(TimestampFormatter.timecode(from: .zero, fps: 0.25))
 }
}
