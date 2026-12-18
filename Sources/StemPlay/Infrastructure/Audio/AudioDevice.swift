import AVFoundation
import CoreAudio

struct AudioDevice: Equatable, Identifiable {
    let id: AudioDeviceID
    let uid: String
    let name: String
    let inputs: Int
    let outputs: Int
    var transport: UInt32 = 0
    var members: [AudioDeviceID] = []
    var primaryUID: String? = nil
    var virtualMembers: Set<AudioDeviceID> = []
    var nominalRate: Double = 0

    var isVirtual: Bool { transport == kAudioDeviceTransportTypeVirtual }
    var isGroup: Bool { transport == kAudioDeviceTransportTypeAggregate || !members.isEmpty }

    var connected: Bool {
        var alive: UInt32 = 0
        return Self.read(id, kAudioDevicePropertyDeviceIsAlive, &alive) && alive != 0
            && Self.string(id, kAudioDevicePropertyDeviceUID) == uid
            && Self.ids(id, kAudioAggregateDevicePropertyActiveSubDeviceList) == members
    }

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
            var transport: UInt32 = 0
            _ = read(id, kAudioDevicePropertyTransportType, &transport)
            let members = ids(id, kAudioAggregateDevicePropertyActiveSubDeviceList)
            var rate: Double = 0
            _ = read(id, kAudioDevicePropertyNominalSampleRate, &rate)
            let virtual = members.filter { member in
                var type: UInt32 = 0
                return read(member, kAudioDevicePropertyTransportType, &type) && type == kAudioDeviceTransportTypeVirtual
            }
            return Self(id: id, uid: uid, name: name,
                        inputs: channels(id, kAudioDevicePropertyScopeInput),
                        outputs: channels(id, kAudioDevicePropertyScopeOutput),
                        transport: transport, members: members,
                        primaryUID: members.isEmpty ? nil : string(id, kAudioAggregateDevicePropertyMainSubDevice),
                        virtualMembers: Set(virtual), nominalRate: rate)
        }
    }

    static func read<T: BitwiseCopyable>(_ id: AudioObjectID, _ key: UInt32, _ value: inout T) -> Bool {
        var address = AudioObjectPropertyAddress(mSelector: key, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr
    }

    static func string(_ id: AudioObjectID, _ key: UInt32) -> String? {
        var value: Unmanaged<CFString>?
        guard read(id, key, &value) else { return nil }
        return value?.takeRetainedValue() as String?
    }

    static func ids(_ id: AudioObjectID, _ key: UInt32) -> [AudioDeviceID] {
        var address = AudioObjectPropertyAddress(mSelector: key, mScope: kAudioObjectPropertyScopeGlobal, mElement: 0)
        var size: UInt32 = 0
        guard AudioObjectHasProperty(id, &address),
              AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return [] }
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

// Keep the output endpoint intact, including macOS multi-output devices.
// The instrument has its own input-only HAL unit and its own channel numbering.
struct AudioRoute: Equatable {
    let output: AudioDevice
    let input: AudioDevice?
    var id: AudioDeviceID { output.id }
    var valid: Bool { output.connected && (input?.connected ?? true) }

    init(output: AudioDevice, input: AudioDevice?) throws {
        guard output.outputs > 0 else { throw PlaybackError(message: "출력 채널이 없습니다.") }
        if let input {
            guard input.inputs > 0 else { throw PlaybackError(message: "입력 채널이 없습니다.") }
            let destinations = Set(output.members + [output.id])
            if (input.isVirtual && destinations.contains(input.id))
                || !destinations.isDisjoint(with: input.virtualMembers) {
                throw PlaybackError(message: """
                ‘\(input.name)’를 선택하면 출력 소리가 다시 입력되어 피드백이 생길 수 있습니다.

                StemPlay의 ‘악기 입력’에서 오디오인터페이스와 악기 채널을 선택하세요. macOS 사운드 설정은 그대로 두세요.
                """)
            }
        }
        self.output = output
        self.input = input
    }

    // HAL buffer size is shared across clients. Never tune a broadcast device,
    // including a physical interface also used by the default multi-output.
    func canTuneBuffer(defaultMembers: [AudioDeviceID]) -> Bool {
        input?.id == output.id && !output.isGroup && !output.isVirtual
            && !defaultMembers.contains(output.id)
    }
}
