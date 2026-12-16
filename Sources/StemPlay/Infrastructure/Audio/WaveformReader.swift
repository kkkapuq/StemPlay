import Accelerate
import AVFoundation

struct SongWaveforms {
    let backing: [Float]
    let tracks: [Stem: [Float]]
}

// Use independent file handles on the cooperative executor. Playback never waits
// for analysis, and neither the full song nor the summed audio is kept in memory.
enum WaveformReader {
    static func song(_ directory: URL) async throws -> SongWaveforms {
        let files = try StemFiles.open(directory)
        let peaks = try read(Stem.allCases.map { files[$0]! })
        return SongWaveforms(backing: peaks.last!, tracks: Dictionary(uniqueKeysWithValues: zip(Stem.allCases, peaks)))
    }

    static func take(_ url: URL) async throws -> [Float] {
        try read([AVAudioFile(forReading: url)])[0]
    }

    private static func read(_ files: [AVAudioFile]) throws -> [[Float]] {
        let length = files[0].length
        let stride = max(1, Int((length + 4095) / 4096))
        let capacity = AVAudioFrameCount(max(1, 32768 / stride) * stride)
        let buffers = try files.map { file in
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: capacity)
            else { throw PlaybackError(message: "파형 버퍼를 만들 수 없습니다.") }
            return buffer
        }
        let sum = files.count > 1
        var left = [Float](repeating: 0, count: Int(capacity))
        var right = left
        var peaks = [[Float]](repeating: [], count: files.count + (sum ? 1 : 0))

        func append(_ a: UnsafePointer<Float>, _ b: UnsafePointer<Float>, count: Int, track: Int) {
            var offset = 0
            while offset < count {
                let n = vDSP_Length(min(stride, count - offset))
                var l: Float = 0, r: Float = 0
                vDSP_maxmgv(a + offset, 1, &l, n)
                vDSP_maxmgv(b + offset, 1, &r, n)
                peaks[track].append(max(l, r))
                offset += stride
            }
        }

        var remaining = length
        while remaining > 0 {
            try Task.checkCancellation()
            let count = min(Int(remaining), Int(capacity))
            let n = vDSP_Length(count)
            if sum {
                vDSP_vclr(&left, 1, n)
                vDSP_vclr(&right, 1, n)
            }
            for (index, file) in files.enumerated() {
                let buffer = buffers[index]
                try fill(buffer, from: file, count: AVAudioFrameCount(count))
                guard let data = buffer.floatChannelData, buffer.stride == 1
                else { throw PlaybackError(message: "파형 데이터를 읽을 수 없습니다.") }
                let a = data[0], b = data[buffer.format.channelCount == 1 ? 0 : 1]
                append(a, b, count: count, track: index)
                if sum {
                    left.withUnsafeMutableBufferPointer { vDSP_vadd(a, 1, $0.baseAddress!, 1, $0.baseAddress!, 1, n) }
                    right.withUnsafeMutableBufferPointer { vDSP_vadd(b, 1, $0.baseAddress!, 1, $0.baseAddress!, 1, n) }
                }
            }
            if sum { append(left, right, count: count, track: files.count) }
            remaining -= Int64(count)
        }
        return peaks
    }

    // AVAudioFile can return a partial block even before EOF (notably mono WAV).
    // Complete the block so the channels and files share the same peak boundaries.
    private static func fill(_ buffer: AVAudioPCMBuffer, from file: AVAudioFile, count: AVAudioFrameCount) throws {
        try file.read(into: buffer, frameCount: count)
        while buffer.frameLength < count {
            let missing = count - buffer.frameLength
            guard let tail = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: missing),
                  let source = tail.floatChannelData, let target = buffer.floatChannelData else {
                throw PlaybackError(message: "파형 버퍼를 만들 수 없습니다.")
            }
            try file.read(into: tail, frameCount: missing)
            guard tail.frameLength > 0 else { throw PlaybackError(message: "파형 데이터를 읽을 수 없습니다.") }
            for channel in 0..<Int(buffer.format.channelCount) {
                (target[channel] + Int(buffer.frameLength)).update(from: source[channel], count: Int(tail.frameLength))
            }
            buffer.frameLength += tail.frameLength
        }
    }
}
