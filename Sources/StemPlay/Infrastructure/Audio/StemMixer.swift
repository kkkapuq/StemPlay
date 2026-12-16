import AVFoundation
import CoreAudio
import AudioToolbox

final class StemMixer {
    let engine = AVAudioEngine()
    private var nodes: [Stem: AVAudioPlayerNode] = [:]
    private var files: [Stem: AVAudioFile] = [:]

    private(set) var monitor: InstrumentMonitor?

    private let backingGain: Float = 0.25

    init() {
        for stem in Stem.allCases {
            let node = AVAudioPlayerNode()
            node.volume = backingGain
            nodes[stem] = node
            engine.attach(node)
        }
    }

    func load(_ directory: URL) throws {
        let loaded = try StemFiles.open(directory)
        stop()
        files = loaded
        for (stem, file) in files {
            let node = nodes[stem]!
            engine.disconnectNodeOutput(node)
            engine.connect(node, to: engine.mainMixerNode, format: file.processingFormat)
        }
    }

    func setVolume(_ value: Float, for stem: Stem, muted: Bool) {
        nodes[stem]?.volume = muted ? 0 : value * backingGain
    }

    var length: Int64 { files[.vocals]?.length ?? 0 }
    var sampleRate: Double { files[.vocals]?.processingFormat.sampleRate ?? 0 }
    private var segmentStart: Int64 = 0
    private var manualStart: Int64 = 0

    var currentFrame: Int64 {
        // Node time starts over for every segment, even when the reference stem is muted.
        let elapsed: Int64
        if engine.isInManualRenderingMode {
            let frames = engine.manualRenderingSampleTime - manualStart
            elapsed = Int64((Double(frames) * sampleRate / engine.manualRenderingFormat.sampleRate).rounded())
        } else if let node = nodes[.vocals], let time = node.lastRenderTime,
                  let player = node.playerTime(forNodeTime: time) {
            elapsed = player.sampleTime
        } else {
            return segmentStart
        }
        return min(length, segmentStart + max(0, elapsed))
    }

    func play(from frame: Int64 = 0, completion: @escaping () -> Void) throws {
        guard files.count == Stem.allCases.count else { throw PlaybackError(message: "스템 폴더를 선택하세요.") }
        guard frame >= 0, frame < length else { throw PlaybackError(message: "재생 위치를 확인하세요.") }
        nodes.values.forEach { $0.stop() }
        segmentStart = frame
        if !engine.isRunning { try engine.start() }
        if route != nil && !routeMatches { throw PlaybackError(message: "출력 장치를 다시 선택하세요.") }
        for (stem, file) in files {
            var offset = frame
            while offset < length {
                let count = AVAudioFrameCount(min(length - offset, Int64(UInt32.max)))
                let last = offset + Int64(count) == length
                nodes[stem]!.scheduleSegment(file, startingFrame: offset, frameCount: count,
                                             at: nil, completionCallbackType: engine.isInManualRenderingMode ? .dataRendered : .dataPlayedBack) { _ in
                    if last && stem == .vocals { completion() }
                }
                offset += Int64(count)
            }
        }
        let start: AVAudioTime
        if engine.isInManualRenderingMode {
            manualStart = engine.manualRenderingSampleTime
            start = AVAudioTime(sampleTime: manualStart, atRate: engine.manualRenderingFormat.sampleRate)
        } else {
            start = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.15))
        }
        for node in nodes.values { node.play(at: start) }
    }

    func stop() {
        nodes.values.forEach { $0.stop() }
        if monitor == nil { engine.stop() }
    }

    private var buffer: MonitorBuffer?

    @MainActor func enableMonitor(unit: AVAudioUnit, channel: Int, gain: Float) async throws {
        guard let route, let source = route.input, routeMatches,
              channel > 0, channel <= source.inputs else {
            throw PlaybackError(message: "입력 장치와 채널을 확인하세요.")
        }
        let device = HALBufferDevice(id: route.id)
        let setting = MonitorBuffer(device)
        buffer = setting
        defer { if monitor == nil { restoreBuffer() } }
        try await setting.request()
        try Task.checkCancellation()
        guard routeMatches else { throw PlaybackError(message: "오디오 장치가 변경되었습니다.") }
        let input = engine.inputNode
        let format = input.inputFormat(forBus: 0)
        guard format.sampleRate > 0, Int(format.channelCount) == route.inputOffset + source.inputs,
              let stereo = AVAudioFormat(standardFormatWithSampleRate: format.sampleRate, channels: 2)
        else { throw PlaybackError(message: "선택한 입력 채널을 열 수 없습니다.") }
        let matrix = InstrumentMonitor(unit: unit, channels: Int(format.channelCount), offset: route.inputOffset)
        engine.attach(unit)
        engine.connect(input, to: unit, format: format)
        engine.connect(unit, to: engine.mainMixerNode, format: stereo)
        monitor = matrix
        do {
            matrix.enableMeter()
            engine.prepare()
            try matrix.route(channel: channel, gain: 0)
            do {
                try engine.start()
            } catch {
                engine.stop()
                guard routeMatches, setting.restore() else { throw error }
                engine.prepare()
                try engine.start()
            }
            guard routeMatches else { throw PlaybackError(message: "오디오 장치가 변경되었습니다.") }
            device.logRunning()
            try matrix.route(channel: channel, gain: gain)
        } catch {
            engine.stop()
            disableMonitor()
            throw error
        }
    }

    func disableMonitor() {
        guard let monitor else { return }
        engine.disconnectNodeInput(monitor.unit)
        engine.detach(monitor.unit)
        self.monitor = nil
    }

    private func restoreBuffer() {
        buffer?.restore()
        buffer = nil
    }

    private(set) var route: AudioRoute?

    var routeMatches: Bool {
        guard let route else { return false }
        return engine.outputNode.auAudioUnit.deviceID == route.id && route.valid
    }

    func configure(output: AudioDevice, input: AudioDevice? = nil) throws {
        guard !engine.isInManualRenderingMode else { return }
        if route?.output == output, route?.input == input, routeMatches { return }
        guard !engine.isRunning else { throw PlaybackError(message: "재생을 정지하고 장치를 변경하세요.") }
        if input != nil { _ = engine.inputNode }
        let next = try AudioRoute(output: output, input: input)
        let unit = engine.outputNode.auAudioUnit
        guard next.valid else { throw PlaybackError(message: "입출력 구성을 확인할 수 없습니다. 같은 장치를 선택하세요.") }
        if unit.deviceID != next.id { try unit.setDeviceID(next.id) }
        route = next
        guard routeMatches else { throw PlaybackError(message: "선택한 장치를 연결할 수 없습니다.") }
    }

    func releaseRoute() {
        guard !engine.isRunning else { return }
        restoreBuffer()
        if let route, route.id != route.output.id {
            try? engine.outputNode.auAudioUnit.setDeviceID(route.output.id)
        }
        route = nil
    }
}
