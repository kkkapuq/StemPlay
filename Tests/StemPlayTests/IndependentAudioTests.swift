import AVFoundation
import CoreAudio

extension StemMixerTests {
    // Opt in with a six-stem folder. Configure but never start input. No
    // capture, buffer writes or system device changes. Mute the whole mix.
    @MainActor static func checkMultiOutput(_ folder: URL) async throws {
        let mixer = StemMixer()
        let session = PlayerSession(mixer: mixer)
        guard let output = session.outputDevice, output.inputs == 0, output.isGroup else {
            throw PlaybackError(message: "이 시험에는 출력 전용 다중 출력 기기가 필요합니다.")
        }
        let devices = AudioDevice.devices()
        let initial = devices.filter { $0 == output || output.members.contains($0.id) }
        let buffers = initial.map { HALBufferDevice(id: $0.id).frames }
        let defaultInput = AudioDevice.defaultUID(input: true)
        if let primary = initial.first(where: { $0.uid == output.primaryUID && $0.inputs > 0 && !$0.isVirtual }) {
            let input = try InstrumentInput(device: primary, output: output, channel: 1)
            precondition(input.bridge.channels == primary.inputs)
            print("PASS: configured input-only AUHAL without starting input", primary.name,
                  input.bridge.channels, input.bridge.rate)
        }
        session.loadFolder(folder)
        guard session.length > 0 else { throw PlaybackError(message: session.message) }
        for stem in Stem.allCases { session.setMuted(true, for: stem) }
        mixer.engine.mainMixerNode.outputVolume = 0
        defer { session.shutdown() }
        for uid in [nil, output.uid] {
            session.selectDevice(uid, input: false)
            session.play()
            try await Task.sleep(for: .milliseconds(700))
            session.configurationChanged()
            session.refreshPosition()
            precondition(session.playing && session.position > 0 && mixer.routeMatches, session.message)
            if let input = session.inputDevice, input.isVirtual && output.members.contains(input.id) {
                session.startMonitor()
                precondition(session.message.contains("출력 소리") && !session.monitorPending && session.playing)
                print("PASS: blocked default virtual input before permission and preserved playback")
            }
            session.seek(to: session.length / 2)
            try await Task.sleep(for: .milliseconds(500))
            session.pause()
            precondition(session.position > session.length / 2, session.message)
            let paused = session.position
            session.play()
            try await Task.sleep(for: .milliseconds(550))
            session.refreshPosition()
            precondition(session.position > paused, session.message)
            session.stop()
        }
        precondition(AudioDevice.defaultUID(input: true) == defaultInput && AudioDevice.defaultUID(input: false) == output.uid)
        precondition(initial.allSatisfy { $0.connected } && initial.map { HALBufferDevice(id: $0.id).frames } == buffers)
        print("PASS: muted output-only playback on system and explicit multi-output, seek, resume and unchanged devices")
    }
}

extension StemMixerTests {
    @MainActor static func checkIndependentAudio(_ folder: URL) async throws {
        let usb = AudioDevice(id: 42, uid: "instrument", name: "test", inputs: 4, outputs: 2)
        let loop = AudioDevice(id: 43, uid: "loop", name: "test", inputs: 16, outputs: 16,
                               transport: kAudioDeviceTransportTypeVirtual)
        let out = AudioDevice(id: 44, uid: "group", name: "test", inputs: 0, outputs: 2,
                              members: [usb.id, loop.id], primaryUID: usb.uid)
        let split = try AudioRoute(output: out, input: usb)
        let local = try AudioRoute(output: usb, input: usb)
        precondition(split.id == out.id && !split.canTuneBuffer(defaultMembers: []))
        precondition(local.canTuneBuffer(defaultMembers: []) && !local.canTuneBuffer(defaultMembers: out.members))
        precondition((try? AudioRoute(output: out, input: loop)) == nil)
        precondition((try? AudioRoute(output: loop, input: loop)) == nil)
        let session = PlayerSession()
        session.updateDevices([usb, loop, out], input: loop.uid, output: out.uid)
        session.startMonitor()
        precondition(!session.monitorPending && session.message.contains("출력 소리"))
        let warning = session.problem
        precondition(warning?.detail == session.message && session.message.contains(loop.name))
        session.startMonitor()
        session.acknowledgeProblem()
        precondition(session.problem == nil && session.message.isEmpty)
        session.startMonitor()
        precondition(session.problem == warning)
        session.loadFolder(folder.appendingPathComponent("missing"))
        precondition(session.problem == warning)
        session.acknowledgeProblem()
        precondition(session.problem?.title == "스템 폴더를 열지 못했습니다")
        session.acknowledgeProblem()
        precondition(session.problem == nil)
        print("PASS: full feedback warning, deduplication, dismissal, retry and queued errors")
        session.selectDevice(usb.uid, input: true)
        precondition(session.inputDevice == usb && session.outputDevice == out)
        print("PASS: separate physical input, multi-output, shared buffer protection and feedback rejection")

        let rate = 44100.0
        let input = AVAudioPCMBuffer(pcmFormat: InstrumentInput.format(rate: rate, channels: 4)!,
                                     frameCapacity: 512)!
        input.frameLength = 512
        let data = input.floatChannelData!
        for i in 0..<4 { data[i].update(repeating: Float(i + 1) * 0.125, count: 512) }
        let ring = InstrumentBridge(rate: rate, channels: 4, channel: 2, inputFrames: 128, independentClocks: false)
        var samples = [Float](repeating: -1, count: 512)
        ring.render(&samples, count: 512)
        precondition(samples.allSatisfy { $0 == 0 })
        for _ in 0..<130 { ring.receive(data, count: 512, host: 0, sample: 0) }
        ring.render(&samples, count: 512)
        precondition(samples.allSatisfy { $0 == 0 })
        for _ in 0..<150 {
            for _ in 0..<4 { ring.receive(data, count: 128, host: 0, sample: 0) }
            ring.render(&samples, count: 512)
            precondition(samples.allSatisfy { $0 == 0.25 })
        }
        ring.select(4)
        ring.receive(data, count: 512, host: 0, sample: 0)
        ring.render(&samples, count: 512)
        precondition(samples.allSatisfy { $0 == 0.5 })
        for drift in [-0.0002, 0.0002] {
            let clock = InstrumentBridge(rate: rate, channels: 4, channel: 1, inputFrames: 128, independentClocks: true)
            var inputFrames = 0
            for cycle in 0..<6000 {
                let end = Int(Double((cycle + 1) * 512) * (1 + drift)) + 256
                while inputFrames + 128 <= end {
                    clock.receive(data, count: 128, host: 0, sample: Int64(inputFrames))
                    inputFrames += 128
                }
                clock.render(&samples, count: 512)
                precondition(samples.allSatisfy { $0 == 0.125 }, "drift dropout at " + String(cycle))
            }
        }
        print("PASS: bridge underrun, overrun recovery, wraparound, channel selection and ±200 ppm clocks")

        let engine = AVAudioEngine()
        let output = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        try engine.enableManualRenderingMode(.offline, format: output, maximumFrameCount: 480)
        let mono = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let bridge = InstrumentBridge(rate: rate, channels: 4, channel: 3, inputFrames: 441, independentClocks: true)
        let source = bridge.makeSource(format: mono)
        let unit = try await InstrumentMonitor.makeUnit()
        let monitor = InstrumentMonitor(unit: unit, channels: 1, bridge: bridge)
        engine.attach(source)
        engine.attach(unit)
        engine.connect(source, to: unit, format: mono)
        engine.connect(unit, to: engine.mainMixerNode, format: AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
        monitor.enableMeter()
        engine.prepare()
        try monitor.route(channel: 3, gain: 0, outputVolume: 0)
        try engine.start()
        defer { engine.stop() }
        let render = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: 480)!
        let take = try bridge.beginCapture(channel: 3)
        let start = mach_absolute_time()
        for cycle in 0..<24 {
            if cycle == 8 { try monitor.route(channel: 3, gain: 0.5, outputVolume: 0.5) }
            if cycle == 16 { try monitor.route(channel: 3, gain: 1, outputVolume: 2) }
            let host = start + AVAudioTime.hostTime(forSeconds: Double(cycle) * 0.01)
            bridge.receive(data, count: 441, host: host, sample: Int64(cycle * 441))
            let status = try engine.renderOffline(480, to: render)
            precondition(status == .success)
            if cycle == 7 || cycle == 15 || cycle == 23 {
                let expected: Float = cycle == 7 ? 0 : (cycle == 15 ? 0.375 * 0.25 : 0.75)
                for side in 0...1 {
                    let actual = render.floatChannelData![side][240]
                    precondition(abs(actual - expected) < 0.001, "monitor mix " + String(actual))
                }
            }
        }
        bridge.endCapture()
        take.finish(at: start + AVAudioTime.hostTime(forSeconds: 0.24))
        let url = folder.appendingPathComponent("isolated-input.wav")
        let offset = try await take.write(to: url, start: start, maxFrames: 10584)
        let file = try AVAudioFile(forReading: url)
        precondition(offset == 0 && file.length == 10584 && file.processingFormat.sampleRate == rate)
        let raw = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 10584)!
        try file.read(into: raw)
        precondition((0..<10584).allSatisfy { raw.floatChannelData![0][$0] == 0.375 })
        print("PASS: 44.1 → 48 kHz monitor, silent and live gain, isolated raw mono take with hardware timestamps")
        precondition(!monitor.isOutputClipping(), "200% alone must not trigger a warning")
        // A short negative transient exceeds full scale only after monitor gain.
        // Poll after it ends, while the average meter is still below 0 dBFS.
        data[2].update(repeating: 0, count: 441)
        for cycle in 0..<180 {
            data[2].advanced(by: 100).update(repeating: cycle == 3 ? -0.75 : 0, count: 4)
            bridge.receive(data, count: 441, host: 0, sample: 0)
            let status = try engine.renderOffline(480, to: render)
            precondition(status == .success)
            if cycle == 10 {
                precondition(monitor.isOutputClipping() && (monitor.outputLevel() ?? 0) < 0)
            }
        }
        precondition(!monitor.isOutputClipping())
        print("PASS: 200% stereo boost, post-gain transient warning and recovery after silence")
    }
}
