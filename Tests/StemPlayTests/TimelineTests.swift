import AVFoundation

extension StemMixerTests {
    @MainActor static func checkTimeline(_ folder: URL) async throws {
        let peaks = try await WaveformReader.song(folder)
        for (i, stem) in Stem.allCases.enumerated() {
            let track = peaks.tracks[stem]!
            precondition(track.count == 4096 && track.firstIndex(of: 0.5) == i * 8)
            precondition(peaks.backing[i * 8] == 0.5 && peaks.backing[i * 8 + 1] == 0)
        }
        let store = ProjectStore(root: folder)
        let stage = folder.appendingPathComponent("timeline")
        let stems = stage.appendingPathComponent("stems")
        let fm = FileManager.default
        try fm.createDirectory(at: stems, withIntermediateDirectories: true)
        for stem in Stem.allCases {
            let name = stem.rawValue + ".wav"
            try fm.copyItem(at: folder.appendingPathComponent(name), to: stems.appendingPathComponent(name))
        }
        let song = try await store.commit(stage: stage, source: URL(fileURLWithPath: "timeline.wav"), key: "timeline")
        let package = try await store.savePackage(song, to: folder.appendingPathComponent("timeline.stemplay"))
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        for source in [song, package] {
            let mixer = StemMixer()
            try mixer.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
            let session = PlayerSession(mixer: mixer, projectRoot: folder)
            session.openProject(source.folder)
            while session.opening != nil { try await Task.sleep(for: .milliseconds(5)) }
            precondition(source.manifest.masterVolume == nil && session.mix.masterVolume == 1)
            precondition(source.manifest.monitorVolume == nil && session.mix.monitorVolume == 1)
            session.seek(to: 3301, selectingTo: 512)
            precondition(session.position == 512 && session.recordingRange == 512..<3301 && !session.takeBusy)
            session.seek(to: 1024)
            precondition(session.recordingRange == nil && session.position == 1024)
            session.seek(to: 512, selectingTo: 3301)
            for number in 1...2 {
                let capture = TakeCapture(rate: 48000, channel: 0)
                session.startRecording { capture }
                for _ in 0..<100 where !session.recording { try await Task.sleep(for: .milliseconds(5)) }
                precondition(session.recording && session.playing, session.message)
                let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
                input.frameLength = 4096
                input.floatChannelData![0].update(repeating: 0.375, count: 4096)
                capture.push(input, at: AVAudioTime(hostTime: mixer.scheduledHost, sampleTime: 0, atRate: 48000))
                for stem in Stem.allCases { session.setVolume(Float(number) / 4, for: stem) }
                let master: Float = number == 1 ? 0.8 : 0.5
                session.setMasterVolume(master)
                let monitor: Float = number == 1 ? 0.125 : 2
                session.setMonitorVolume(monitor)
                session.setMuted(true, for: .bass)
                if number == 2 {
                    session.deleteTake(0)
                    session.moveTake(0, to: 1)
                    precondition(session.activeTakes == [0] && session.takes[0].position == 512)
                }
                session.seek(to: 0)
                let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
                for block in 0..<7 {
                    let status = try mixer.engine.renderOffline(512, to: output)
                    precondition(status == .success)
                    for index in 0..<512 {
                        let frame = 512 + block * 512 + index
                        let phase = frame % 256
                        let audible = frame < 3301 && phase <= 80 && phase != 32 && phase % 16 == 0
                        let value = output.floatChannelData![0][index]
                        let base: Float = audible ? 0.125 * Float(number) / 4 : 0
                        precondition(abs(value - base * master) < 0.0001,
                                     "recording mix at frame \(frame): \(value)")
                    }
                }
                for _ in 0..<200 where session.takeBusy { try await Task.sleep(for: .milliseconds(5)) }
                precondition(!session.takeBusy && !session.playing && session.position == 512, session.message)
                precondition(session.recordingRange == 512..<3301 && session.takes.count == number, session.message)
                precondition(session.takeVolume == 1)
                session.setTakeVolume(Float(number) / 4)
                session.flushSaves()
                let reopened = try await store.readProject(source.folder)
                precondition(reopened.manifest.masterVolume == master)
                precondition(reopened.manifest.monitorVolume == monitor)
                precondition(reopened.practice.takes.last?.playbackVolume == Float(number) / 4)
                precondition(reopened.practice.takes.count == number && reopened.practice.selection == number - 1)
                precondition(reopened.manifest.tracks.values.allSatisfy { $0.volume == Float(number) / 4 })
                precondition(reopened.manifest.tracks["bass"]!.mute)
                let take = reopened.practice.takes.last!
                precondition(take.startFrame == 512 && take.frames == 2789)
                let data = try await WaveformReader.take(source.folder.appendingPathComponent(take.path))
                precondition(data.count == 2789 && data.allSatisfy { $0 == 0.375 })
            }
            // If input preparation fails, resume the previous playback position
            // rather than jumping to the start of the selected recording range.
            session.seek(to: 512, selectingTo: 3301)
            session.play()
            let rendered = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
            let status = try mixer.engine.renderOffline(512, to: rendered)
            precondition(status == .success)
            session.startRecording { throw PlaybackError(message: "입력 준비 실패") }
            for _ in 0..<200 where session.takeBusy { try await Task.sleep(for: .milliseconds(5)) }
            precondition(session.playing && session.position == 1024 && session.message.contains("입력 준비 실패"))
            precondition(session.takes.count == 2)
            session.pause()
            // Changing routes mid-take must keep both completed files and the latest mix.
            session.seek(to: 1024)
            session.startRecording { TakeCapture(rate: 48000, channel: 0) }
            for _ in 0..<100 where !session.recording { try await Task.sleep(for: .milliseconds(5)) }
            precondition(session.recording && session.position == 1024)
            session.setVolume(0.75, for: .guitar)
            session.selectDevice("disconnected", input: true)
            for _ in 0..<200 where session.takeBusy { try await Task.sleep(for: .milliseconds(5)) }
            session.flushSaves()
            let restored = try await store.readProject(source.folder)
            precondition(!session.takeBusy && restored.practice.takes.count == 2 && restored.practice.selection == 1)
            precondition(restored.manifest.tracks["guitar"]?.volume == 0.75)
            let files = try fm.contentsOfDirectory(atPath: source.folder.appendingPathComponent("takes").path)
            precondition(files.count == 2)
            let playback = StemMixer()
            try playback.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
            let fresh = PlayerSession(mixer: playback, projectRoot: folder)
            fresh.openProject(source.folder)
            while fresh.opening != nil { try await Task.sleep(for: .milliseconds(5)) }
            precondition(fresh.mix.masterVolume == 0.5 && fresh.mix.linkedVolume(for: .guitar) == 0.375)
            precondition(fresh.takes.count == 2 && fresh.selectedTake == 1)
            precondition(!fresh.monitoring && fresh.mix.monitorVolume == 2 && fresh.takeVolume == 0.5)
            fresh.selectTake(0)
            precondition(fresh.takeVolume == 0.25)
            fresh.setMasterVolume(1)
            precondition(fresh.mix.linkedVolume(for: .guitar) == 0.75)
            fresh.flushSaves()
            try await checkMultiTake(fresh, mixer: playback, source: source)
        }
        print("PASS: six waveforms, range selection, exact backing stop, live mix, two isolated takes and v1/package reopen")
    }

    static func checkTenSeconds(_ folder: URL) async throws {
        let stage = folder.appendingPathComponent("range")
        let stems = stage.appendingPathComponent("stems")
        let fm = FileManager.default
        try fm.createDirectory(at: stems, withIntermediateDirectories: true)
        let url = stems.appendingPathComponent("vocals.wav")
        let mono = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
        let silence = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 44100)!
        silence.frameLength = 44100
        silence.floatChannelData![0].update(repeating: 0, count: 44100)
        let file = try AVAudioFile(forWriting: url, settings: mono.settings)
        for _ in 0..<91 { try file.write(from: silence) }
        file.close()
        for stem in Stem.allCases where stem != .vocals {
            try fm.linkItem(at: url, to: stems.appendingPathComponent(stem.rawValue + ".wav"))
        }
        let store = ProjectStore(root: folder)
        var song = try await store.commit(stage: stage, source: url, key: "range")
        for (rate, seconds) in [(44100, 10), (48000, 10), (48000, 5)] {
            let capture = TakeCapture(rate: Double(rate), channel: 0)
            let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4096)!
            buffer.frameLength = 4096
            buffer.floatChannelData![0].update(repeating: 0.25, count: 4096)
            let start = AVAudioTime.hostTime(forSeconds: 1)
            capture.finish(at: start + AVAudioTime.hostTime(forSeconds: seconds == 5 ? 5 : 11))
            let source = song
            async let result = store.record(capture, in: source, start: start, songFrame: 80 * 44100, until: 90 * 44100)
            for sample in stride(from: 0, to: seconds * rate, by: 4096) {
                let host = start + AVAudioTime.hostTime(forSeconds: Double(sample) / Double(rate))
                capture.push(buffer, at: AVAudioTime(hostTime: host, sampleTime: Int64(sample), atRate: Double(rate)))
                try await Task.sleep(for: .milliseconds(2))
            }
            song = try await result
            let take = song.practice.takes.last!
            precondition(take.startFrame == 80 * 44100 && take.frames == seconds * rate)
            let peaks = try await WaveformReader.take(song.folder.appendingPathComponent(take.path))
            precondition(peaks.count > 4000 && peaks.allSatisfy { $0 == 0.25 })
            print("PASS: 1:20–1:30, \(rate) Hz input, \(take.frames) frames, \(seconds)s")
        }
    }
}
