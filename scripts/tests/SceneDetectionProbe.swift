import AVFoundation
import Foundation

struct ProbeError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum ProbeTerminal {
    case completed([Int])
    case cancelled
    case failed(String)
}

struct ProbeScan {
    let terminal: ProbeTerminal
    let framesRead: Int
    let seconds: Double

    // A hook can cancel the active decoder or simulate an interrupted output during tests.
    static func scan(index: SourceFrameIndex,
                     next: (AVAssetReaderTrackOutput, AVAssetReader, Int) -> CMSampleBuffer? = { output, _, _ in
                         output.copyNextSampleBuffer()
                     }) async -> Self {
        let start = ContinuousClock.now
        let result = await SceneScan.read(index: index, next: next)
        let terminal: ProbeTerminal
        switch result.outcome {
        case .completed(let scenes): terminal = .completed(scenes.dropFirst().map(\.lowerBound))
        case .cancelled: terminal = .cancelled
        case .failed(let reason): terminal = .failed(reason)
        }
        let elapsed = start.duration(to: .now).components
        return Self(terminal: terminal, framesRead: result.framesRead,
                    seconds: Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18)
    }
}
