import AVFoundation

extension StemMixerTests {
    @MainActor static func checkMetronome(_ folder: URL) async throws {
        let long = BeatGrid(bpm: 115, origin: 4800)
        let at67 = Int64(long.frame(66 * 4, rate: 48000).rounded()) + 300
        let aligned = long.aligning(at67, rate: 48000)
        precondition(aligned.beat(at: at67, rate: 48000) == 66 * 4)
        precondition(BeatGrid.pulse(-1) == 3)
        for rate in [44100, 48000] {
            let store = ProjectStore(root: folder)
            let stage = folder.appendingPathComponent("metro-\(rate)")
            let stems = stage.appendingPathComponent("stems")
            try FileManager.default.createDirectory(at: stems, withIntermediateDirectories: true)
            let format = AVAudioFormat(standardFormatWithSampleRate: Double(rate), channels: 2)!
            var settings = format.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(2 * rate))!
            buffer.frameLength = buffer.frameCapacity
            for stem in Stem.allCases {
                let url = stems.appendingPathComponent(stem.rawValue + ".wav")
                let file = try AVAudioFile(forWriting: url, settings: settings)
                for i in 0..<(rate * 2) {
                    let t = i - rate / 4
                    let phase = t % (rate / 2)
                    let signal = Float(sin(Double(phase) * 0.25)) * (t < rate / 2 ? 0.85 : 0.31)
                    buffer.floatChannelData![0][i] = stem == .drums && t >= 0 && phase < 420 ? signal : 0
                    buffer.floatChannelData![1][i] = 0
                }
                for _ in 0..<6 { try file.write(from: buffer) }
                file.close()
            }
            let song = try await store.commit(stage: stage, source: URL(fileURLWithPath: "click.wav"), key: "click-\(rate)")
            let mixer = StemMixer()
            try mixer.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
            let s = PlayerSession(mixer: mixer, projectRoot: folder)
            func open(_ folder: URL) async throws {
                s.openProject(folder)
                while s.opening != nil { try await Task.sleep(for: .milliseconds(4)) }
                precondition(s.problem == nil && !s.clickEnabled, s.message)
            }
            func render(_ count: Int) throws -> [Float] {
                var result: [Float] = []
                while result.count < count {
                    let frames = min(512, count - result.count)
                    let status = try mixer.engine.renderOffline(UInt32(frames), to: buffer)
                    precondition(status == .success)
                    result.append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![1], count: frames))
                }
                return result
            }
            func peak(_ samples: [Float], at start: Int = 0) -> Float {
                samples[start..<(start+Int(0.055 * Double(rate)))].map(abs).max()!
            }
            try await open(song.folder)
            s.toggleClick()
            s.toggleClick()
            precondition(!s.analyzingBeats && !s.clickEnabled && s.grid == nil)
            s.setMasterVolume(0)
            s.play()
            _ = try render(rate/10)
            s.toggleClick()
            while s.analyzingBeats { try await Task.sleep(for: .milliseconds(5)) }
            guard let grid = s.grid else { fatalError(s.message) }
            precondition(abs(grid.bpm - 120) < 0.2 && abs(grid.origin - Double(rate)/4) < 0.01 * Double(rate), "\(grid)")
            precondition(s.clickEnabled && !s.followsTempo && !grid.uncertain)
            let joined = try render(rate)
            precondition(s.playing && joined.map(abs).max()! > 0.2)
            s.stop()
            s.setClickVolume(1)
            s.seek(to: Int64(rate/4))
            s.markDownbeat()
            s.play()
            let beats = try render(2 * rate)
            for i in 0..<4 {
                let value = peak(beats, at: i * rate / 2)
                precondition(abs(value - (i == 0 ? 0.42 : 0.28)) < 0.002, "beat \(i) peak \(value) at \(rate)")
            }
            s.setClickVolume(0)
            let silent = try render(rate)
            precondition(silent.suffix(rate/2).allSatisfy { $0 == 0 })
            s.setClickVolume(0.5)
            let live = try render(rate)
            precondition(abs(peak(live, at: rate/2) - 0.14) < 0.001 && s.playing)
            s.toggleClick()
            precondition(!s.clickEnabled && s.metronome.volume == 0.5)
            _ = try render(rate/4)
            s.toggleClick()
            let mid = try render(rate/2)
            precondition(abs(peak(mid, at: rate/4) - 0.14) < 0.001,
                         "mid peak \(mid.map(abs).max()!) pos \(mid.firstIndex(where: {abs($0) > 0.01}) ?? -1) grid \(grid)")
            s.seek(to: Int64(rate * 5/4))
            let third = try render(rate)
            precondition(abs(peak(third)-0.14) < 0.001)
            s.pause()
            s.play()
            let bar = try render(rate/4)
            precondition(abs(peak(bar)-0.21) < 0.001)
            s.nudgeClick(10)
            let moved = try render(rate/2)
            precondition(abs(peak(moved, at: rate/4 + rate/100) - 0.14) < 0.001)
            s.pause()
            s.restoreBeatGrid()
            precondition(s.grid == grid)
            precondition(s.markBars(start: Int64(rate/4), end: Int64(rate/4 + 8*rate), bars: 4))
            s.setTempoFollowing(true)
            s.setTempoBPM(90)
            s.seek(to: Int64(rate/4))
            s.play()
            let slow = try render(2 * rate)
            precondition(abs(peak(slow, at: 2*rate/3) - 0.14) < 0.001)
            s.setAccent(false)
            let plain = try render(rate)
            precondition(abs(peak(plain, at: 2*rate/3) - 0.14) < 0.001)
            s.stop()
            s.nudgeClick(-10)
            s.setClickVolume(0)
            s.flushSaves()
            let saved = s.metronome
            try await open(song.folder)
            precondition(s.metronome == saved && s.metronome.volume == 0)
            let package = try await store.savePackage(s.project!, to: folder.appendingPathComponent("click-\(rate).stemplay"))
            try await open(package.folder)
            precondition(s.metronome == saved && s.metronome.milliseconds == -10)
            s.setTempoFollowing(false)
            let start = Int64(rate/4)
            s.seek(to: start, selectingTo: start + Int64(rate))
            for on in [false, true] {
                if on { s.toggleClick() }
                let take = TakeCapture(rate: Double(rate), channel: 0)
                s.startRecording { take }
                for _ in 0..<200 where !s.recording { try await Task.sleep(for: .milliseconds(5)) }
                precondition(s.recording && s.clickEnabled == on, s.message)
                s.setClickVolume(on ? 0.8 : 0.4)
                s.nudgeClick(10)
                precondition(s.grid == saved.grid(rate: Double(rate)))
                let input = [Float](repeating: 0.25, count: rate)
                take.push(input, count: rate, host: mixer.scheduledHost, sample: 0)
                let rendered = try render(rate + 512)
                precondition(on ? rendered.map(abs).max()! > 0.2 : rendered.allSatisfy { $0 == 0 })
                for _ in 0..<200 where s.takeBusy { try await Task.sleep(for: .milliseconds(5)) }
                precondition(!s.takeBusy && s.position == start, s.message)
                s.flushSaves()
                let reopened = try await store.readProject(package.folder)
                precondition(reopened.practice.metronome == s.metronome)
                let file = try AVAudioFile(forReading: package.folder.appendingPathComponent(reopened.practice.takes.last!.path))
                precondition(file.length == rate)
                let raw = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 4096)!
                while file.framePosition < file.length {
                    try file.read(into: raw)
                    precondition(raw.frameLength > 0)
                    precondition((0..<Int(raw.frameLength)).allSatisfy { raw.floatChannelData![0][$0] == 0.25 })
                }
            }
            var bad = s.project!
            bad.practice.metronome?.volume = 1.1
            try ProjectStore.writePractice(bad)
            let damaged = try? await store.readProject(package.folder)
            precondition(damaged == nil)
            print("PASS: metronome capture ON/OFF, live fader, raw samples, range stop and invalid package")
            print("PASS: metronome \(rate) Hz, phase, accents, gain, seek, resume, tempo, manual grid and v1/v2")
        }
    }
}
