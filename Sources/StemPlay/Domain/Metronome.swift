import Foundation

/// The grid lives in source frames. Beat zero is the downbeat of bar one.
/// Negative beat indices allow a pickup without changing the song origin.
struct BeatGrid: Codable, Equatable {
    var bpm: Double
    var origin: Double
    var firstBeat: Int
    var uncertain: Bool

    init(bpm: Double, origin: Double, firstBeat: Int = 0, uncertain: Bool = false) {
        self.bpm = bpm
        self.origin = origin
        self.firstBeat = firstBeat
        self.uncertain = uncertain
    }

    func period(_ rate: Double) -> Double { rate * 60 / bpm }
    func frame(_ beat: Int, rate: Double) -> Double { origin + Double(beat) * period(rate) }

    func beat(at frame: Int64, rate: Double) -> Int {
        Int(floor((Double(frame) - origin + 0.5) / period(rate)))
    }

    static func pulse(_ beat: Int) -> Int { ((beat % 4) + 4) % 4 }

    func aligning(_ frame: Int64, rate: Double) -> BeatGrid {
        let bar = max(0, ((Double(frame) - origin) / (4 * period(rate))).rounded())
        let start = Double(frame) - bar * 4 * period(rate)
        return BeatGrid(bpm: bpm, origin: start, firstBeat: firstBeat)
    }

    func valid(length: Int64, rate: Double) -> Bool {
        Tempo.detectionRange.contains(bpm) && origin.isFinite && abs(origin) <= Double(length) + 4 * period(rate)
            && (-3...0).contains(firstBeat)
    }
}

struct MetronomeSettings: Codable, Equatable {
    var automatic: BeatGrid?
    var manual: BeatGrid?
    var milliseconds = 0
    var volume: Float = 0.65
    var accent = true

    var adjusted: Bool { manual != nil || milliseconds != 0 }

    func grid(rate: Double) -> BeatGrid? {
        guard var result = manual ?? automatic else { return nil }
        result.origin += Double(milliseconds) * rate / 1000
        return result
    }

    func valid(length: Int64, rate: Double) -> Bool {
        (0...1).contains(volume) && (-2000...2000).contains(milliseconds)
            && automatic?.valid(length: length, rate: rate) != false
            && manual?.valid(length: length, rate: rate) != false
    }
}
