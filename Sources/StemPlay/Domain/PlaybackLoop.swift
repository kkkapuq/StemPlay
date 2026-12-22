import Foundation

/// Source frames, independent of the output sample rate and practice speed.
/// Keep the persisted endpoints separate so invalid ranges can be discarded.
struct PlaybackLoop: Codable, Equatable {
    let start: Int64
    let end: Int64

    init(_ range: Range<Int64>) {
        start = range.lowerBound
        end = range.upperBound
    }

    func range(length: Int64) -> Range<Int64>? {
        guard start >= 0, start < end, end <= length else { return nil }
        return start..<end
    }
}

extension BeatGrid {
    func barFrame(_ index: Int, rate: Double) -> Int64 {
        Int64(frame(index * 4, rate: rate).rounded())
    }

    func nearestBar(_ value: Int64, rate: Double) -> Int {
        max(0, Int(((Double(value) - origin) / (4 * period(rate))).rounded()))
    }

    func snappedLoop(_ range: Range<Int64>, rate: Double, length: Int64) -> Range<Int64> {
        var a = nearestBar(range.lowerBound, rate: rate)
        let b = nearestBar(range.upperBound, rate: rate)
        if barFrame(a, rate: rate) >= length { a = max(0, a - 1) }
        let start = max(0, barFrame(a, rate: rate))
        let end = min(length, barFrame(max(b, a + 1), rate: rate))
        return start < end ? start..<end : range
    }

    func stepBar(from frame: Int64, forward: Bool, rate: Double) -> Int64 {
        let bar = nearestBar(frame, rate: rate)
        let closest = barFrame(bar, rate: rate)
        if forward { return closest > frame ? closest : barFrame(bar + 1, rate: rate) }
        return closest < frame ? closest : (bar == 0 ? 0 : barFrame(bar - 1, rate: rate))
    }
}
