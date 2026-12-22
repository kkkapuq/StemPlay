import AVFoundation

extension StemMixerTests {
    @MainActor static func checkTempo(_ root: URL) async throws {
        let store = ProjectStore(root: root)
        let rate = 48000
        let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2)!
        let stage = root.appendingPathComponent("tempo")
        let stems = stage.appendingPathComponent("stems")
        try FileManager.default.createDirectory(at: stems, withIntermediateDirectories: true)
        let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(rate))!
        input.frameLength = input.frameCapacity
        let l = input.floatChannelData![0], r = input.floatChannelData![1]
        for stem in Stem.allCases {
            var settings = format.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            let file = try AVAudioFile(forWriting: stems.appendingPathComponent(stem.rawValue + ".wav"), settings: settings)
            for i in 0..<rate {
                l[i] = stem == .vocals ? 0.5 * Float(sin(2 * Double.pi * 440 * Double(i) / Double(rate))) : 0
                let phase = i % (rate / 2)
                r[i] = stem == .drums && phase < 480 ? 0.8 * Float(sin(Double(phase) * 0.31)) : 0
            }
            for _ in 0..<12 { try file.write(from: input) }
            file.close()
        }
        let song = try await store.commit(stage: stage, source: URL(fileURLWithPath: "tempo.wav"), key: "tempo")
        let mixer = StemMixer()
        try mixer.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        let session = PlayerSession(mixer: mixer, projectRoot: root)
        func open(_ url: URL) async throws {
            session.openProject(url)
            while session.opening != nil { try await Task.sleep(for: .milliseconds(5)) }
            precondition(session.project?.folder.lastPathComponent == url.lastPathComponent, session.message)
        }
        let quiet = root.appendingPathComponent("quiet")
        let quietStems = quiet.appendingPathComponent("stems")
        try FileManager.default.createDirectory(at: quietStems, withIntermediateDirectories: true)
        for stem in Stem.allCases {
            try FileManager.default.copyItem(at: song.stems.appendingPathComponent("bass.wav"),
                                             to: quietStems.appendingPathComponent(stem.rawValue + ".wav"))
        }
        let silent = try await store.commit(stage: quiet, source: URL(fileURLWithPath: "quiet.wav"), key: "quiet")
        try await open(silent.folder)
        session.toggleClick()
        while session.analyzingBeats { try await Task.sleep(for: .milliseconds(5)) }
        precondition(session.problem != nil && !session.clickEnabled && session.grid == nil)
        session.acknowledgeProblem()
        precondition(session.markBars(start: 0, end: 384000, bars: 4))
        precondition(session.grid?.bpm == 120 && session.clickEnabled)
        session.restoreBeatGrid()
        precondition(!session.clickEnabled && session.grid == nil)
        session.setTempoFollowing(true)
        while session.analyzingTempo { try await Task.sleep(for: .milliseconds(5)) }
        precondition(session.tempo == nil && session.playbackSpeed == 1 && session.message.contains("일정한 박자"))
        try await open(song.folder)
        session.setTempoFollowing(true)
        precondition(session.analyzingTempo)
        session.setTempoFollowing(false)
        precondition(!session.analyzingTempo)
        precondition(session.tempo == nil && session.playbackSpeed == 1)
        print("PASS: silent song fallback and cancelled tempo analysis")
        session.setTempoFollowing(true)
        while session.analyzingTempo { try await Task.sleep(for: .milliseconds(5)) }
        precondition(session.followsTempo && session.tempo?.reference == 120, session.message)
        let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
        func render(_ count: Int) throws -> ([Float], [Float]) {
            var tone: [Float] = [], clicks: [Float] = []
            while tone.count < count {
                let frames = min(512, count - tone.count)
                let status = try mixer.engine.renderOffline(UInt32(frames), to: out)
                precondition(status == .success)
                tone.append(contentsOf: UnsafeBufferPointer(start: out.floatChannelData![0], count: frames))
                clicks.append(contentsOf: UnsafeBufferPointer(start: out.floatChannelData![1], count: frames))
            }
            return (tone, clicks)
        }
        for bpm in [90, 180, 120] {
            if bpm == 120 { session.setTempoFollowing(false) }
            else { session.setTempoBPM(bpm) }
            session.seek(to: 0)
            session.play()
            let seconds = 12 * 120 / bpm
            let (tone, clicks) = try render(rate * seconds)
            let middle = rate * seconds / 2
            let hz = (middle..<(middle + rate)).filter { tone[$0] > 0 && tone[$0 - 1] <= 0 }.count
            var beats: [Int] = []
            for i in clicks.indices where abs(clicks[i]) > 0.035 {
                if i - (beats.last ?? -rate) > rate / 5 { beats.append(i) }
            }
            let interval = Double((beats.last ?? 0) - (beats.first ?? 0)) / Double(max(1, beats.count - 1))
            precondition(abs(hz - 440) <= 4 && beats.count == 24)
            precondition(abs(interval * Double(bpm) / Double(rate * 60) - 1) <= 0.01)
            precondition(mixer.currentFrame == session.length)
            _ = try render(512)
            for _ in 0..<100 where session.playing { try await Task.sleep(for: .milliseconds(5)) }
            precondition(!session.playing && session.position == session.length)
            print("PASS: \(bpm) BPM, \(hz) Hz, \(seconds)s, \(beats.count) beats")
        }
        session.setTempoFollowing(true)
        session.setTempoBPM(90)
        session.seek(to: Int64(rate))
        session.play()
        _ = try render(rate)
        session.pause()
        precondition(session.position == 84000)
        session.play()
        _ = try render(rate)
        session.setTempoBPM(180)
        precondition(session.playing && session.position == 120000)
        _ = try render(rate)
        session.pause()
        precondition(session.position == 192000)
        session.setTempoBPM(90)
        session.flushSaves()
        try await open(song.folder)
        precondition(session.followsTempo && session.tempo?.target == 90)
        print("PASS: tempo resume, live change, position and v1 persistence")

        // A quarter second of source spans a third of a second at 90 BPM.
        session.seek(to: 24000, selectingTo: 36000)
        let capture = TakeCapture(rate: Double(rate), channel: 0)
        session.startRecording { capture }
        for _ in 0..<200 where !session.recording { try await Task.sleep(for: .milliseconds(5)) }
        precondition(session.recording, session.message)
        session.setTempoFollowing(false)
        session.setTempoBPM(180)
        precondition(session.playbackSpeed == 0.75)
        let block = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
        block.frameLength = 4096
        block.floatChannelData![0].update(repeating: 0.3, count: 4096)
        for i in stride(from: 0, to: 20000, by: 4096) {
            let time = mixer.scheduledHost + AVAudioTime.hostTime(forSeconds: Double(i + 960) / Double(rate))
            capture.push(block, at: AVAudioTime(hostTime: time, sampleTime: Int64(i), atRate: Double(rate)))
        }
        _ = try render(16000 + 512)
        for _ in 0..<200 where session.takeBusy { try await Task.sleep(for: .milliseconds(5)) }
        precondition(!session.takeBusy && session.position == 24000 && session.takes.count == 1, session.message)
        let take = session.takes[0]
        precondition(take.recordedBPM == 90 && take.speed == 0.75 && take.startFrame == 24720)
        precondition(take.frames == 15040 && take.duration(at: 48000) == 11280)
        session.setMasterVolume(0)
        session.setTempoBPM(180)
        session.seek(to: 0)
        session.play()
        let accelerated = try render(32000).0
        session.pause()
        let peak = accelerated[18000..<21600].map(abs).max()!
        precondition(peak > 0.12 && accelerated[0..<13500].allSatisfy { abs($0) < 0.001 })
        session.setTempoFollowing(false)
        session.flushSaves()
        let destination = root.appendingPathComponent("tempo.stemplay")
        session.savePackage(to: destination)
        while session.opening != nil { try await Task.sleep(for: .milliseconds(5)) }
        try await open(destination)
        precondition(!session.followsTempo && session.playbackSpeed == 1 && session.tempo?.target == 180)
        precondition(session.takes.first == take)
        session.restoreTempo(of: 0)
        precondition(session.playbackSpeed == 0.75 && session.tempo?.target == 90)
        session.seek(to: 24720)
        session.play()
        let original = try render(512).0
        precondition(original.allSatisfy { abs($0 - 0.3) < 0.0001 })
        session.stop()
        session.flushSaves()
        try await open(destination)
        precondition(session.playbackSpeed == 0.75 && session.takes.first == take)
        print("PASS: tempo-locked range capture, late input, playback conversion and v2 recall")

        session.setTempoFollowing(false)
        session.seek(to: take.position, selectingTo: 36000)
        let second = TakeCapture(rate: Double(rate), channel: 0)
        session.startRecording { second }
        for _ in 0..<200 where !session.recording { try await Task.sleep(for: .milliseconds(5)) }
        precondition(session.recording, session.message)
        for i in stride(from: 0, to: 11280, by: 4096) {
            let time = mixer.scheduledHost + AVAudioTime.hostTime(forSeconds: Double(i) / Double(rate))
            second.push(block, at: AVAudioTime(hostTime: time, sampleTime: Int64(i), atRate: Double(rate)))
        }
        _ = try render(11280 + 512)
        for _ in 0..<200 where session.takeBusy { try await Task.sleep(for: .milliseconds(5)) }
        precondition(session.takes.count == 2 && session.takes[1].recordedBPM == nil)
        precondition(session.takes[1].duration(at: 48000) == take.duration(at: 48000))
        session.setSimultaneous(true)
        session.restoreTempo(of: 0)
        // Play immediately after recording. Both takes must return at A at 90 BPM.
        session.play()
        let repeated = try render(15040 * 2).0
        session.refreshPosition()
        precondition(session.position == take.position && session.previewingSelection)
        precondition(repeated[(15040 + 4096)..<(15040 + 11000)].map(abs).max()! > 0.45)
        session.stop()
        session.clearLoop()
        session.play()
        let both = try render(20000).0
        session.pause()
        precondition(both[4096..<11000].map(abs).max()! > 0.45)
        precondition(both[18500...].allSatisfy { abs($0) < 0.001 })
        session.restoreTempo(of: 1)
        precondition(!session.followsTempo && session.playbackSpeed == 1)
        session.flushSaves()
        var invalid = try await store.readProject(destination)
        invalid.practice.takes[0].recordedBPM = 91
        try ProjectStore.writePractice(invalid)
        do {
            _ = try await store.readProject(destination)
            preconditionFailure("Mismatched take tempo was accepted")
        } catch let error as PlaybackError {
            precondition(error.localizedDescription.contains("녹음 템포"))
        }
        print("PASS: simultaneous takes at different tempos and invalid metadata rejection")
    }
}
