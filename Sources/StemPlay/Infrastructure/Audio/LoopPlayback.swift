import AVFoundation

/// Streams bounded batches of segments. The first pass can start partway
/// through the loop. All subsequent passes cover [A, B), even across a seek.
final class LoopPlayback {
    struct Lane {
        let player: AVAudioPlayerNode
        let file: AVAudioFile
        let position: Int64
        let recordedSpeed: Double

        init(_ player: AVAudioPlayerNode, _ file: AVAudioFile, position: Int64 = 0, speed: Double = 1) {
            self.player = player
            self.file = file
            self.position = position
            recordedSpeed = speed
        }
    }

    let range: Range<Int64>
    private let first: Int64
    private let lanes: [Lane]
    private let speed: Double
    private let rate: Double
    private let click: ClickTrack
    private var grid: BeatGrid?
    private var accent: Bool
    private var clickStart: Int64 = 0
    private let queue = DispatchQueue(label: "StemPlay.loop-scheduling", qos: .userInitiated)
    private var next: Int64 = 0
    private var cancelled = false
    private var size: Int64 { range.upperBound - range.lowerBound }

    init(range: Range<Int64>, from first: Int64, speed: Double, rate: Double,
         lanes: [Lane], click: ClickTrack, grid: BeatGrid?, accent: Bool) {
        self.range = range
        self.first = first
        self.speed = speed
        self.rate = rate
        self.lanes = lanes
        self.click = click
        self.grid = grid
        self.accent = accent
    }

    func position(after sourceFrames: Int64) -> Int64 {
        range.lowerBound + (first - range.lowerBound + sourceFrames) % size
    }

    func prepare() {
        queue.sync {
            for _ in 0..<3 { appendBatch() }
        }
    }

    func cancel() {
        // Drain outstanding control work before any player node is stopped.
        queue.sync { cancelled = true }
    }

    private func appendBatch() {
        guard !cancelled else { return }
        // Refill before the previous two batches run out. Never read the
        // entire selection into memory, including for a whole-song loop.
        let target = next + min(Int64(rate * speed), size * 64)
        repeat {
            let start = position(after: next)
            let end = next + range.upperBound - start
            for (index, lane) in lanes.enumerated() {
                schedule(lane, from: start, at: next, refill: index == 0 && end >= target)
            }
            if let grid {
                click.schedule(grid, accent: accent, from: start, until: range.upperBound,
                               speed: speed, elapsed: clickStart, sourceOffset: next)
            }
            next = end
        } while next < target
    }

    private func schedule(_ lane: Lane, from start: Int64, at offset: Int64, refill: Bool) {
        // Schedule only the intersection with the take. Its player runs at
        // the recorded file rate, upstream of its own time stretcher.
        let fileRate = lane.file.processingFormat.sampleRate
        let factor = fileRate / (rate * lane.recordedSpeed)
        let overlap = max(start, lane.position)
        guard overlap < range.upperBound else { return }
        var read = Int64((Double(overlap - lane.position) * factor).rounded())
        var write = Int64((Double(offset + overlap - start) * factor).rounded())
        let limit = Int64((Double(offset + range.upperBound - start) * factor).rounded())
        var left = min(lane.file.length - read, limit - write)
        while left > 0 {
            let count = min(left, Int64(UInt32.max))
            let time = AVAudioTime(sampleTime: write, atRate: fileRate)
            if refill && left == count {
                lane.player.scheduleSegment(lane.file, startingFrame: read, frameCount: UInt32(count), at: time,
                                            completionCallbackType: .dataRendered) { [weak self] _ in
                    self?.queue.async { [weak self] in self?.appendBatch() }
                }
            } else {
                lane.player.scheduleSegment(lane.file, startingFrame: read, frameCount: UInt32(count),
                                            at: time, completionHandler: nil)
            }
            read += count
            write += count
            left -= count
        }
    }

    // Replacing the grid must not disturb backing, takes or their clocks.
    func replaceClick(_ newGrid: BeatGrid?, accent: Bool, elapsed: Int64, at startTime: AVAudioTime) {
        queue.sync {
            click.node.stop()
            grid = newGrid
            self.accent = accent
            clickStart = elapsed
            guard let grid else { return }
            var offset = Int64((Double(elapsed) * speed).rounded())
            while offset < next {
                let start = position(after: offset)
                click.schedule(grid, accent: accent, from: start, until: range.upperBound,
                               speed: speed, elapsed: elapsed, sourceOffset: offset)
                offset += range.upperBound - start
            }
            click.node.play(at: startTime)
        }
    }
}
