import AVFoundation
import CoreAudio
import AudioToolbox

final class StemMixer {
    let engine = AVAudioEngine()
    private let backing = AVAudioMixerNode()
    private let stretch = AVAudioUnitTimePitch()
    private let clock = AVAudioPlayerNode()
    private var speed = 1.0
    private var nodes: [Stem: AVAudioPlayerNode] = [:]
    private var files: [Stem: AVAudioFile] = [:]

    private(set) var monitor: InstrumentMonitor?

    private struct Voice {
        let node = AVAudioPlayerNode()
        let stereo = AVAudioMixerNode()
        let stretch = AVAudioUnitTimePitch()
        let recordedSpeed: Double
        let file: AVAudioFile
        var start: Int64
        var removed = false
    }
    private var voices: [String: Voice] = [:]
    private(set) var scheduledHost: UInt64 = 0
    private var tapping = false

    // Keep the graph stable during playback. Even silent takes follow the same clock
    // so changing solo, mute or the listening mode needs no transport restart.
    func prepareTakes(_ practice: ProjectManifest.Practice, folder: URL) throws {
        for take in practice.takes where !take.isRemoved && voices[take.path] == nil {
            let file = try AVAudioFile(forReading: folder.appendingPathComponent(take.path))
            let voice = Voice(recordedSpeed: take.speed, file: file, start: take.position)
            engine.attach(voice.node)
            // Connect mono before setting the stereo output. Reusing a configured
            // stereo mixer's input for mono can change its center gain by 3 dB.
            engine.attach(voice.stereo)
            engine.connect(voice.node, to: voice.stereo, format: file.processingFormat)
            engine.connect(voice.stereo, to: engine.mainMixerNode,
                           format: AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2))
            voices[take.path] = voice
        }
        applyTakes(practice)
    }

    func applyTakes(_ practice: ProjectManifest.Practice) {
        let audible = practice.audiblePaths
        for take in practice.takes {
            voices[take.path]?.start = take.position
            voices[take.path]?.removed = take.isRemoved
            voices[take.path]?.node.volume = audible.contains(take.path) ? take.volume : 0
        }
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
        engine.attach(backing)
        engine.attach(clock)
        clock.volume = 0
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
        for voice in voices.values {
            engine.detach(voice.node)
            engine.detach(voice.stereo)
            if voice.stretch.engine != nil { engine.detach(voice.stretch) }
        }
        voices.removeAll()
        files = loaded
        if stretch.engine != nil { engine.detach(stretch) }
        engine.disconnectNodeOutput(backing)
        engine.disconnectNodeOutput(clock)
        for (stem, file) in files {
            let node = nodes[stem]!
            engine.disconnectNodeOutput(node)
            engine.connect(node, to: backing, format: file.processingFormat)
        }
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)
        engine.connect(backing, to: engine.mainMixerNode, format: format)
        engine.connect(clock, to: engine.mainMixerNode, format: format)
    }

    func setVolume(_ value: Float, for stem: Stem, muted: Bool) {
        nodes[stem]?.volume = muted ? 0 : value * backingGain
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
        } else if let time = clock.lastRenderTime,
                  let player = clock.playerTime(forNodeTime: time) {
            elapsed = player.sampleTime
        } else {
            return segmentStart
        }
        return min(segmentEnd, segmentStart + Int64((Double(max(0, elapsed)) * speed).rounded()))
    }

    // A time-stretcher can pull input ahead of the output. Use a silent,
    // unprocessed timeline for the output position and the exact recording end.
    private func scheduleClock(frames: Int64, completion: @escaping () -> Void) throws {
        let format = clock.outputFormat(forBus: 0)
        func silence(_ count: UInt32) throws -> AVAudioPCMBuffer {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: count),
                  let channels = buffer.floatChannelData else {
                throw PlaybackError(message: "재생 시간 버퍼를 만들 수 없습니다.")
            }
            buffer.frameLength = count
            for c in 0..<Int(format.channelCount) { channels[c].update(repeating: 0, count: Int(count)) }
            return buffer
        }
        let block = min(frames, 65536)
        let buffer = try silence(UInt32(block))
        var remaining = frames
        while remaining > block {
            clock.scheduleBuffer(buffer, completionHandler: nil)
            remaining -= block
        }
        let last = remaining == block ? buffer : try silence(UInt32(remaining))
        clock.scheduleBuffer(last, completionCallbackType: engine.isInManualRenderingMode ? .dataRendered : .dataPlayedBack) { _ in
            completion()
        }
    }

    // Keep the unmodified path free of time-stretcher latency.
    private func configure(_ unit: AVAudioUnitTimePitch, after bus: AVAudioMixerNode, speed: Double) {
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2)
        if speed == 1 {
            if unit.engine != nil {
                engine.detach(unit)
                engine.connect(bus, to: engine.mainMixerNode, format: format)
            }
        } else {
            if unit.engine == nil {
                engine.disconnectNodeOutput(bus)
                engine.attach(unit)
                engine.connect(bus, to: unit, format: format)
                engine.connect(unit, to: engine.mainMixerNode, format: format)
            }
            unit.reset()
            unit.rate = Float(speed)
        }
    }

    func play(from frame: Int64 = 0, recordingUntil end: Int64? = nil, speed: Double = 1, completion: @escaping () -> Void) throws {
        guard files.count == Stem.allCases.count else { throw PlaybackError(message: "스템 폴더를 선택하세요.") }
        let limit = end ?? length
        guard frame >= 0, frame < limit, limit <= length else { throw PlaybackError(message: "재생 위치를 확인하세요.") }
        guard (0.5...1.5).contains(speed) else { throw PlaybackError(message: "지원하지 않는 재생 속도입니다.") }
        self.speed = speed
        clock.stop()
        nodes.values.forEach { $0.stop() }
        configure(stretch, after: backing, speed: speed)
        for voice in voices.values {
            voice.node.stop()
            let active = end == nil && !voice.removed
            configure(voice.stretch, after: voice.stereo, speed: active ? speed / voice.recordedSpeed : 1)
        }
        segmentStart = frame
        segmentEnd = limit
        if !engine.isRunning { try engine.start() }
        if route != nil && !routeMatches { throw PlaybackError(message: "출력 장치를 다시 선택하세요.") }
        try scheduleClock(frames: max(1, Int64((Double(limit - frame) / speed).rounded())), completion: completion)
        for (stem, file) in files {
            var offset = frame
            while offset < limit {
                let count = AVAudioFrameCount(min(limit - offset, Int64(UInt32.max)))
                nodes[stem]!.scheduleSegment(file, startingFrame: offset, frameCount: count,
                                             at: nil, completionHandler: nil)
                offset += Int64(count)
            }
        }
        var scheduled: [AVAudioPlayerNode] = []
        for voice in voices.values where end == nil && !voice.removed {
            let file = voice.file
            let rate = file.processingFormat.sampleRate
            let delta = Int64((Double(frame - voice.start) * rate / (sampleRate * voice.recordedSpeed)).rounded())
            let offset = max(0, delta)
            if offset < file.length {
                let delay = AVAudioTime(sampleTime: max(0, -delta), atRate: rate)
                voice.node.scheduleSegment(file, startingFrame: offset, frameCount: UInt32(file.length - offset),
                                         at: delay, completionHandler: nil)
                scheduled.append(voice.node)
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
        // Manual rendering has no host clock. Express the same instant in each
        // player's own sample domain, including after a seek or resume.
        func launch(_ node: AVAudioPlayerNode) {
            guard engine.isInManualRenderingMode else { node.play(at: start); return }
            let rate = node.outputFormat(forBus: 0).sampleRate
            if rate != start.sampleRate {
                let frame = Double(manualStart) * rate / engine.manualRenderingFormat.sampleRate
                node.play(at: AVAudioTime(sampleTime: Int64(frame.rounded()), atRate: rate))
            } else {
                node.play(at: start)
            }
        }
        launch(clock)
        for node in nodes.values { launch(node) }
        for node in scheduled { launch(node) }
    }

    func stop() {
        clock.stop()
        for voice in voices.values { voice.node.stop() }
        nodes.values.forEach { $0.stop() }
        if monitor == nil {
            engine.stop()
        } else {
            // Monitoring keeps the engine running. Flush any buffered audio.
            if stretch.engine != nil { stretch.reset() }
            for voice in voices.values where voice.stretch.engine != nil { voice.stretch.reset() }
        }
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
