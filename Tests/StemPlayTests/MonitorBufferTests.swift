import CoreAudio

private final class FakeBuffer: BufferDevice {
    var frames: UInt32? = 1024
    var range: AudioValueRange? = AudioValueRange(mMinimum: 32, mMaximum: 2048)
    var rejected: Set<UInt32> = []
    var writes: [UInt32] = []
    var unchanged = false

    func setFrames(_ value: UInt32) -> Bool {
        writes.append(value)
        guard !rejected.contains(value) else { return false }
        if !unchanged { frames = value }
        return true
    }
}

@MainActor func checkMonitorBuffer() async throws {
    let targets: [UInt32] = [128, 256, 512]
    for count in 0...3 {
        let device = FakeBuffer()
        device.rejected = Set(targets.prefix(count))
        let buffer = MonitorBuffer(device)
        try await buffer.request()
        precondition(device.writes == Array(targets.prefix(count + 1)))
        precondition(device.frames == (targets + [1024])[count])
        precondition(buffer.restore() == (count < 3))
        precondition(device.frames == 1024)
    }
    let device = FakeBuffer()
    device.range?.mMinimum = 200
    let buffer = MonitorBuffer(device)
    try await buffer.request()
    precondition(device.writes == [256])
    device.frames = 384
    precondition(!buffer.restore() && device.frames == 384)
    try await buffer.request()
    device.frames = nil
    precondition(!buffer.restore() && device.writes == [256, 256])
    device.frames = 512
    device.unchanged = true
    try await buffer.request()
    precondition(device.writes == [256, 256, 256] && !buffer.restore())
    device.range = nil
    try await buffer.request()
    precondition(device.writes.count == 3)
    print("PASS: monitor buffer preference, range, fallback, readback, restoration, external change and disconnect")
}
