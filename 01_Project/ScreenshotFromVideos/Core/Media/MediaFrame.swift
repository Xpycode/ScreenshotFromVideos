//
//  MediaFrame.swift
//  ScreenshotFromVideos
//
//  Backend-neutral frame identity. A picture is named by its clip generation, the verified
//  stream, its presentation ordinal and its integer PTS in the stream's rational time base.
//  CMTime appears only as an exact rational bridge (value = pts·num, timescale = den); MKV
//  keys never pass through the 600-tick clock, a nominal frame rate or millisecond dedupe.
//

import CoreMedia
import Foundation

/// Seconds per tick of one stream, as an exact fraction (FFmpeg's AVRational).
/// Compared structurally: 1/1000 and 2/2000 are different time bases, as in the reader.
struct MediaTimeBase: Hashable, Sendable, CustomStringConvertible {
    let numerator: Int32
    let denominator: Int32

    /// Both terms must be positive; the denominator becomes the CMTime timescale.
    init?(numerator: Int32, denominator: Int32) {
        guard numerator > 0, denominator > 0 else { return nil }
        self.numerator = numerator
        self.denominator = denominator
    }

    var description: String { "\(numerator)/\(denominator)" }

    /// Exact CMTime for a tick count (value = ticks·num, timescale = den); nil if the value overflows.
    func time(ticks: Int64) -> CMTime? {
        let (value, overflow) = ticks.multipliedReportingOverflow(by: Int64(numerator))
        return overflow ? nil : CMTime(value: value, timescale: denominator)
    }

    /// Exact clip-clock seconds of a tick count; nil if ticks·num overflows.
    func seconds(ticks: Int64) -> MediaRational? {
        let (value, overflow) = ticks.multipliedReportingOverflow(by: Int64(numerator))
        return overflow ? nil : MediaRational(numerator: value, denominator: Int64(denominator))
    }

    /// The tick count a numeric CMTime (any timescale) names exactly; nil when it is off this grid.
    func ticks(exactly time: CMTime) -> Int64? {
        guard time.isNumeric, time.timescale > 0, time.epoch == 0 else { return nil }
        // ticks = (value / timescale) / (num / den) = value·den / (timescale·num), exactly.
        let dividend = Int128(time.value) * Int128(denominator)
        let divisor = Int128(time.timescale) * Int128(numerator)
        guard dividend % divisor == 0 else { return nil }
        return Int64(exactly: dividend / divisor)
    }
}

/// An exact rational number of seconds on the clip clock. Always reduced, denominator > 0.
struct MediaRational: Hashable, Comparable, Sendable, CustomStringConvertible {
    let numerator: Int64
    let denominator: Int64

    /// Reduces the fraction; nil for a zero denominator or an Int64.min term.
    init?(numerator: Int64, denominator: Int64) {
        guard denominator != 0, numerator != .min, denominator != .min else { return nil }
        let sign: Int64 = denominator < 0 ? -1 : 1
        let divisor = Self.gcd(numerator.magnitude, denominator.magnitude)
        self.numerator = sign * numerator / Int64(divisor)
        self.denominator = sign * denominator / Int64(divisor)
    }

    /// A whole number of seconds.
    init(_ integer: Int64) {
        numerator = integer
        denominator = 1
    }

    /// The exact value of a numeric CMTime (value / timescale).
    init?(_ time: CMTime) {
        guard time.isNumeric, time.timescale > 0, time.epoch == 0 else { return nil }
        self.init(numerator: time.value, denominator: Int64(time.timescale))
    }

    /// The decimal the user most likely typed: the shortest text that round-trips the Double
    /// (0.3 → 3/10, not the binary 0.2999…). nil for non-finite values or more than 18 decimals.
    init?(decimalSeconds value: Double) {
        guard value.isFinite else { return nil }
        let text = String(describing: value).lowercased()
        let parts = text.split(separator: "e", omittingEmptySubsequences: false)
        guard parts.count <= 2, let mantissa = parts.first else { return nil }
        var exponent = 0
        if parts.count == 2 {
            guard let parsed = Int(parts[1]) else { return nil }
            exponent = parsed
        }
        let negative = mantissa.hasPrefix("-")
        let unsigned = negative ? mantissa.dropFirst() : mantissa[...]
        let pieces = unsigned.split(separator: ".", omittingEmptySubsequences: false)
        guard pieces.count <= 2 else { return nil }
        let fraction = pieces.count == 2 ? pieces[1] : ""
        guard let digits = Int64(pieces[0] + fraction) else { return nil }
        exponent -= fraction.count
        var numerator = negative ? -digits : digits
        var denominator: Int64 = 1
        if exponent >= 0 {
            for _ in 0..<exponent {
                let (scaled, overflow) = numerator.multipliedReportingOverflow(by: 10)
                guard !overflow else { return nil }
                numerator = scaled
            }
        } else {
            guard -exponent <= 18 else { return nil }
            for _ in 0..<(-exponent) { denominator *= 10 }
        }
        self.init(numerator: numerator, denominator: denominator)
    }

    var seconds: Double { Double(numerator) / Double(denominator) }

    /// Exact CMTime when the denominator fits a CMTimeScale; nil otherwise (never rounded).
    var cmTime: CMTime? {
        guard let timescale = Int32(exactly: denominator) else { return nil }
        return CMTime(value: numerator, timescale: timescale)
    }

    var description: String { denominator == 1 ? "\(numerator)" : "\(numerator)/\(denominator)" }

    static func < (lhs: Self, rhs: Self) -> Bool {
        // Each product is below 2^126, so Int128 cross-multiplication is exact.
        Int128(lhs.numerator) * Int128(rhs.denominator) < Int128(rhs.numerator) * Int128(lhs.denominator)
    }

    private static func gcd(_ a: UInt64, _ b: UInt64) -> UInt64 {
        var (a, b) = (a, b)
        while b != 0 { (a, b) = (b, a % b) }
        return max(a, 1)
    }
}

/// One source picture. Equality and hashing use every stored field, so the key is
/// (generation, streamIndex, ordinal, pts, timeBase): equal-PTS pictures stay distinct by
/// ordinal, and a pending key (ordinal nil) never equals its resolved form.
struct MediaFrame: Hashable, Sendable, CustomStringConvertible {
    /// Clip generation the key belongs to; keys from another generation are stale.
    let generation: UUID
    /// Verified physical track (FFmpeg stream index for MKV; track position for native).
    let streamIndex: Int
    /// Presentation-order index within the track; nil while the index is still building.
    let ordinal: Int?
    /// Integer presentation timestamp in `timeBase` ticks, on the container timeline (not rebased).
    let pts: Int64
    /// The stream's rational time base.
    let timeBase: MediaTimeBase

    /// nil for a negative ordinal or when pts·num does not fit the CMTime bridge.
    init?(generation: UUID, streamIndex: Int, ordinal: Int?, pts: Int64, timeBase: MediaTimeBase) {
        guard ordinal.map({ $0 >= 0 }) ?? true, timeBase.seconds(ticks: pts) != nil else { return nil }
        self.generation = generation
        self.streamIndex = streamIndex
        self.ordinal = ordinal
        self.pts = pts
        self.timeBase = timeBase
    }

    /// Native bridge: the CMTime's own grid becomes the key (pts = value, time base = 1/timescale).
    /// Equality stays structural, so build native keys from one consistent source (the index).
    init?(generation: UUID, streamIndex: Int, ordinal: Int?, presentationTime time: CMTime) {
        guard time.isNumeric, time.epoch == 0,
              let timeBase = MediaTimeBase(numerator: 1, denominator: time.timescale) else { return nil }
        self.init(generation: generation, streamIndex: streamIndex, ordinal: ordinal, pts: time.value,
                  timeBase: timeBase)
    }

    /// Exact presentation time: value = pts·num, timescale = den. Used only as a rational number.
    var presentationTime: CMTime {
        // Validated at init, so the product cannot overflow.
        CMTime(value: pts * Int64(timeBase.numerator), timescale: timeBase.denominator)
    }

    /// Exact clip-clock position. The clip clock is the source PTS itself (mpv
    /// `rebase-start-time=no`): a leading gap before the first picture stays on the clock.
    var clipTime: MediaRational {
        MediaRational(numerator: pts * Int64(timeBase.numerator), denominator: Int64(timeBase.denominator))!
    }

    /// The same picture with its ordinal filled in (or replaced).
    func withOrdinal(_ ordinal: Int) -> MediaFrame? {
        MediaFrame(generation: generation, streamIndex: streamIndex, ordinal: ordinal, pts: pts, timeBase: timeBase)
    }

    var description: String {
        "frame(stream \(streamIndex), #\(ordinal.map(String.init) ?? "pending"), pts \(pts)@\(timeBase))"
    }
}
