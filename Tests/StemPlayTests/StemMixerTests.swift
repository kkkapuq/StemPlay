import AVFoundation

@main
enum StemMixerTests {
    @MainActor static func main() async throws {
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--multi-output-test" {
            try await checkMultiOutput(URL(fileURLWithPath: CommandLine.arguments[2]))
            return
        }
        if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "--import-test" {
            try await checkImport(mode: CommandLine.arguments[2], root: URL(fileURLWithPath: CommandLine.arguments[3]),
                                  source: URL(fileURLWithPath: CommandLine.arguments[4]))
            return
        }
        if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "--package-test" {
            try await checkPackage(mode: CommandLine.arguments[2], root: URL(fileURLWithPath: CommandLine.arguments[3]),
                                   package: URL(fileURLWithPath: CommandLine.arguments[4]))
            return
        }
        if CommandLine.arguments.count == 5, CommandLine.arguments[1] == "--project-test" {
            try await checkProject(mode: CommandLine.arguments[2],
                                   root: URL(fileURLWithPath: CommandLine.arguments[3]),
                                   source: URL(fileURLWithPath: CommandLine.arguments[4]))
            return
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        for (index, stem) in Stem.allCases.enumerated() {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192)!
            buffer.frameLength = buffer.frameCapacity
            for channel in 0..<2 {
                let samples = buffer.floatChannelData![channel]
                for frame in 0..<8192 {
                    samples[frame] = frame % 256 == index * 16 ? 0.5 : 0
                }
            }
            var settings = format.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            let file = try AVAudioFile(forWriting: folder.appendingPathComponent(stem.rawValue + ".wav"), settings: settings)
            try file.write(from: buffer)
        }
        precondition(SignalLevel(nil).segments == 0 && SignalLevel(.nan).decibels == nil)
        precondition(SignalLevel(-100).segments == 0 && SignalLevel(-60).segments == 0)
        precondition(SignalLevel(-20).segments == 20 && SignalLevel(2).segments == 30)
        checkDevices()
        try await checkIndependentAudio(folder)
        checkMasterVolume()
        try await checkMonitorBuffer()
        try await checkTakes(folder)
        try await checkTimeline(folder)
        try await checkTenSeconds(folder)
        try await checkTempo(folder)
        try await checkMetronome(folder)
        try await checkLoops(folder)
        let session = PlayerSession()
        precondition(!session.monitoring && !session.playing)
        session.loadFolder(folder)
        precondition(session.directory == folder && session.message.isEmpty)
        session.setMuted(true, for: .bass)
        session.setVolume(0.4, for: .bass)
        precondition(session.mix.muted == [.bass] && session.mix.volume(for: .piano) == 1)
        session.setMuted(false, for: .bass)
        precondition(session.mix.muted.isEmpty && session.mix.volume(for: .bass) == 0.4)
        session.loadFolder(folder.appendingPathComponent("missing"))
        precondition(session.directory == folder && !session.message.isEmpty)
        print("PASS: session defaults, volume across mute and failed folder recovery")

        let mixer = StemMixer()
        try mixer.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        try mixer.load(folder)
        try mixer.play {}
        defer { mixer.stop() }
        let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
        func check(_ expected: [Float], file: StaticString = #file, line: UInt = #line) throws {
            // Allow mixer gain ramps to settle before comparing exact frame positions.
            for _ in 0..<2 {
                let status = try mixer.engine.renderOffline(1024, to: output)
                precondition(status == .success)
            }
            for frame in 0..<1024 {
                let phase = frame % 256
                let value: Float = phase % 16 == 0 && phase / 16 < expected.count ? expected[phase / 16] : 0
                precondition(abs(output.floatChannelData![0][frame] - value) < 0.0001, "Unexpected mixer sample", file: file, line: line)
            }
        }
        try check(Array(repeating: 0.125, count: 6))
        mixer.setVolume(0.5, for: .drums, muted: false)
        mixer.setVolume(1, for: .bass, muted: true)
        mixer.setVolume(0.5, for: .guitar, muted: false)
        mixer.setVolume(0.25, for: .piano, muted: true)
        try check([0.125, 0.0625, 0, 0.0625, 0, 0.125])
        mixer.setVolume(1, for: .bass, muted: false)
        mixer.setVolume(0.5, for: .guitar, muted: true)
        mixer.setVolume(0.25, for: .piano, muted: false)
        try check([0.125, 0.0625, 0.125, 0, 0.03125, 0.125])
        mixer.setVolume(0.5, for: .guitar, muted: false)
        try check([0.125, 0.0625, 0.125, 0.0625, 0.03125, 0.125])
        let solo = PlayerSession(mixer: mixer)
        solo.loadFolder(folder)
        solo.setSolo(true, for: .bass)
        solo.play()
        try check([0, 0, 0.125, 0, 0, 0])
        solo.setVolume(0.5, for: .drums)
        solo.setSolo(true, for: .guitar)
        try check([0, 0, 0.125, 0.125, 0, 0])
        solo.setMuted(true, for: .bass)
        try check([0, 0, 0, 0.125, 0, 0])
        solo.setSolo(false, for: .guitar)
        solo.seek(to: 0)
        try check([0, 0, 0, 0, 0, 0])
        solo.setSolo(false, for: .bass)
        try check([0.125, 0.0625, 0, 0.125, 0.125, 0.125])
        solo.stop()
        print("PASS: single and multiple Solo, mute priority, seek and mix restoration")
        try await checkTransport(folder, format)
        try await checkInputRouting(folder)
        if CommandLine.arguments.contains("--long") { try await checkLongPlayback(folder) }
        print("PASS: six aligned stems, independent track gains and mutes")
    }

    @MainActor static func checkMasterVolume() {
        let session = PlayerSession()
        precondition(session.mix.monitorVolume == 1)
        session.setMonitorVolume(-0.1)
        precondition(session.mix.monitorVolume == 0)
        session.setMonitorVolume(2.1)
        precondition(session.mix.monitorVolume == 2 && !session.monitoring)
        session.setMasterVolume(2)
        precondition(session.mix.masterVolume == 1)
        let levels: [Float] = [0.85, 1, 0.8, 0.75, 0.65, 0.9]
        for (stem, level) in zip(Stem.allCases, levels) { session.setVolume(level, for: stem) }
        session.setMuted(true, for: .bass)
        session.setSolo(true, for: .drums)
        session.setMasterVolume(0.8)
        let linked = Stem.allCases.map { Int((session.mix.linkedVolume(for: $0) * 100).rounded()) }
        precondition(linked == [68, 80, 64, 60, 52, 72])
        session.setMasterVolume(0)
        session.setLinkedVolume(0.2, for: .piano)
        precondition(Stem.allCases.allSatisfy { session.mix.linkedVolume(for: $0) == 0 })
        session.setMasterVolume(1)
        precondition(Stem.allCases.map { session.mix.linkedVolume(for: $0) } == levels)
        session.setMasterVolume(0.5)
        session.setLinkedVolume(0.125, for: .piano)
        session.setLinkedVolume(0.9, for: .vocals)
        precondition(session.mix.volume(for: .piano) == 0.25 && session.mix.linkedVolume(for: .vocals) == 0.5)
        precondition(session.mix.volume(for: .other) == 0.9 && session.inputGain == 0.5)
        precondition(session.mix.monitorVolume == 2 && !session.monitorClipping)
        precondition(session.mix.muted == [.bass] && session.mix.soloed == [.drums])
        print("PASS: Master 80% linked levels, zero, restoration, independent edit, Mute and Solo")
    }

    @MainActor static func checkDevices() {
        let session = PlayerSession()
        let first = AudioDevice(id: 20, uid: "usb", name: "USB", inputs: 4, outputs: 2)
        let second = AudioDevice(id: 21, uid: "other", name: "USB", inputs: 1, outputs: 2)
        session.updateDevices([first, second], input: second.uid, output: first.uid)
        precondition(session.inputDevice == second && session.outputDevice == first)
        session.selectDevice(first.uid, input: true)
        session.inputChannel = 4
        session.selectDevice(first.uid, input: false)
        session.updateDevices([second], input: second.uid, output: second.uid)
        precondition(session.inputDevice == nil && session.outputDevice == nil)
        precondition(!session.monitoring && session.inputChannel == 1)
        let back = AudioDevice(id: 22, uid: "usb", name: "USB", inputs: 2, outputs: 2)
        session.updateDevices([second, back], input: second.uid, output: second.uid)
        precondition(session.inputDevice == back && session.outputDevice == back && !session.monitoring)
        session.selectDevice(nil, input: true)
        precondition(session.inputDevice == second)
        print("PASS: default, explicit UID, disconnect, reconnect and channel reset")
    }

    @MainActor static func checkTransport(_ folder: URL, _ format: AVAudioFormat) async throws {
        let mixer = StemMixer()
        try mixer.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        let session = PlayerSession(mixer: mixer)
        session.loadFolder(folder)
        precondition(session.length == 8192 && session.sampleRate == 48000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
        func render(_ start: Int64) throws {
            let status = try mixer.engine.renderOffline(512, to: buffer)
            precondition(status == .success)
            for i in 0..<512 {
                let phase = (Int(start) + i) % 256
                let expected: Float = phase <= 80 && phase % 16 == 0 ? 0.125 : 0
                precondition(abs(buffer.floatChannelData![0][i] - expected) < 0.0001,
                             "Misaligned at start \(start), frame \(i)")
            }
            session.refreshPosition()
            precondition(session.position == start + 512)
        }
        session.seek(to: 37)
        precondition(!session.playing)
        session.play()
        try render(37)
        session.pause()
        precondition(session.paused && session.position == 549)
        session.play()
        try render(549)
        for i in 1...20 {
            let target = Int64(i * 1937 % 7000)
            session.seek(to: target)
            await Task.yield()
            precondition(session.playing)
            try render(target)
        }
        session.seek(to: session.length)
        precondition(!session.playing && session.position == session.length)
        session.play()
        try render(0)
        session.stop()
        precondition(!session.playing && session.position == 0)
        print("PASS: pause, resume, 20 aligned seeks, end, replay and stop")
    }

    @MainActor static func checkLongPlayback(_ folder: URL) async throws {
        let long = folder.appendingPathComponent("long")
        try FileManager.default.createDirectory(at: long, withIntermediateDirectories: true)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let signal = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 48000)!
        signal.frameLength = 48000
        for side in 0..<2 {
            let samples = signal.floatChannelData![side]
            samples.update(repeating: 0, count: 48000)
            for index in stride(from: 0, to: 48000, by: 1000) { samples[index] = 0.25 }
        }
        let first = long.appendingPathComponent("vocals.wav")
        do {
            var settings = format.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            let file = try AVAudioFile(forWriting: first, settings: settings)
            for _ in 0..<600 { try file.write(from: signal) }
        }
        for stem in Stem.allCases where stem != .vocals {
            try FileManager.default.linkItem(at: first, to: long.appendingPathComponent(stem.rawValue + ".wav"))
        }
        let mixer = StemMixer()
        try mixer.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4096)
        let session = PlayerSession(mixer: mixer)
        session.loadFolder(long)
        precondition(session.length == 28800000)
        session.play()
        let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
        func verify(_ start: Int, _ count: Int) throws {
            let status = try mixer.engine.renderOffline(AVAudioFrameCount(count), to: output)
            precondition(status == .success)
            let samples = output.floatChannelData![0]
            for i in 0..<count {
                let expected: Float = (start + i) % 1000 == 0 ? 0.375 : 0
                precondition(abs(samples[i] - expected) < 0.0001, "Long render drift at \(start + i)")
            }
        }
        for i in 1...20 {
            let target = i * 7123457 % 28000000
            session.seek(to: Int64(target))
            try verify(target, 4096)
        }
        session.seek(to: 0)
        for start in stride(from: 0, to: 28800000, by: 4096) {
            try verify(start, min(4096, 28800000 - start))
        }
        for _ in 0..<10 where session.playing {
            _ = try mixer.engine.renderOffline(512, to: output)
            try await Task.sleep(for: .milliseconds(10))
        }
        precondition(!session.playing && session.position == session.length, "Natural end did not stop")
        print("PASS: 10 minutes, 20 seeks, six identical signals, exact impulse alignment and natural end")
    }

    @MainActor static func checkInputRouting(_ folder: URL) async throws {
        let mixer = StemMixer()
        let engine = mixer.engine
        let input = AVAudioPlayerNode()
        let backing = AVAudioPlayerNode()
        let matrix = try await InstrumentMonitor.makeUnit()
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 4)!
        let four = AVAudioFormat(standardFormatWithSampleRate: 48000, channelLayout: layout)
        let stereo = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        try engine.enableManualRenderingMode(.offline, format: stereo, maximumFrameCount: 512)
        let session = PlayerSession(mixer: mixer)
        session.loadFolder(folder)
        for node in [input, backing, matrix] as [AVAudioNode] { engine.attach(node) }
        engine.connect(input, to: matrix, format: four)
        engine.connect(matrix, to: engine.mainMixerNode, format: stereo)
        engine.connect(backing, to: engine.mainMixerNode, format: stereo)
        func schedule(_ player: AVAudioPlayerNode, _ format: AVAudioFormat, _ values: [Float]) {
            let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32768)!
            b.frameLength = b.frameCapacity
            for (channel, value) in values.enumerated() {
                b.floatChannelData![channel].update(repeating: value, count: Int(b.frameLength))
            }
            player.scheduleBuffer(b)
        }
        schedule(input, four, [0.1, 0.2, 0.3, 0.4])
        schedule(backing, stereo, [0.01, 0.02])
        let route = InstrumentMonitor(unit: matrix, channels: 4)
        route.enableMeter()
        engine.prepare()
        try route.route(channel: 1, gain: 0)
        try engine.start()
        try route.route(channel: 1, gain: 0.5)
        defer { engine.stop() }
        input.play()
        backing.play()
        let output = AVAudioPCMBuffer(pcmFormat: stereo, frameCapacity: 512)!
        for (channel, gain, expected) in [(1, Float(0.5), Float(0.05)), (2, 0.5, 0.1), (2, 0, 0)] {
            if channel != 1 { try route.route(channel: channel, gain: gain) }
            // Allow the matrix and player volume ramps to settle.
            for _ in 0..<4 {
                let status = try engine.renderOffline(512, to: output)
                precondition(status == .success)
            }
            guard let level = route.inputLevel(channel: channel), level > -60, level < 0 else { fatalError("missing input meter") }
            guard let post = route.outputLevel() else { fatalError("missing monitor meter") }
            if gain > 0 {
                precondition(SignalLevel(post).segments > 0 && post < level, "gain: \(level), \(post)")
            }
            for side in 0..<2 {
                let value = output.floatChannelData![side][511]
                precondition(abs(value - expected - Float(side + 1) * 0.01) < 0.0001, "unexpected monitor mix: \(value)")
            }
        }
        let shifted = InstrumentMonitor(unit: matrix, channels: 4, offset: 2)
        try shifted.route(channel: 1, gain: 0.5)
        for _ in 0..<4 {
            let status = try engine.renderOffline(512, to: output)
            precondition(status == .success)
        }
        precondition(abs(output.floatChannelData![0][511] - 0.16) < 0.0001, "shifted mix: \(output.floatChannelData![0][511])")
        // The six stems contain clicks. The extra stereo reference and synthetic
        // live input share the final mixer but must not follow the backing Master.
        session.play()
        func verify(master: Float, monitor: Float) throws {
            session.setMasterVolume(master)
            try shifted.route(channel: 1, gain: 0.5, outputVolume: monitor)
            // Allow the matrix and player volume ramps to settle.
            for _ in 0..<4 {
                let status = try engine.renderOffline(512, to: output)
                precondition(status == .success)
            }
            for side in 0..<2 {
                let reference = Float(side + 1) * 0.01
                for frame in 0..<512 {
                    let phase = frame % 256
                    let stem: Float = phase <= 80 && phase % 16 == 0 ? 0.125 * master : 0
                    let expected = reference + 0.15 * monitor + stem
                    let actual = output.floatChannelData![side][frame]
                    precondition(abs(actual - expected) < 0.0001, "independent monitor at \(frame): \(actual) vs \(expected)")
                }
            }
        }
        try verify(master: 1, monitor: 1)
        try verify(master: 0.5, monitor: 2)
        try verify(master: 0.5, monitor: 1)
        try verify(master: 0, monitor: 1)
        session.seek(to: 0)
        try verify(master: 0, monitor: 0.25)
        try verify(master: 1, monitor: 0)
        try verify(master: 1, monitor: 1)
        print("PASS: six-stem Master, live output and stereo reference remain independent")
        // Allow the native average-power meters to decay after the buffers end.
        for _ in 0..<192 {
            let status = try engine.renderOffline(512, to: output)
            precondition(status == .success)
        }
        guard let quiet = shifted.outputLevel(), let silent = shifted.inputLevel(channel: 1) else { fatalError("missing levels") }
        precondition(SignalLevel(quiet).segments == 0 && SignalLevel(silent).segments == 0, "silence: \(quiet), \(silent)")
        print("PASS: meter range, gain attenuation and silence")
        print("PASS: four-channel input selection, stereo monitor gain and independent backing")
    }
}
