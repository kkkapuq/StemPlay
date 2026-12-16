import AVFoundation

extension StemMixerTests {
    @MainActor static func checkProject(mode: String, root: URL, source: URL) async throws {
        let mixer = StemMixer()
        let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
        try mixer.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 1024)
        let session = PlayerSession(mixer: mixer, projectRoot: root)
        func waitForOpen() async throws {
            let deadline = ContinuousClock.now + .seconds(180)
            while session.opening != nil {
                if ContinuousClock.now >= deadline { throw PlaybackError(message: "프로젝트 테스트 시간 초과") }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        if ["project", "damaged", "full"].contains(mode) {
            session.openProject(source)
        } else {
            session.importSong(source)
            if mode == "cancel" { session.cancelImport() }
        }
        try await waitForOpen()
        if mode == "import-full" {
            precondition(session.project == nil && session.message.hasPrefix("분리 실패"))
            precondition(session.message.contains("디스크 공간이 부족합니다."), session.message)
            print("PASS:", session.message)
            return
        }
        if mode == "damaged" || mode == "cancel" || mode == "miss" {
            precondition(session.project == nil && !session.message.isEmpty)
            print("PASS:", mode, session.message)
            return
        }
        guard let project = session.project else { throw PlaybackError(message: session.message) }
        precondition(session.length == 1543500 && !session.monitoring)
        let files = try StemFiles.open(project.stems)
        if mode == "full" {
            session.setVolume(0.9, for: .vocals)
            session.flushSaves()
            let deadline = ContinuousClock.now + .seconds(5)
            while !session.message.hasPrefix("믹서 저장 실패") {
                guard ContinuousClock.now < deadline else {
                    throw PlaybackError(message: "저장 실패 안내를 확인하지 못했습니다.")
                }
                try await Task.sleep(for: .milliseconds(10))
            }
            print("PASS:", session.message)
            return
        }
        if mode == "create" {
            for (index, stem) in Stem.allCases.enumerated() {
                session.setVolume(Float(index + 1) / 8, for: stem)
                session.setMuted(index == 1 || index == 2, for: stem)
                session.setSolo(index == 0 || index == 2 || index == 3, for: stem)
            }
            session.flushSaves()
        }
        for (index, stem) in Stem.allCases.enumerated() {
            precondition(session.mix.volume(for: stem) == Float(index + 1) / 8)
            precondition(session.mix.muted.contains(stem) == (index == 1 || index == 2))
            precondition(session.mix.soloed.contains(stem) == (index == 0 || index == 2 || index == 3))
        }
        session.seek(to: 44100)
        session.play()
        let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
        var expected = [Float](repeating: 0, count: 1024)
        for stem in [Stem.vocals, .guitar] {
            let file = files[stem]!
            file.framePosition = 44100
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024)!
            try file.read(into: buffer, frameCount: 1024)
            for i in expected.indices {
                expected[i] += buffer.floatChannelData![0][i] * session.mix.volume(for: stem) * 0.25
            }
        }
        let status = try mixer.engine.renderOffline(1024, to: output)
        precondition(status == .success && expected.contains { abs($0) > 0.00001 })
        for i in 512..<1024 { precondition(abs(output.floatChannelData![0][i] - expected[i]) < 0.00001) }
        session.stop()
        print("PASS:", mode, "six WAVs, mixer settings and rendered mix", project.manifest.projectID)
    }
}
