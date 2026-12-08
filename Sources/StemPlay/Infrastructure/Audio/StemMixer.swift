import AVFoundation
import CoreAudio
import AudioToolbox

enum Stem: String, CaseIterable {
    case vocals, drums, bass, guitar, piano, other
}

struct PlaybackError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

final class StemMixer {
    let engine = AVAudioEngine()
    private var nodes: [Stem: AVAudioPlayerNode] = [:]
    private var files: [Stem: AVAudioFile] = [:]

    init() {
        for stem in Stem.allCases {
            let node = AVAudioPlayerNode()
            nodes[stem] = node
            engine.attach(node)
        }
        engine.mainMixerNode.outputVolume = 0.25
    }

    func load(_ directory: URL) throws {
        var loaded: [Stem: AVAudioFile] = [:]
        for stem in Stem.allCases {
            let url = directory.appendingPathComponent(stem.rawValue + ".wav")
            let file: AVAudioFile
            do { file = try AVAudioFile(forReading: url) }
            catch { throw PlaybackError(message: "\(url.lastPathComponent) 파일을 열 수 없습니다.") }
            guard file.length > 0, [1, 2].contains(file.processingFormat.channelCount),
                  loaded.values.first.map({ $0.length == file.length && $0.processingFormat.sampleRate == file.processingFormat.sampleRate }) ?? true
            else { throw PlaybackError(message: "스템은 길이와 샘플레이트가 같은 모노 또는 스테레오 WAV여야 합니다.") }
            loaded[stem] = file
        }
        stop()
        files = loaded
        for (stem, file) in files {
            let node = nodes[stem]!
            engine.disconnectNodeOutput(node)
            engine.connect(node, to: engine.mainMixerNode, format: file.processingFormat)
        }
    }

    func setVolume(_ value: Float, for stem: Stem, muted: Bool) {
        nodes[stem]?.volume = muted ? 0 : value
    }

    func play(completion: @escaping () -> Void) throws {
        guard files.count == Stem.allCases.count else { throw PlaybackError(message: "스템 폴더를 선택하세요.") }
        stop()
        try engine.start()
        for (stem, file) in files {
            nodes[stem]!.scheduleFile(file, at: nil, completionCallbackType: .dataPlayedBack) { _ in
                if stem == .vocals { completion() }
            }
        }
        let start: AVAudioTime
        if engine.isInManualRenderingMode {
            start = AVAudioTime(sampleTime: engine.manualRenderingSampleTime, atRate: engine.manualRenderingFormat.sampleRate)
        } else {
            start = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.15))
        }
        for node in nodes.values { node.play(at: start) }
    }

    func stop() {
        nodes.values.forEach { $0.stop() }
        engine.stop()
    }

    var outputName: String? {
        guard let unit = engine.outputNode.audioUnit else { return nil }
        var device = AudioDeviceID()
        var size = UInt32(MemoryLayout.size(ofValue: device))
        guard AudioUnitGetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, &size) == noErr else { return nil }
        var address = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var name: Unmanaged<CFString>?
        size = UInt32(MemoryLayout.size(ofValue: name))
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &name) == noErr else { return nil }
        return name?.takeRetainedValue() as String?
    }
}
