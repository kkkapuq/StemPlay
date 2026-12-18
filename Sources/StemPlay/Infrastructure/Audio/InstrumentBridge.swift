import AVFoundation
import Synchronization

// The input HAL is the only writer. AVAudioSourceNode is the only reader.
// Recording branches before monitoring, so clock correction, underruns and
// gain never change the samples or timestamps sent to disk.
final class InstrumentBridge: @unchecked Sendable {
    let rate: Double
    let channels: Int
    private let selected: Atomic<Int>
    private let capacity = 65536
    private let samples: UnsafeMutablePointer<Float>
    private let written = Atomic<Int>(0)
    private let read = Atomic<Int>(0)
    private let overrun = Atomic<Bool>(false)
    private let quantum: Int
    private let independentClocks: Bool

    // Reader-owned state. The main mixer handles nominal rate conversion.
    private var primed = false
    private var phase = 0.0
    private var correction = 0.0

    init(rate: Double, channels: Int, channel: Int, inputFrames: Int, independentClocks: Bool) {
        self.rate = rate
        self.channels = channels
        selected = Atomic(channel - 1)
        quantum = max(1, min(8192, inputFrames))
        self.independentClocks = independentClocks
        samples = .allocate(capacity: capacity)
        samples.initialize(repeating: 0, count: capacity)
    }

    deinit { samples.deallocate() }

    func select(_ channel: Int) { selected.store(channel - 1, ordering: .releasing) }

    // Only the control thread retains/releases takes. Keep a removed sink
    // alive until the input callback that may have observed it has returned.
    private var active: TakeCapture?
    private var retired: [TakeCapture] = []
    private let sink = Atomic<UnsafeMutableRawPointer?>(nil)
    private let usingSink = Atomic<Bool>(false)

    func beginCapture(channel: Int) throws -> TakeCapture {
        guard active == nil, (1...channels).contains(channel) else {
            throw PlaybackError(message: "녹음 입력 채널을 확인하세요.")
        }
        let take = TakeCapture(rate: rate, channel: channel - 1)
        active = take
        sink.store(Unmanaged.passUnretained(take).toOpaque(), ordering: .sequentiallyConsistent)
        return take
    }

    func endCapture() {
        sink.store(nil, ordering: .sequentiallyConsistent)
        if let active { retired.append(active) }
        active = nil
        if !usingSink.load(ordering: .sequentiallyConsistent) { retired.removeAll() }
    }

    func receive(_ data: UnsafePointer<UnsafeMutablePointer<Float>>, count: Int, host: UInt64, sample: Int64) {
        usingSink.store(true, ordering: .sequentiallyConsistent)
        if let pointer = sink.load(ordering: .sequentiallyConsistent) {
            let take = Unmanaged<TakeCapture>.fromOpaque(pointer).takeUnretainedValue()
            take.push(data[take.channel], count: count, host: host, sample: sample)
        }
        usingSink.store(false, ordering: .sequentiallyConsistent)

        let index = selected.load(ordering: .acquiring)
        let head = written.load(ordering: .relaxed)
        guard index >= 0, index < channels, count > 0 else { return }
        guard head - read.load(ordering: .acquiring) + count <= capacity else {
            overrun.store(true, ordering: .releasing)
            return
        }
        let start = head % capacity
        let first = min(count, capacity - start)
        samples.advanced(by: start).update(from: data[index], count: first)
        if first < count { samples.update(from: data[index] + first, count: count - first) }
        written.store(head + count, ordering: .releasing)
    }

    func render(_ output: UnsafeMutablePointer<Float>, count: Int) {
        guard count > 0 else { return }
        if overrun.exchange(false, ordering: .acquiringAndReleasing) {
            read.store(written.load(ordering: .acquiring), ordering: .releasing)
            primed = false
            phase = 0
            correction = 0
            output.update(repeating: 0, count: count)
            return
        }
        let head = written.load(ordering: .acquiring)
        var tail = read.load(ordering: .relaxed)
        // A slow clock periodically delivers one fewer whole hardware packet.
        // Start with one packet of reserve, then track the midpoint of the
        // one-to-two packet range so that quantization cannot empty the queue.
        let minimum = count + (independentClocks ? quantum : 0)
        let target = minimum + (independentClocks ? quantum / 2 : 0)
        // Drop stale monitoring audio after a suspended output, never overwrite
        // unread samples from the producer or replay the backlog after a seek.
        if head - tail > target + 3 * quantum {
            tail = head - target
            phase = 0
            correction = 0
        }
        let available = head - tail
        if independentClocks {
            // Smooth occupancy across differing callback sizes. Adjust at most
            // 0.1% around the nominal input rate to follow clock drift.
            let error = Double(available - target) / Double(quantum)
            let smoothing = min(1, Double(count) / (rate * 0.25))
            correction += (max(-0.001, min(0.001, error * 0.0008)) - correction) * smoothing
        }
        let step = 1 + correction
        let needed = step == 1 && phase == 0 ? count : Int(phase + Double(count - 1) * step) + 2
        guard available >= needed, primed || available >= minimum else {
            output.update(repeating: 0, count: count)
            primed = false
            phase = 0
            correction = 0
            return
        }
        primed = true
        if step == 1 && phase == 0 {
            let start = tail % capacity
            let first = min(count, capacity - start)
            output.update(from: samples + start, count: first)
            if first < count { (output + first).update(from: samples, count: count - first) }
            tail += count
        } else {
            for i in 0..<count {
                let a = samples[tail % capacity]
                let b = samples[(tail + 1) % capacity]
                output[i] = a + Float(phase) * (b - a)
                phase += step
                tail += Int(phase)
                phase -= floor(phase)
            }
        }
        read.store(tail, ordering: .releasing)
    }

    func makeSource(format: AVAudioFormat) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { [self] _, _, frames, output in
            guard frames > 0, let data = output.pointee.mBuffers.mData else { return noErr }
            render(data.assumingMemoryBound(to: Float.self), count: Int(frames))
            return noErr
        }
    }
}
