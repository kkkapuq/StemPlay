import AVFoundation

extension StemMixerTests {
    @MainActor static func checkTakes(_ folder: URL) async throws {
        let store = ProjectStore(root: folder)
        let stage = folder.appendingPathComponent("stage")
        let stems = stage.appendingPathComponent("stems")
        let fm = FileManager.default
        try fm.createDirectory(at: stems, withIntermediateDirectories: true)
        for stem in Stem.allCases {
            let name = stem.rawValue + ".wav"
            try fm.copyItem(at: folder.appendingPathComponent(name), to: stems.appendingPathComponent(name))
        }
        let source = try await store.commit(stage: stage, source: URL(fileURLWithPath: "test.wav"), key: "takes")
        let destination = folder.appendingPathComponent("practice.stemplay")
        var project = try await store.savePackage(source, to: destination)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
        input.frameLength = 4096
        let start = AVAudioTime.hostTime(forSeconds: 2)
        for number in 1...2 {
            let stream = TakeCapture(rate: 48000, channel: 1)
            for i in 0..<4096 {
                input.floatChannelData![0][i] = 0.75
                input.floatChannelData![1][i] = (i - 240) % 128 == 0 ? Float(number) / 4 : 0
            }
            stream.push(input, at: AVAudioTime(hostTime: start - AVAudioTime.hostTime(forSeconds: 0.005),
                                               sampleTime: 0, atRate: 48000))
            stream.finish(at: start + AVAudioTime.hostTime(forSeconds: 0.06))
            project = try await store.record(stream, in: project, start: start, songFrame: 1000)
        }
        // A discontinuous input must not replace either complete take.
        let broken = TakeCapture(rate: 48000, channel: 1)
        broken.push(input, at: AVAudioTime(hostTime: start, sampleTime: 0, atRate: 48000))
        broken.push(input, at: AVAudioTime(hostTime: start, sampleTime: 4097, atRate: 48000))
        broken.finish(at: start + AVAudioTime.hostTime(forSeconds: 0.12))
        do {
            _ = try await store.record(broken, in: project, start: start, songFrame: 1000)
            preconditionFailure("discontinuous recording accepted")
        } catch let error as PlaybackError { precondition(error.message.contains("끊겨")) }
        let recovered = try await store.readProject(destination)
        let entries = try fm.contentsOfDirectory(atPath: destination.appendingPathComponent("takes").path)
        precondition(entries.count == 2 && recovered.manifest.practice == project.manifest.practice)
        // 44.1 kHz input begins 10 ms after a 48 kHz song's requested origin.
        // Feed more blocks than the queue can hold without a concurrent consumer.
        let other = try await store.savePackage(project, to: folder.appendingPathComponent("rate.stemplay"))
        let stream = TakeCapture(rate: 44100, channel: 0)
        let mono = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        let block = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 128)!
        block.frameLength = 128
        let writing = Task {
            try await store.record(stream, in: other, start: start, songFrame: 480)
        }
        for i in 0..<48 {
            let sample = i * 128
            let host = start + AVAudioTime.hostTime(forSeconds: 0.01 + Double(sample) / 44100)
            for j in 0..<128 { block.floatChannelData![0][j] = Float(sample + j) / 8192 }
            stream.push(block, at: AVAudioTime(hostTime: host, sampleTime: Int64(sample), atRate: 44100))
            try await Task.sleep(for: .milliseconds(2))
        }
        stream.finish(at: start + AVAudioTime.hostTime(forSeconds: 0.15))
        stream.push(block, at: AVAudioTime(hostTime: start + AVAudioTime.hostTime(forSeconds: 0.01 + 6144.0 / 44100),
                                         sampleTime: 6144, atRate: 44100))
        let result = try await writing.value
        let take = result.manifest.practice!.takes.last!
        precondition(take.rate == 44100 && take.startFrame == 960 && take.frames == 6174)
        let recorded = try AVAudioFile(forReading: result.folder.appendingPathComponent(take.path))
        let samples = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 6174)!
        try recorded.read(into: samples)
        for i in 0..<6144 { precondition(samples.floatChannelData![0][i] == Float(i) / 8192) }
        print("PASS: 44.1 kHz capture to 48 kHz song, delayed onset, queue wrap and trailing block")
        try await checkMixedRates(result, format: format)
        let copied = folder.appendingPathComponent("copy.stemplay")
        _ = try await store.savePackage(project, to: copied)
        try fm.removeItem(at: destination)
        let mixer = StemMixer()
        try mixer.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        let session = PlayerSession(mixer: mixer, projectRoot: folder)
        session.openProject(copied)
        while session.opening != nil { try await Task.sleep(for: .milliseconds(5)) }
        precondition(session.takes.count == 2 && session.selectedTake == 1, session.message)
        precondition(session.takes.allSatisfy { $0.frames == 2880 && $0.startFrame == 1000 })
        let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
        func render(_ start: Int, _ number: Int) throws {
            let status = try mixer.engine.renderOffline(512, to: output)
            precondition(status == .success)
            for i in 0..<512 {
                let frame = start + i
                let phase = frame % 256
                let backing: Float = phase <= 80 && phase % 16 == 0 ? 0.125 : 0
                let click: Float = (1000..<3880).contains(frame) && (frame - 1000) % 128 == 0 ? Float(number)/4 : 0
                let value = output.floatChannelData![0][i]
                let expected = backing * session.mix.masterVolume + click * session.takeVolume
                precondition(abs(value - expected) < 0.0001, "frame \(frame) got \(value), expected \(expected)")
            }
        }
        precondition(session.takeVolume == 1)
        session.setTakeVolume(0.25)
        session.setMonitorVolume(0)
        session.setMasterVolume(0.8)
        session.seek(to: 777)
        session.play()
        try render(777, 2)
        session.pause()
        session.play()
        try render(1289, 2)
        session.seek(to: 2097)
        try render(2097, 2)
        session.selectTake(0)
        precondition(session.takeVolume == 1)
        try render(2609, 1)
        session.pause()
        session.setTakeVolume(0.75)
        session.setMasterVolume(0)
        session.seek(to: 3700)
        session.play()
        try render(3700, 1)
        session.selectTake(1)
        precondition(session.takeVolume == 0.25)
        session.seek(to: 1000)
        try render(1000, 2)
        session.pause()
        session.setMasterVolume(1)
        session.setTakeVolume(0)
        session.seek(to: 1000)
        session.play()
        try render(1000, 2)
        session.selectTake(nil)
        session.setTakeVolume(0.9)
        session.seek(to: 1000)
        try render(1000, 0)
        session.stop()
        session.selectTake(0)
        session.flushSaves()
        let reopened = try await store.readProject(copied)
        precondition(reopened.manifest.practice?.selection == 0)
        precondition(reopened.practice.takes.map(\.playbackVolume) == [0.75, 0])
        precondition(reopened.manifest.monitorVolume == 0 && session.takeVolume == 0.75)
        print("PASS: independent take playback at zero backing Master, silent take with full backing, per-take recall")
        let first = copied.appendingPathComponent(session.takes[0].path)
        let handle = try FileHandle(forWritingTo: first)
        try handle.seek(toOffset: 512)
        try handle.write(contentsOf: Data([0x7F]))
        try handle.close()
        do {
            _ = try await store.readProject(copied)
            preconditionFailure("damaged take accepted")
        } catch let error as PlaybackError { precondition(error.message.contains("손상")) }
        print("PASS: interrupted recording recovery, persisted selection and damaged take rejection")
        print("PASS: two isolated mono takes, package copy, restart, start, seek, resume, selection and end")
    }
}
