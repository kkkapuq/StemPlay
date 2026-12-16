import CoreAudio
import Foundation

protocol BufferDevice {
    var frames: UInt32? { get }
    var range: AudioValueRange? { get }
    func setFrames(_ value: UInt32) -> Bool
}

struct HALBufferDevice: BufferDevice {
    let id: AudioDeviceID
    private let uid: String?

    init(id: AudioDeviceID) {
        self.id = id
        uid = AudioDevice.string(id, kAudioDevicePropertyDeviceUID)
    }

    private var connected: Bool {
        var alive: UInt32 = 0
        return uid != nil && uid == AudioDevice.string(id, kAudioDevicePropertyDeviceUID)
            && AudioDevice.read(id, kAudioDevicePropertyDeviceIsAlive, &alive) && alive != 0
    }

    var frames: UInt32? {
        var value: UInt32 = 0
        guard connected, AudioDevice.read(id, kAudioDevicePropertyBufferFrameSize, &value),
              value > 0 else { return nil }
        return value
    }

    var range: AudioValueRange? {
        var value = AudioValueRange()
        return AudioDevice.read(id, kAudioDevicePropertyBufferFrameSizeRange, &value) ? value : nil
    }

    func setFrames(_ value: UInt32) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyBufferFrameSize,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var frames = value
        return connected && AudioObjectSetPropertyData(id, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &frames) == noErr
    }

    var nominalRate: Double? {
        var rate = 0.0
        return connected && AudioDevice.read(id, kAudioDevicePropertyNominalSampleRate, &rate) && rate > 0 ? rate : nil
    }

    func logRunning() {
        NSLog("StemPlay monitor device=\(id) Hz=\(nominalRate.map { String($0) } ?? "unknown") frames=\(frames.map(String.init) ?? "unknown")")
    }
}

final class MonitorBuffer {
    private let device: BufferDevice
    private var change: (original: UInt32, applied: UInt32)?

    init(_ device: BufferDevice) { self.device = device }

    @MainActor func request() async throws {
        guard let original = device.frames, let range = device.range else { return }
        for target: UInt32 in [128, 256, 512] {
            guard range.mMinimum <= Double(target), Double(target) <= range.mMaximum else { continue }
            guard device.frames == original, original != target else { return }
            guard device.setFrames(target) else { continue }
            change = (original, target)
            // HAL may acknowledge a write before publishing the new size.
            try await Task.sleep(for: .milliseconds(100))
            guard let actual = device.frames else { return }
            if actual == target { return }
            // A driver may leave the old setting or choose a different valid size.
            if actual != original {
                change = nil
                NSLog("StemPlay buffer requested=\(target) actual=\(actual), retaining current value")
                return
            }
        }
    }

    @discardableResult
    func restore() -> Bool {
        guard let change else { return false }
        self.change = nil
        guard let current = device.frames else {
            NSLog("StemPlay buffer unavailable, cannot restore")
            return false
        }
        guard current == change.applied else {
            NSLog("StemPlay buffer changed externally or unapplied, skipping restore")
            return false
        }
        let restored = device.setFrames(change.original) && device.frames == change.original
        NSLog("StemPlay buffer restore=\(change.original) verified=\(restored)")
        return restored
    }
}
