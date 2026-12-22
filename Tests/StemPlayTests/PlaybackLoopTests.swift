import AVFoundation

extension StemMixerTests {
    @MainActor static func checkLoops(_ folder: URL) async throws {
        for rate in [44100, 48000] {
            let hz = Double(rate)
            let stage = folder.appendingPathComponent("ab-\(rate)")
            let stems = stage.appendingPathComponent("stems")
            try FileManager.default.createDirectory(at: stems, withIntermediateDirectories: true)
            let format = AVAudioFormat(standardFormatWithSampleRate: hz, channels: 2)!
            var settings = format.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: UInt32(rate))!
            let a = 3077, period = rate / 10 + 17, b = a + period
            func signal(_ frame: Int) -> Float { Float(frame % 257 + 1) / 1024 }
            buffer.frameLength = UInt32(rate)
            for (index, stem) in Stem.allCases.enumerated() {
                let file = try AVAudioFile(forWriting: stems.appendingPathComponent(stem.rawValue + ".wav"), settings: settings)
                for i in 0..<rate {
                    buffer.floatChannelData![0][i] = signal(i + index)
                    buffer.floatChannelData![1][i] = 0
                }
                for _ in 0..<6 { try file.write(from: buffer) }
                file.close()
            }
            let store = ProjectStore(root: folder)
            var saved = try await store.commit(stage: stage, source: URL(fileURLWithPath: "loop.wav"), key: "ab-\(rate)")
            for (start, count) in [(0,b+2048),(a+513,1700)] {
                let take = TakeCapture(rate: hz, channel: 0)
                let host = mach_absolute_time()
                let input = [Float](repeating: 0.125, count: count)
                take.push(input, count: count, host: host, sample: 0)
                take.finish(at: host + AVAudioTime.hostTime(forSeconds: Double(count)/hz))
                saved = try await store.record(take, in: saved, start: host, songFrame: Int64(start))
            }
            let mixer = StemMixer()
            try mixer.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
            let s = PlayerSession(mixer: mixer, projectRoot: folder)
            func open(_ folder: URL) async throws {
                s.openProject(folder)
                while s.opening != nil { try await Task.sleep(for: .milliseconds(5)) }
                precondition(!s.loopEnabled && s.problem == nil && s.position == 0, s.message)
            }
            func render(_ count: Int) throws -> ([Float],[Float]) {
                var l = [Float](), r = [Float]()
                while l.count < count {
                    let n = min(count - l.count,512)
                    // Offline renders can run hundreds of times faster than hardware.
                    // Give AVFoundation its asynchronous segment callback delivery time.
                    if l.count % 8192 == 0 { Thread.sleep(forTimeInterval: 0.003) }
                    let result = try mixer.engine.renderOffline(UInt32(n), to: buffer)
                    precondition(result == .success)
                    l.append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![0], count: n))
                    r.append(contentsOf: UnsafeBufferPointer(start: buffer.floatChannelData![1], count: n))
                }
                s.refreshPosition()
                return (l,r)
            }
            try await open(saved.folder)
            s.setSimultaneous(true)
            s.seek(to: Int64(a))
            s.play()
            let reference = try render(period).1
            precondition(reference[0] > 0.08 && reference[513] > reference[0])
            s.stop()
            s.toggleLoop()
            precondition(!s.loopEnabled && s.loopRange == nil)
            s.seek(to: Int64(b), selectingTo: Int64(a))
            let range = Int64(a)..<Int64(b)
            s.play()
            precondition(s.activeLoop == range && s.loopRange == nil)
            _ = try render(period - 1)
            precondition(s.position == b - 1)
            let preview = try render(period + 182).1
            precondition(s.position == a + 181 && s.recordingRange == range)
            for i in preview.indices {
                precondition(abs(preview[i] - reference[(period - 1 + i) % period]) < 0.0001)
            }
            s.pause()
            s.play()
            _ = try render(period)
            precondition(s.position == a + 181)
            s.stop()
            precondition(s.position == a && s.loopRange == nil)
            s.toggleLoop()
            precondition(s.activeLoop == range && s.recordingRange == nil)
            s.play()
            let (backing,takes) = try render(period * 100 + 181)
            for i in backing.indices {
                let f = a + i % period
                let expected: Float = (0..<6).reduce(0) { $0 + signal(f+$1)*0.25 }
                let voice = reference[i % period]
                precondition(abs(backing[i]-takes[i]-expected) < 0.0001, "stem \(rate) \(i) \(backing[i]-takes[i]) vs \(expected)")
                precondition(abs(takes[i]-voice) < 0.0001, "take \(rate) \(i) \(takes[i]) vs \(voice)")
            }
            s.setSolo(true, for: .vocals)
            s.setTakeMuted(true, at: 0)
            let solo = try render(period)
            precondition(abs(solo.0[period-1]-signal(a+180)*0.25)<0.0001 && solo.1[period-1] == 0)
            s.setSolo(false, for: .vocals)
            s.setTakeMuted(false, at: 0)
            s.pause()
            precondition(s.position == a+181)
            s.setSimultaneous(false)
            s.play()
            let single = try render(period * 2).1
            for i in single.indices {
                let expected: Float = (513..<2213).contains((181+i)%period) ? reference[513] - reference[0] : 0
                precondition(abs(single[i] - expected) < 0.0001)
            }
            s.stop()
            precondition(s.position == a)
            s.seek(to: Int64(b-1))
            s.play()
            _ = try render(4)
            precondition(s.position == a+3)
            s.toggleLoop()
            _ = try render(period+1)
            precondition(s.position > b && !s.loopEnabled && s.loopRange == range)
            s.toggleLoop()
            s.seek(to: Int64(b))
            precondition(!s.loopEnabled)
            s.stop()
            s.flushSaves()
            try await open(saved.folder)
            precondition(s.loopRange == range)
            s.play()
            s.seek(to: 0, selectingTo: Int64(period))
            _ = try render(period + 12)
            precondition(s.position == 12 && s.previewingSelection)
            s.seek(to: Int64(period - 1))
            _ = try render(2)
            precondition(s.position == 1)
            s.clearLoop()
            _ = try render(period)
            precondition(s.position == period + 1 && s.activeLoop == nil && s.loopRange == range)
            s.stop()
            let package = try await store.savePackage(s.project!, to: folder.appendingPathComponent("loop-\(rate).stemplay"))
            try await open(package.folder)
            precondition(s.loopRange == range)
            s.clearLoop()
            s.flushSaves()
            try await open(package.folder)
            precondition(s.loopRange == nil)
            // Deliberately corrupt just the optional endpoints. Preserve the song.
            var stale = s.project!
            stale.practice.playbackLoop = PlaybackLoop(0..<(s.length + 1))
            try ProjectStore.writePractice(stale)
            try await open(package.folder)
            precondition(s.loopRange == nil && s.takes.count == 2)

            s.setMasterVolume(0)
            s.selectTake(nil)
            precondition(s.markBars(start: 0, end: Int64(rate * 4), bars: 2))
            s.seek(to: 17, selectingTo: Int64(rate * 2 - 30))
            s.toggleLoop()
            precondition(s.activeLoop == 0..<Int64(rate * 2))
            s.stepLoopEdge(start: false, forward: true)
            precondition(s.loopRange?.upperBound == Int64(rate * 4))
            s.moveLoopEdge(start: false, to: Int64(rate*2+13))
            precondition(s.loopRange?.upperBound == Int64(rate * 2))
            s.snapLoop = false
            s.stepLoopEdge(start: true, forward: true)
            precondition(s.loopRange?.lowerBound == Int64(rate/10))
            s.moveLoopEdge(start: true, to: Int64(rate))
            s.moveLoopEdge(start: true, to: Int64(rate*2))
            let third = Int64(rate)..<Int64(2*rate)
            precondition(s.activeLoop == third)
            s.setClickVolume(1)
            s.play()
            func peak(_ data: [Float], _ i: Int) -> Float {
                data[i..<(i+Int(hz*0.055))].map(abs).max()!
            }
            let clicks = try render(rate*3).1
            for i in 0..<6 {
                let value = peak(clicks, i*rate/2)
                precondition(abs(value-0.28)<0.002,"third-beat wrap \(i) \(value)")
            }
            s.setTempoFollowing(true)
            s.setTempoBPM(90)
            precondition(s.playing && s.activeLoop == third && s.position == rate)
            let slowed = try render(rate*3).1
            for i in 0..<5 { precondition(abs(peak(slowed, i*rate*2/3)-0.28)<0.003) }
            s.setTempoFollowing(false)
            s.seek(to: 0, selectingTo: Int64(2*rate))
            s.toggleLoop()
            s.setAccent(false)
            let plain = try render(rate*2+rate/4).1
            precondition(abs(peak(plain,2*rate)-0.28)<0.003)
            s.setAccent(true)
            let stressed = try render(rate*2).1
            precondition(abs(peak(stressed,rate*7/4)-0.42)<0.003)
            s.stop()
            s.toggleClick()
            s.seek(to: s.length-Int64(rate/2), selectingTo: s.length)
            s.toggleLoop()
            s.play()
            _ = try render(rate*3/4)
            let origin = s.position
            precondition(origin == s.length-Int64(rate/4))
            let capture = TakeCapture(rate: hz, channel: 0)
            s.startRecording { capture }
            for _ in 0..<200 where !s.recording { try await Task.sleep(for: .milliseconds(5)) }
            precondition(s.recording && !s.loopEnabled && s.recordingRange == nil)
            s.toggleLoop()
            s.clearLoop()
            precondition(s.loopRange?.upperBound == s.length && !s.loopEnabled)
            let input = [Float](repeating: 0.25, count: rate/4)
            capture.push(input, count: input.count, host: mixer.scheduledHost, sample: 0)
            _ = try render(rate/4+512)
            for _ in 0..<200 where s.takeBusy { try await Task.sleep(for: .milliseconds(5)) }
            precondition(s.takes.count == 3 && s.takes.last?.position == origin && s.takes.last?.frames == Int64(rate/4), s.message)
            try await open(package.folder)
            precondition(s.takes.count == 3 && s.loopRange?.upperBound == s.length)
            // Snapped endpoints round to integer song frames before conversion
            // to playback time, even at fractional BPM and a non-integer speed.
            let fractional = BeatGrid(bpm: 109.96, origin: 609.67)
            let bar67 = fractional.barFrame(66, rate: hz)
            let bar71 = fractional.barFrame(70, rate: hz)
            let snap = fractional.snappedLoop((bar67+130)..<(bar71-23), rate: hz, length: bar71+3000)
            precondition(snap == bar67..<bar71)
            let firstBar = fractional.barFrame(0, rate: hz)..<fractional.barFrame(1, rate: hz)
            s.selectTake(nil)
            let ratio = 91 / fractional.bpm
            mixer.setClick(grid: fractional, accent: true, volume: 1)
            try mixer.play(from: firstBar.lowerBound, speed: ratio, loop: firstBar) { }
            let count = Double(firstBar.count)
            let repeated = try render(Int(count * 4 / ratio) + rate/10).1
            for pass in 0...4 {
                let start = Int((Double(pass) * count / ratio).rounded())
                precondition(abs(peak(repeated,start)-0.42)<0.003, "fractional downbeat \(pass)")
            }
            mixer.stop()
            s.flushSaves()
            print("PASS: A-B \(rate) Hz, click phase, tempo, snap, project end, one-shot recording")
            print("PASS: A-B \(rate) Hz, 100 wraps, six stems, overlap, seek, pause and v1/v2")
        }
    }
}
