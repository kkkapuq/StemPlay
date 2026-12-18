import AVFoundation
import AudioToolbox
import Synchronization

// Dedicated input-only AUHAL. Do not access AVAudioEngine.inputNode: even
// after disconnecting that node its output unit can still require duplex I/O.
final class InstrumentInput {
    private let unit: AudioUnit
    private var reader: Reader?
    private var started = false

    init(device: AudioDevice, output: AudioDevice, channel: Int) throws {
        var description = AudioComponentDescription(componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput, componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0, componentFlagsMask: 0)
        var instance: AudioUnit?
        guard let component = AudioComponentFindNext(nil, &description),
              AudioComponentInstanceNew(component, &instance) == noErr, let instance else {
            throw PlaybackError(message: "오디오 입력 유닛을 열 수 없습니다.")
        }
        unit = instance
        try configure(device, output: output, channel: channel)
    }

    private func check(_ status: OSStatus, _ action: String) throws {
        guard status == noErr else {
            throw PlaybackError(message: "악기 입력 " + action + " 실패 (" + String(status) + ")")
        }
    }

    static func format(rate: Double, channels: UInt32) -> AVAudioFormat? {
        guard rate > 0, channels > 0, channels <= 65535,
              let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels) else { return nil }
        return AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: layout)
    }

    private func configure(_ device: AudioDevice, output: AudioDevice, channel: Int) throws {
        var on: UInt32 = 1, off: UInt32 = 0, id = device.id
        let word = UInt32(MemoryLayout<UInt32>.size)
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &on, word), "활성화")
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &off, word), "출력 분리")
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, word), "장치 연결")

        var hardware = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout.size(ofValue: hardware))
        try check(AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hardware, &size), "형식 조회")
        let rate = hardware.mSampleRate
        guard rate > 0, hardware.mChannelsPerFrame == device.inputs, (1...device.inputs).contains(channel),
              let format = Self.format(rate: rate, channels: hardware.mChannelsPerFrame) else {
            throw PlaybackError(message: "악기 입력 채널 또는 샘플레이트를 확인하세요.")
        }
        var client = format.streamDescription.pointee
        try check(AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &client, size), "형식 설정")
        let frames = HALBufferDevice(id: id).frames ?? 512
        let capacity = max(8192, frames)
        guard capacity <= 65536, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else {
            throw PlaybackError(message: "악기 입력 버퍼를 만들 수 없습니다.")
        }
        buffer.frameLength = capacity
        let bridge = InstrumentBridge(rate: rate, channels: device.inputs, channel: channel, inputFrames: Int(frames),
                                      independentClocks: device.id != output.id && device.uid != output.primaryUID)
        let reader = Reader(unit: unit, buffer: buffer, bridge: bridge)
        self.reader = reader
        var callback = AURenderCallbackStruct(inputProc: { context, flags, time, _, count, _ in
            Unmanaged<Reader>.fromOpaque(context).takeUnretainedValue().render(flags, time, count)
        }, inputProcRefCon: Unmanaged.passUnretained(reader).toOpaque())
        try check(AudioUnitSetProperty(unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global,
                                       0, &callback, UInt32(MemoryLayout.size(ofValue: callback))), "콜백 연결")
        try check(AudioUnitInitialize(unit), "초기화")
    }

    var bridge: InstrumentBridge { reader!.bridge }

    // Polled off the realtime path. Silence is a valid stream, missing
    // timestamps after a driver stops delivering callbacks are not.
    var receiving: Bool {
        guard started, let reader else { return false }
        let last = reader.lastHost.load(ordering: .acquiring)
        let now = mach_absolute_time()
        return now <= last || AVAudioTime.seconds(forHostTime: now - last) < 2
    }

    func start() throws {
        reader?.lastHost.store(mach_absolute_time(), ordering: .releasing)
        try check(AudioOutputUnitStart(unit), "시작")
        started = true
    }

    func stop() {
        if started { AudioOutputUnitStop(unit); started = false }
    }

    deinit {
        stop()
        AudioUnitUninitialize(unit)
        AudioComponentInstanceDispose(unit)
    }

    private final class Reader {
        let unit: AudioUnit
        let buffer: AVAudioPCMBuffer
        let bridge: InstrumentBridge
        let list: UnsafeMutablePointer<AudioBufferList>
        let data: UnsafePointer<UnsafeMutablePointer<Float>>
        let capacity: UInt32
        let lastHost = Atomic<UInt64>(0)

        init(unit: AudioUnit, buffer: AVAudioPCMBuffer, bridge: InstrumentBridge) {
            self.unit = unit
            self.buffer = buffer
            self.bridge = bridge
            list = buffer.mutableAudioBufferList
            data = buffer.floatChannelData!
            capacity = buffer.frameCapacity
        }

        func render(_ flags: UnsafeMutablePointer<AudioUnitRenderActionFlags>,
                    _ timestamp: UnsafePointer<AudioTimeStamp>, _ count: UInt32) -> OSStatus {
            guard count > 0, count <= capacity else { return kAudioUnitErr_TooManyFramesToProcess }
            let buffers = UnsafeMutableAudioBufferListPointer(list)
            for i in 0..<bridge.channels {
                buffers[i].mDataByteSize = count * 4
            }
            let status = AudioUnitRender(unit, flags, timestamp, 1, count, list)
            guard status == noErr else { return status }
            let time = timestamp.pointee
            guard time.mFlags.contains([.hostTimeValid, .sampleTimeValid]) else { return kAudio_ParamError }
            lastHost.store(time.mHostTime, ordering: .releasing)
            bridge.receive(data, count: Int(count), host: time.mHostTime, sample: Int64(time.mSampleTime))
            return noErr
        }
    }
}
