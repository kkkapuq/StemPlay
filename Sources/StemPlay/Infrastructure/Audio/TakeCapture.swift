import AVFoundation
import Synchronization

// One hardware producer and one disk consumer. A full queue invalidates the take
// rather than silently moving later samples earlier in the song.
final class TakeCapture: @unchecked Sendable {
    private final class Block {
        let samples = UnsafeMutablePointer<Float>.allocate(capacity: 8192)
        var count = 0
        var host: UInt64 = 0
        var sample: Int64 = 0
        deinit { samples.deallocate() }
    }
    private let blocks = (0..<32).map { _ in Block() }
    private let written = Atomic<Int>(0)
    private let read = Atomic<Int>(0)
    private let failed = Atomic<Bool>(false)
    private let end = Atomic<UInt64>(0)
    let rate: Double
    let channel: Int

    init(rate: Double, channel: Int) {
        self.rate = rate
        self.channel = channel
    }

    func push(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        guard time.isHostTimeValid, time.isSampleTimeValid, time.sampleRate == rate,
              let data = buffer.floatChannelData, channel >= 0, channel < buffer.format.channelCount,
              buffer.stride == 1 else {
            failed.store(true, ordering: .releasing)
            return
        }
        push(data[channel], count: Int(buffer.frameLength), host: time.hostTime, sample: time.sampleTime)
    }

    func push(_ samples: UnsafePointer<Float>, count: Int, host: UInt64, sample: Int64) {
        var offset = 0
        while offset < count {
            let index = written.load(ordering: .relaxed)
            guard index - read.load(ordering: .acquiring) < blocks.count else {
                failed.store(true, ordering: .releasing)
                return
            }
            let block = blocks[index % blocks.count]
            block.count = min(8192, count - offset)
            block.host = offset == 0 ? host : host + AVAudioTime.hostTime(forSeconds: Double(offset) / rate)
            block.sample = sample + Int64(offset)
            block.samples.update(from: samples + offset, count: block.count)
            written.store(index + 1, ordering: .releasing)
            offset += block.count
        }
    }

    func finish(at host: UInt64) { end.store(host, ordering: .releasing) }

    // The first input timestamp and the backing's scheduled start share mach time.
    // Thereafter use contiguous device sample positions, not UI timer ticks.
    func write(to url: URL, start: UInt64, maxFrames: Int64) async throws -> Int64 {
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        var settings = format.settings
        settings[AVLinearPCMIsNonInterleaved] = false
        let file = try AVAudioFile(forWriting: url, settings: settings)
        defer { file.close() }
        let mono = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192)!
        var expected: Int64?
        var frame: Int64 = 0
        var first: Int64?
        var deadline = ContinuousClock.now + .seconds(2)
        func relative(_ time: UInt64) -> Int64 {
            let ticks = max(time, start) - min(time, start)
            let frames = Int64((AVAudioTime.seconds(forHostTime: ticks) * rate).rounded())
            return time < start ? -frames : frames
        }
        while true {
            try Task.checkCancellation()
            let stop = end.load(ordering: .acquiring)
            let limit = stop == 0 ? maxFrames : min(maxFrames, relative(stop))
            if failed.load(ordering: .acquiring) {
                throw PlaybackError(message: "입력 버퍼 또는 시간 정보 오류로 녹음을 중단했습니다.")
            }
            if frame >= limit && stop != 0 { break }
            let index = read.load(ordering: .relaxed)
            if index == written.load(ordering: .acquiring) {
                guard ContinuousClock.now < deadline else {
                    throw PlaybackError(message: "녹음 입력이 중단되었습니다.")
                }
                try await Task.sleep(for: .milliseconds(8))
                continue
            }
            let block = blocks[index % blocks.count]
            if let expected {
                guard expected == block.sample else { throw PlaybackError(message: "입력 신호가 끊겨 녹음을 중단했습니다.") }
            } else {
                frame = relative(block.host)
            }
            expected = block.sample + Int64(block.count)
            let lower = max(0, frame)
            let upper = min(limit, frame + Int64(block.count))
            if upper > lower {
                first = first ?? lower
                mono.frameLength = UInt32(upper - lower)
                mono.floatChannelData![0].update(from: block.samples + Int(lower - frame), count: Int(upper - lower))
                try file.write(from: mono)
            }
            frame += Int64(block.count)
            read.store(index + 1, ordering: .releasing)
            deadline = ContinuousClock.now + .seconds(2)
        }
        guard let first else { throw PlaybackError(message: "녹음된 입력이 없습니다.") }
        return first
    }
}
