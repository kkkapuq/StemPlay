import AVFoundation
import CoreAudio

struct AudioDevice: Equatable, Identifiable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let inputs: Int
    let outputs: Int

    static func defaultUID(input: Bool) -> String? {
        let key = input ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        var id = AudioDeviceID()
        guard read(AudioObjectID(kAudioObjectSystemObject), key, &id) else { return nil }
        return string(id, kAudioDevicePropertyDeviceUID)
    }

    static func devices() -> [Self] {
        ids(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDevices).compactMap { id in
            var alive: UInt32 = 0
            guard read(id, kAudioDevicePropertyDeviceIsAlive, &alive), alive != 0,
                  let uid = string(id, kAudioDevicePropertyDeviceUID),
                  !uid.hasPrefix("local.stemplay.route."), !uid.hasPrefix("CADefaultDeviceAggregate"),
                  let name = string(id, kAudioObjectPropertyName) else { return nil }
            return Self(id: id, uid: uid, name: name,
                        inputs: channels(id, kAudioDevicePropertyScopeInput),
                        outputs: channels(id, kAudioDevicePropertyScopeOutput))
        }
    }

    private static func read<T: BitwiseCopyable>(_ id: AudioObjectID, _ key: UInt32, _ value: inout T) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: key, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr
    }

    private static func string(_ id: AudioObjectID, _ key: UInt32) -> String? {
        var value: Unmanaged<CFString>?
        guard read(id, key, &value) else { return nil }
        return value?.takeRetainedValue() as String?
    }

    static func ids(_ id: AudioObjectID, _ key: UInt32) -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(mSelector: key, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
        let stride = MemoryLayout<AudioDeviceID>.stride
        var result = [AudioDeviceID](repeating: 0, count: Int(size) / stride)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &result) == noErr else { return [] }
        return Array(result.prefix(Int(size) / stride))
    }

    private static func channels(_ id: AudioObjectID, _ scope: UInt32) -> Int {
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreamConfiguration,
                                                 mScope: scope, mElement: 0)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let data = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { data.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, data) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(data.assumingMemoryBound(to: AudioBufferList.self))
            .reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}

// macOS AVAudioEngine uses one HAL unit for both directions.
// Put the output first so the stereo mix always reaches its first pair.
final class AudioRoute {
    let output: AudioDevice
    let input: AudioDevice?
    let id: AudioDeviceID
    let inputOffset: Int

    init(output: AudioDevice, input: AudioDevice?) throws {
        self.output = output
        self.input = input
        guard let input, input.id != output.id else {
            id = output.id
            inputOffset = 0
            return
        }
        let spec: [String: Any] = [
            kAudioAggregateDeviceUIDKey: "local.stemplay.route." + UUID().uuidString,
            kAudioAggregateDeviceNameKey: "StemPlay Input + Output",
            kAudioAggregateDeviceIsPrivateKey: 1,
            kAudioAggregateDeviceMainSubDeviceKey: output.uid,
            kAudioAggregateDeviceSubDeviceListKey: [
                [kAudioSubDeviceUIDKey: output.uid],
                [kAudioSubDeviceUIDKey: input.uid, kAudioSubDeviceDriftCompensationKey: 1]
            ]
        ]
        var aggregate = AudioDeviceID()
        let status = AudioHardwareCreateAggregateDevice(spec as CFDictionary, &aggregate)
        guard status == noErr else { throw PlaybackError(message: "입출력 조합을 열 수 없습니다. 같은 장치를 선택하세요. (\(status))") }
        id = aggregate
        inputOffset = output.inputs
    }

    var valid: Bool {
        guard let input, input.id != output.id else { return true }
        return AudioDevice.ids(id, kAudioAggregateDevicePropertyActiveSubDeviceList) == [output.id, input.id]
    }

    deinit {
        if id != output.id { AudioHardwareDestroyAggregateDevice(id) }
    }
}
