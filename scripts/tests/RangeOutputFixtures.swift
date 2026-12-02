import AVFoundation
import Foundation

/// Check the movie writer's compressed timeline and decoded image IDs against the
/// authored samples before the fixture is used in the GUI.
@main
struct RangeOutputFixtures {
    static func main() async {
        do { try await generate() }
        catch {
            FileHandle.standardError.write(Data("FAIL \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func generate() async throws {
        let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        guard try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty else {
            throw NumberedMovieFixture.FixtureError("The fixture folder must be empty")
        }
        let cut = NumberedMovieFixture.all[0]
        let rotated = NumberedMovieFixture(name: "rotated", ticks: cut.ticks,
            lastDuration: cut.lastDuration, cutAt: cut.cutAt)
        let variable = NumberedMovieFixture.all[2]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        for fixture in [variable, rotated] {
            let rotate = fixture.name == rotated.name
            let transform = rotate ? CGAffineTransform(a: 0, b: 1, c: -1, d: 0,
                tx: CGFloat(NumberedMovieFixture.height), ty: 0) : .identity
            let movie = try await fixture.write(in: root, transform: transform)
            let decoded = try await fixture.readDecoded(at: movie)
            let times = try await fixture.readCompressedTimes(at: movie)
            guard times == fixture.times, decoded.map(\.time) == fixture.times,
                  decoded.map(\.id) == Array(fixture.ticks.indices) else {
                throw NumberedMovieFixture.FixtureError("Timeline or pixel ID mismatch in \(movie.path)")
            }
            let selections: [RangeOutputManifest.Selection] = rotate ? [.init(first: 0, last: 19)] :
                [.init(first: 0, last: 25), .init(first: 8, last: 25)]
            for repeated in rotate ? [false] : [false, true] {
                let manifest = RangeOutputManifest(movie: movie.lastPathComponent,
                    timescale: NumberedMovieFixture.timescale, ticks: fixture.ticks, rotation: rotate ? 90 : 0,
                    selections: selections, interval: 4, bottomLeftFontPercent: rotate ? nil : 8.0,
                    firstExportReceipt: repeated ? "first-export-sha256.json" : nil)
                let filename = fixture.name + (repeated ? "-repeat.json" : ".json")
                try encoder.encode(manifest).write(to: root.appendingPathComponent(filename))
            }
            print("Verified \(movie.path) (\(decoded.count) authored frame IDs and timestamps)")
        }
    }
}
