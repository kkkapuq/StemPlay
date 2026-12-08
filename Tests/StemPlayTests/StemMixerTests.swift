import AVFoundation

@main
enum StemMixerTests {
    static func main() throws {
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
        print("PASS: six aligned stems, independent track gains and mutes")
    }
}
