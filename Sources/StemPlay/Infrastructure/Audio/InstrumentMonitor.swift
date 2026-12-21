import AVFoundation
import AudioToolbox
import CoreAudio


/// A native matrix mixer routes one physical input to both stereo outputs.
/// All routing changes happen on the control thread.
final class InstrumentMonitor {
    let unit: AVAudioUnit
    let channels: Int

    private let offset: Int
    private let bridge: InstrumentBridge?

    init(unit: AVAudioUnit, channels: Int, offset: Int = 0, bridge: InstrumentBridge? = nil) {
        self.bridge = bridge
        self.offset = offset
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
                                           kAudioUnitScope_Input, UInt32(bridge == nil ? offset + channel - 1 : 0), &db)
        return status == noErr && db.isFinite ? db : nil
    }

    func outputLevel() -> Float? {
        var db: Float = 0
        let status = AudioUnitGetParameter(unit.audioUnit, kMatrixMixerParam_PostAveragePower,
                                           kAudioUnitScope_Output, 0, &db)
        return status == noErr && db.isFinite ? db : nil
    }

    // Both sides carry the same mono signal. Read the post-fader peak hold
    // so short transients between UI refreshes are included.
    func isOutputClipping() -> Bool {
        var peak: Float = 0
        let status = AudioUnitGetParameter(unit.audioUnit, kMatrixMixerParam_PostPeakHoldLevelLinear,
                                           kAudioUnitScope_Output, 0, &peak)
        return status == noErr && peak.isFinite && peak >= 1
    }

    func route(channel: Int, gain: Float, outputVolume: Float = 1) throws {
        guard channel > 0, channel + offset <= (bridge?.channels ?? channels) else { throw PlaybackError(message: "입력 채널을 확인하세요.") }
        bridge?.select(channel)
        let selected = bridge == nil ? channel + offset : 1
        func volume(_ scope: AudioUnitScope, _ element: AudioUnitElement, _ value: Float) throws {
            let status = AudioUnitSetParameter(unit.audioUnit, kMatrixMixerParam_Volume, scope, element, value, 0)
            guard status == noErr else { throw PlaybackError(message: "입력 채널 라우팅 실패 (\(status))") }
        }
        try volume(kAudioUnitScope_Global, UInt32.max, 1)
        for side: UInt32 in 0..<2 {
            try volume(kAudioUnitScope_Output, side, outputVolume)
        }
        for index in 0..<channels {
            let source = UInt32(index)
            try volume(kAudioUnitScope_Input, source, 1)
            for side: UInt32 in 0..<2 {
                try volume(kAudioUnitScope_Global, (source << 16) | side, index + 1 == selected ? gain : 0)
            }
        }
    }
}
