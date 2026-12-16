import AVFoundation
import CoreAudio
import AudioToolbox

final class StemMixer {
    let engine = AVAudioEngine()
    private var nodes: [Stem: AVAudioPlayerNode] = [:]
    private var files: [Stem: AVAudioFile] = [:]

    private(set) var monitor: InstrumentMonitor?

    private let takeNode = AVAudioPlayerNode()
    private var takeFile: AVAudioFile?
    private var takeStart: Int64 = 0
    private(set) var scheduledHost: UInt64 = 0
    private var tapping = false

    func selectTake(_ take: RecordedTake?, folder: URL) throws {
        let file = try take.map { try AVAudioFile(forReading: folder.appendingPathComponent($0.path)) }
        if takeFile != nil { takeNode.stop() }
        if file?.processingFormat != takeFile?.processingFormat {
            if takeFile != nil { engine.disconnectNodeOutput(takeNode) }
            if let file {
                engine.connect(takeNode, to: engine.mainMixerNode, format: file.processingFormat)
            }
        }
        takeFile = file
        takeStart = take?.startFrame ?? 0
        if let take { setTakeVolume(take.playbackVolume ?? 1) }
    }

    func capture(channel: Int) throws -> TakeCapture {
        let node = engine.inputNode
        let format = node.outputFormat(forBus: 0)
        let index = (route?.inputOffset ?? 0) + channel - 1
        guard !tapping, routeMatches, engine.isRunning, monitor != nil, index >= 0,
              index < format.channelCount, format.sampleRate > 0,
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else {
            throw PlaybackError(message: "녹음 입력 형식을 확인하세요.")
        }
        let capture = TakeCapture(rate: format.sampleRate, channel: index)
        node.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, time in
            capture.push(buffer, at: time)
        }
        tapping = true
        return capture
    }

    func removeCapture() {
        guard tapping else { return }
        engine.inputNode.removeTap(onBus: 0)
        tapping = false
    }

    private let backingGain: Float = 0.25

    init() {
        engine.attach(takeNode)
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
        try selectTake(nil, folder: directory)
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

    func setTakeVolume(_ value: Float) {
        takeNode.volume = value
    }

    var length: Int64 { files[.vocals]?.length ?? 0 }
    var sampleRate: Double { files[.vocals]?.processingFormat.sampleRate ?? 0 }
    private var segmentStart: Int64 = 0
    private var segmentEnd: Int64 = 0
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
        return min(segmentEnd, segmentStart + max(0, elapsed))
    }

    func play(from frame: Int64 = 0, recordingUntil end: Int64? = nil, completion: @escaping () -> Void) throws {
        guard files.count == Stem.allCases.count else { throw PlaybackError(message: "스템 폴더를 선택하세요.") }
        let limit = end ?? length
        guard frame >= 0, frame < limit, limit <= length else { throw PlaybackError(message: "재생 위치를 확인하세요.") }
        if takeFile != nil { takeNode.stop() }
        nodes.values.forEach { $0.stop() }
        segmentStart = frame
        segmentEnd = limit
        if !engine.isRunning { try engine.start() }
        if route != nil && !routeMatches { throw PlaybackError(message: "출력 장치를 다시 선택하세요.") }
        for (stem, file) in files {
            var offset = frame
            while offset < limit {
                let count = AVAudioFrameCount(min(limit - offset, Int64(UInt32.max)))
                let last = offset + Int64(count) == limit
                nodes[stem]!.scheduleSegment(file, startingFrame: offset, frameCount: count,
                                             at: nil, completionCallbackType: engine.isInManualRenderingMode ? .dataRendered : .dataPlayedBack) { _ in
                    if last && stem == .vocals { completion() }
                }
                offset += Int64(count)
            }
        }
        var playTake = false
        if let file = takeFile, end == nil {
            let rate = file.processingFormat.sampleRate
            let delta = Int64((Double(frame - takeStart) * rate / sampleRate).rounded())
            let offset = max(0, delta)
            if offset < file.length {
                let delay = AVAudioTime(sampleTime: max(0, -delta), atRate: rate)
                takeNode.scheduleSegment(file, startingFrame: offset, frameCount: UInt32(file.length - offset),
                                         at: delay, completionHandler: nil)
                playTake = true
            }
        }
        let start: AVAudioTime
        if engine.isInManualRenderingMode {
            manualStart = engine.manualRenderingSampleTime
            start = AVAudioTime(sampleTime: manualStart, atRate: engine.manualRenderingFormat.sampleRate)
        } else {
            start = AVAudioTime(hostTime: mach_absolute_time() + AVAudioTime.hostTime(forSeconds: 0.15))
        }
        scheduledHost = start.hostTime
        for node in nodes.values { node.play(at: start) }
        if playTake { takeNode.play(at: start) }
    }

    func stop() {
        if takeFile != nil { takeNode.stop() }
        nodes.values.forEach { $0.stop() }
        if monitor == nil { engine.stop() }
    }

    private var buffer: MonitorBuffer?

    @MainActor func enableMonitor(unit: AVAudioUnit, channel: Int) async throws {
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
            // Open muted. Recording without monitoring must never enable the live path.
            try matrix.route(channel: channel, gain: 0, outputVolume: 0)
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
