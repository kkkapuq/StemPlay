import AVFoundation
import AudioToolbox
import CoreAudio

struct InputDevice: Equatable {
    let id: AudioDeviceID
    let name: String

    static func current() -> InputDevice? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var device = AudioDeviceID()
        var size = UInt32(MemoryLayout.size(ofValue: device))
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr,
              device != kAudioObjectUnknown else { return nil }
        address.mSelector = kAudioObjectPropertyName
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout.size(ofValue: name))
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr,
              let name else { return nil }
        return InputDevice(id: device, name: name.takeRetainedValue() as String)
    }
}

/// A native matrix mixer routes one physical input to both stereo outputs.
/// All routing changes happen on the control thread.
final class InstrumentMonitor {
    let unit: AVAudioUnit
    let channels: Int

    init(unit: AVAudioUnit, channels: Int) {
        self.unit = unit
        self.channels = channels
    }

    static func makeUnit() async throws -> AVAudioUnit {
        let description = AudioComponentDescription(componentType: kAudioUnitType_Mixer,
            componentSubType: kAudioUnitSubType_MatrixMixer, componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0, componentFlagsMask: 0)
        return try await AVAudioUnit.instantiate(with: description, options: [])
    }

    func enableMeter() {
        var enabled: UInt32 = 1
        AudioUnitSetProperty(unit.audioUnit, kAudioUnitProperty_MeteringMode, kAudioUnitScope_Global,
                             0, &enabled, UInt32(MemoryLayout.size(ofValue: enabled)))
    }

    func inputLevel(channel: Int) -> Float? {
        var db: Float = 0
        let status = AudioUnitGetParameter(unit.audioUnit, kMatrixMixerParam_PreAveragePower,
                                           kAudioUnitScope_Input, UInt32(channel - 1), &db)
        return status == noErr && db.isFinite ? db : nil
    }

    func outputLevel() -> Float? {
        var db: Float = 0
        let status = AudioUnitGetParameter(unit.audioUnit, kMatrixMixerParam_PostAveragePower,
                                           kAudioUnitScope_Output, 0, &db)
        return status == noErr && db.isFinite ? db : nil
    }

    func route(channel: Int, gain: Float) throws {
        guard (1...channels).contains(channel) else { throw PlaybackError(message: "입력 채널을 확인하세요.") }
        func volume(_ scope: AudioUnitScope, _ element: AudioUnitElement, _ value: Float) throws {
            let status = AudioUnitSetParameter(unit.audioUnit, kMatrixMixerParam_Volume, scope, element, value, 0)
            guard status == noErr else { throw PlaybackError(message: "입력 채널 라우팅 실패 (\(status))") }
        }
        try volume(kAudioUnitScope_Global, UInt32.max, 1)
        for side: UInt32 in 0..<2 {
            try volume(kAudioUnitScope_Output, side, 1)
        }
        for index in 0..<channels {
            let source = UInt32(index)
            try volume(kAudioUnitScope_Input, source, 1)
            for side: UInt32 in 0..<2 {
                try volume(kAudioUnitScope_Global, (source << 16) | side, index + 1 == channel ? gain : 0)
            }
        }
    }
}
