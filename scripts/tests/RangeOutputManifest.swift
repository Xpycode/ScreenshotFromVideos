import Foundation

/// A numbered movie and the UI settings chosen before export. The checker derives
/// both the filenames and the timestamp text from these inputs.
struct RangeOutputManifest: Codable {
    struct Selection: Codable {
        let first: Int
        let last: Int
    }

    let movie: String
    let timescale: Int32
    let ticks: [Int64]
    let rotation: Int
    let selections: [Selection]
    let interval: Int
    let bottomLeftFontPercent: Double?
    /// A SHA-256 receipt saved from the original output before running the second export.
    let firstExportReceipt: String?
}
