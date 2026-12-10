import AVFoundation

@main
enum StemMixerTests {
    @MainActor static func main() async throws {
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
        try await checkInputRouting()
        print("PASS: six aligned stems, independent track gains and mutes")
    }

    static func checkInputRouting() async throws {
        let engine = AVAudioEngine()
        let input = AVAudioPlayerNode()
        let backing = AVAudioPlayerNode()
        let matrix = try await InstrumentMonitor.makeUnit()
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 4)!
        let four = AVAudioFormat(standardFormatWithSampleRate: 44100, channelLayout: layout)
        let stereo = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        try engine.enableManualRenderingMode(.offline, format: stereo, maximumFrameCount: 512)
        for node in [input, backing, matrix] as [AVAudioNode] { engine.attach(node) }
        engine.connect(input, to: matrix, format: four)
        engine.connect(matrix, to: engine.mainMixerNode, format: stereo)
        engine.connect(backing, to: engine.mainMixerNode, format: stereo)
        func schedule(_ player: AVAudioPlayerNode, _ format: AVAudioFormat, _ values: [Float]) {
            let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
            b.frameLength = b.frameCapacity
            for (channel, value) in values.enumerated() {
                b.floatChannelData![channel].update(repeating: value, count: 4096)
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
            for _ in 0..<2 {
                let status = try engine.renderOffline(512, to: output)
                precondition(status == .success)
            }
            guard let level = route.inputLevel(channel: channel), level > -60, level < 0 else { fatalError("missing input meter") }
            if gain > 0 { precondition((route.outputLevel() ?? -120) > -60) }
            for side in 0..<2 {
                let value = output.floatChannelData![side][511]
                precondition(abs(value - expected - Float(side + 1) * 0.01) < 0.0001, "unexpected monitor mix: \(value)")
            }
        }
        print("PASS: four-channel input selection, stereo monitor gain and independent backing")
    }
}
