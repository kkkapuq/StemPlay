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
