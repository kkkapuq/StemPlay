import AVFoundation

/// A separate player shares the transport start and bypasses both time pitch
/// and the recording path. Buffers are synthesized on the control thread.
final class ClickTrack {
    let node = AVAudioPlayerNode()
    private var strong: AVAudioPCMBuffer?
    private var weak: AVAudioPCMBuffer?
    private var lead: AVAudioPCMBuffer?

    func connect(to engine: AVAudioEngine, rate: Double) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        engine.disconnectNodeOutput(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        strong = try sound(format, accent: true)
        weak = try sound(format, accent: false)
        // An empty player can be skipped by the mixer for the entire gap
        // between beats. Let its gain ramp settle before the next attack.
        let count = UInt32(rate * 0.06)
        guard let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count) else {
            throw PlaybackError(message: "클릭 음량 버퍼를 준비하지 못했습니다.")
        }
        silence.frameLength = count
        for side in 0...1 { silence.floatChannelData![side].update(repeating: 0, count: Int(count)) }
        lead = silence
    }

    private func sound(_ format: AVAudioFormat, accent: Bool) throws -> AVAudioPCMBuffer {
        let count = Int(ceil(0.055 * format.sampleRate))
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(count)),
              let data = buffer.floatChannelData else { throw PlaybackError(message: "클릭 음원을 준비하지 못했습니다.") }
        buffer.frameLength = UInt32(count)
        var peak: Float = 0
        var seed: UInt32 = 24
        for i in 0..<count {
            seed = seed &* 1664525 &+ 1013904223
            let t = Double(i) / format.sampleRate
            let phase = 2 * Double.pi * (accent ? 1570 : 1230) * t
            let wood = sin(phase) + 0.43 * sin(1.62 * phase) + 0.14 * sin(0.58 * phase)
            let noise = 0.53 * (Double(seed) / 2147483648 - 1) * exp(-640 * t)
            data[0][i] = Float((1 - exp(-12000 * t)) * (exp(-125 * t) * wood + noise))
            peak = max(peak, abs(data[0][i]))
        }
        for i in 0..<count {
            data[0][i] *= (accent ? 0.42 : 0.28) / peak
            data[1][i] = data[0][i]
        }
        return buffer
    }

    /// Each offset is rounded once from the original anchor, including after
    /// seeks. Never add a rounded beat duration repeatedly.
    func schedule(_ grid: BeatGrid, accent: Bool, from: Int64, until: Int64, speed: Double,
                  elapsed: Int64 = 0, sourceOffset: Int64 = 0) {
        guard let strong, let weak else { return }
        let rate = weak.format.sampleRate
        let first = Int64((Double(sourceOffset) / speed).rounded())
        let duration = Int64((Double(sourceOffset + until - from) / speed).rounded())
        let initial = Double(from) + max(0, Double(elapsed) * speed - Double(sourceOffset))
        let index = Int(floor((initial - grid.origin) / grid.period(rate)))
        var beat = max(grid.firstBeat, index)
        while true {
            // Compare endpoints in the same source-frame domain as snapped
            // handles. A fractional downbeat must not slip across A or B
            // when converting a later pass to a different playback speed.
            let source = Int64(grid.frame(beat, rate: rate).rounded())
            guard source < until else { break }
            if source < from { beat += 1; continue }
            let start = Int64((Double(source - from + sourceOffset) / speed).rounded())
            guard start < duration else { break }
            if start >= max(first, elapsed) {
                if let lead, start - max(first, elapsed) >= Int64(lead.frameLength) {
                    let leadStart = start - elapsed - Int64(lead.frameLength)
                    node.scheduleBuffer(lead, at: AVAudioTime(sampleTime: leadStart, atRate: rate))
                }
                var sound = accent && BeatGrid.pulse(beat) == 0 ? strong : weak
                let remaining = duration - start
                if remaining < Int64(sound.frameLength) {
                    guard let tail = AVAudioPCMBuffer(pcmFormat: sound.format, frameCapacity: UInt32(remaining)) else { break }
                    tail.frameLength = UInt32(remaining)
                    for side in 0...1 {
                        tail.floatChannelData![side].update(from: sound.floatChannelData![side], count: Int(remaining))
                    }
                    sound = tail
                }
                node.scheduleBuffer(sound, at: AVAudioTime(sampleTime: start - elapsed, atRate: rate))
            }
            beat += 1
        }
    }
}
