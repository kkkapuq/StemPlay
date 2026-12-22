import Accelerate
import AVFoundation

// Read separate WAV handles off the UI actor. The first and last bars can be
// sparse, so sample several parts of long songs instead of relying on the intro.
enum TempoAnalyzer {
    static func estimate(in directory: URL) async throws -> Double {
        let files = try StemFiles.open(directory)
        let drums = files[.drums]!
        let rate = drums.processingFormat.sampleRate
        let window = min(drums.length, Int64(rate * 30))
        let span = drums.length - window
        let starts = span > window ? [span / 5, span / 2, span * 4 / 5] : [span / 2]
        for tracks in [[drums], Stem.allCases.compactMap({ files[$0] })] {
            var estimates: [Double] = []
            for start in starts {
                try Task.checkCancellation()
                let hop = max(1, Int((rate / 200).rounded()))
                let onsets = try envelope(tracks, start: start, frames: window, hop: hop)
                if let bpm = try estimate(onsets, perSecond: rate / Double(hop), usePhrases: tracks.count > 1) {
                    estimates.append(bpm)
                }
            }
            guard !estimates.isEmpty else { continue }
            estimates.sort()
            let center = estimates[estimates.count / 2]
            let consistent = estimates.filter { abs($0 - center) <= 0.025 * center }
            guard consistent.count > starts.count / 2 else { continue }
            let bpm = consistent.reduce(0, +) / Double(consistent.count)
            return (bpm * 10).rounded() / 10
        }
        throw PlaybackError(message: "일정한 박자를 찾지 못해 기본 속도를 유지합니다.")
    }

    private static func envelope(_ files: [AVAudioFile], start: Int64, frames: Int64, hop: Int) throws -> [Float] {
        let count = Int(frames) / hop
        let capacity = 64 * hop
        var energy = [Float](repeating: 0, count: count)
        for file in files {
            file.framePosition = start
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(capacity)) else {
                throw PlaybackError(message: "템포 분석 버퍼를 만들 수 없습니다.")
            }
            for base in stride(from: 0, to: count, by: 64) {
                try Task.checkCancellation()
                let blocks = min(64, count - base)
                try file.read(into: buffer, frameCount: UInt32(blocks * hop))
                guard buffer.frameLength == blocks * hop, let channels = buffer.floatChannelData,
                      buffer.stride == 1 else { throw PlaybackError(message: "템포 분석 중 음원을 읽지 못했습니다.") }
                for i in 0..<blocks {
                    for c in 0..<Int(buffer.format.channelCount) {
                        var rms: Float = 0
                        vDSP_rmsqv(channels[c] + i * hop, 1, &rms, vDSP_Length(hop))
                        energy[base + i] += rms
                    }
                }
            }
        }
        guard let peak = energy.max(), peak > 0.00001 else { return [] }
        var result = [Float](repeating: 0, count: count)
        var previous: Float = 0
        for i in energy.indices {
            let value = sqrt(energy[i] / peak)
            let rise = max(0, value - previous - 0.025)
            previous = 0.6 * previous + 0.4 * value
            // A short triangular window tolerates small variations between beats.
            if rise > 0 {
                for j in max(0, i - 3)...min(count - 1, i + 3) {
                    result[j] += rise * Float(4 - abs(i - j))
                }
            }
        }
        return result
    }

    private static func estimate(_ signal: [Float], perSecond: Double, usePhrases: Bool) throws -> Double? {
        guard perSecond >= 100, signal.count >= Int(perSecond * 4) else { return nil }
        let minLag = Int(floor(perSecond * 60 / Tempo.detectionRange.upperBound))
        let maxLag = Int(ceil(perSecond * 60 / Tempo.detectionRange.lowerBound))
        let mean = signal.reduce(0, +) / Float(signal.count)
        let values = signal.map { $0 - mean }
        var power: Float = 0
        vDSP_svesq(values, 1, &power, vDSP_Length(values.count))
        guard power > 0.001 else { return nil }
        let phraseSearch = usePhrases && signal.count >= Int(perSecond * 10)
        let lastLag = phraseSearch ? 8 * maxLag : 3 * maxLag + 3
        var corr = [Double](repeating: 0, count: lastLag + 1)
        try values.withUnsafeBufferPointer { data in
            let p = data.baseAddress!
            for lag in (minLag - 1)..<corr.count {
                if lag % 64 == 0 { try Task.checkCancellation() }
                var dot: Float = 0
                vDSP_dotpr(p, 1, p + lag, 1, &dot, vDSP_Length(data.count - lag))
                corr[lag] = Double(dot / power)
            }
        }
        // Prefer the earliest strong period over an equally good half-time echo.
        func score(_ lag: Int) -> Double {
            corr[lag] + 0.45 * corr[lag * 2] + 0.25 * corr[lag * 3]
        }
        if let lag = (minLag...maxLag).max(by: { score($0) < score($1) }),
           corr[lag] > 0.18, corr[2 * lag] > 0.10, score(lag) > 0.38 {
            let a = score(lag - 1), b = score(lag), c = score(lag + 1)
            let offset = min(0.5, max(-0.5, (c - a) / max(1e-9, 2 * (2 * b - a - c))))
            let bpm = perSecond * 60 / (Double(lag) + offset)
            if Tempo.detectionRange.contains((bpm * 10).rounded() / 10) { return bpm }
        }

        // A sparse bass/guitar riff may repeat every bar without an attack
        // on every beat. Look for agreement at several multiples of the beat.
        guard phraseSearch else { return nil }
        let weights = [0.5, 0.7, 0.3, 1, 0.2, 0.4, 0.2, 0.8]
        var best = 0.45
        var candidate: Double?
        for tenth in 700...1800 {
            let lag = perSecond * 600 / Double(tenth)
            var strength = 0.0, matches = 0
            for (i, weight) in weights.enumerated() {
                let x = lag * Double(i + 1)
                let bin = Int(x)
                let value = corr[bin] + (x - Double(bin)) * (corr[bin + 1] - corr[bin])
                if value > 0.10 { matches += 1 }
                strength += value * weight
            }
            if matches >= 3 && strength > best {
                candidate = Double(tenth) / 10
                best = strength
            }
        }
        return candidate
    }
}

extension TempoAnalyzer {
    private typealias Attack = (time: Double, weight: Double)

    /// Keep absolute onset times (the tempo autocorrelation alone has no phase).
    /// Sample multiple passages without decoding a whole long song into memory.
    static func beatGrid(in directory: URL, reference: Double?) async throws -> BeatGrid {
        let tempo: Double
        if let reference { tempo = reference }
        else { tempo = try await estimate(in: directory) }
        let files = try StemFiles.open(directory)
        let drums = files[.drums]!
        let rate = drums.processingFormat.sampleRate
        let hop = max(1, Int((rate / 200).rounded()))
        let window = min(drums.length, Int64(rate * 30))
        let count = min(8, Int(drums.length / window))
        let starts = (0..<count).map { Int64($0) * (drums.length - window) / Int64(max(1, count - 1)) }
        func attacks(_ tracks: [AVAudioFile]) throws -> [Attack] {
            var result: [Attack] = []
            for start in starts {
                try Task.checkCancellation()
                let signal = try envelope(tracks, start: start, frames: window, hop: hop)
                guard signal.count > 4, let peak = signal.max(), peak > 0 else { continue }
                for i in signal.indices {
                    let value = signal[i]
                    guard value >= peak * 0.13, i == 0 || value > signal[i-1],
                          i+1 == signal.count || value >= signal[i+1] else { continue }
                    let level = Double(value / peak)
                    result.append((Double(start) + Double(i * hop), level * level))
                }
            }
            return result
        }
        // A nearly silent separated drum stem can contain a few loud leaks.
        // Require repeated *aligned* attacks before trusting its phase.
        let bass = try attacks([files[.bass]!])
        for tracks in [[drums], Stem.allCases.compactMap({ files[$0] })] {
            let hits = try attacks(tracks)
            guard hits.count >= 4 else { continue }
            if let grid = try resolve(hits, bass: bass, tempo: tempo, rate: rate, hop: hop,
                                      refine: reference == nil && drums.length > Int64(20 * rate)) {
                return grid
            }
        }
        throw PlaybackError(message: "일정한 박자 위치를 찾지 못했습니다.")
    }

    private static func resolve(_ hits: [Attack], bass: [Attack], tempo: Double, rate: Double,
                                hop: Int, refine: Bool) throws -> BeatGrid? {
        // Fold the attacks into one period, smoothing across the circular boundary.
        func align(_ bpm: Double) -> (strength: Double, phase: Double) {
            let period = 60 * rate / bpm
            let bins = Int((period / Double(hop)).rounded())
            let radius = max(2, Int(rate * 0.028 / Double(hop)))
            var energy = [Double](repeating: 0, count: bins)
            for hit in hits {
                let center = Int((hit.time / period * Double(bins)).rounded())
                for d in -radius...radius {
                    energy[(center + d + bins) % bins] += hit.weight * Double(radius + 1 - abs(d))
                }
            }
            let i = energy.indices.max { energy[$0] < energy[$1] }!
            return (energy[i] / Double(radius + 1), period * Double(i) / Double(bins))
        }
        var bpm = tempo
        var fit = align(bpm)
        // A small rounding error in BPM can become a whole beat late in a song.
        if refine {
            for step in -20...20 {
                try Task.checkCancellation()
                let value = tempo + Double(step) / 100
                guard Tempo.detectionRange.contains(value) else { continue }
                let candidate = align(value)
                if candidate.strength > fit.strength * 1.005 { bpm = value; fit = candidate }
            }
        }
        let period = rate * 60 / bpm
        let tolerance = rate * 0.045
        var weights = [Double](repeating: 0, count: 4)
        var matched = Set<Int>()
        var first = Int.max
        var correction = 0.0, total = 0.0
        for hit in hits {
            let n = Int(((hit.time - fit.phase) / period).rounded())
            let residual = hit.time - (fit.phase + Double(n) * period)
            guard abs(residual) < tolerance else { continue }
            let weight = hit.weight * (1 - abs(residual) / tolerance)
            weights[BeatGrid.pulse(n)] += weight
            matched.insert(n)
            first = min(first, n)
            correction += residual * weight
            total += weight
        }
        guard matched.count >= 4, total > 0, fit.strength > hits.reduce(0, { $0 + $1.weight }) * 0.08 else {
            return nil
        }
        // Bass attacks help distinguish a downbeat from a loud snare on 2/4.
        for hit in bass {
            let n = Int(((hit.time - fit.phase) / period).rounded())
            if abs(hit.time - (fit.phase + Double(n) * period)) < tolerance {
                weights[BeatGrid.pulse(n)] += 0.55 * hit.weight
            }
        }
        let ranked = weights.indices.sorted { weights[$0] > weights[$1] }
        let uncertain = weights[ranked[0]] < weights[ranked[1]] * 1.12
        let downbeat = uncertain ? first : first + BeatGrid.pulse(ranked[0] - first)
        let origin = fit.phase + Double(downbeat) * period + correction / total
        return BeatGrid(bpm: bpm, origin: max(0, origin.rounded()), firstBeat: first - downbeat, uncertain: uncertain)
    }
}
