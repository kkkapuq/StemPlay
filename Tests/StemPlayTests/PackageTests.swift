import AVFoundation

extension StemMixerTests {
    @MainActor static func checkPackage(mode: String, root: URL, package: URL) async throws {
        let session = PlayerSession(projectRoot: root)
        let fm = FileManager.default
        func wait() async throws {
            let deadline = ContinuousClock.now + .seconds(30)
            while session.opening != nil {
                if ContinuousClock.now > deadline { throw PlaybackError(message: "timeout") }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        if mode == "create" {
            let stage = root.appendingPathComponent("stage")
            let stems = stage.appendingPathComponent("stems")
            try fm.createDirectory(at: stems, withIntermediateDirectories: true)
            let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44100)!
            buffer.frameLength = 44100
            var settings = format.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            for stem in Stem.allCases {
                let url = stems.appendingPathComponent(stem.rawValue + ".wav")
                let file = try AVAudioFile(forWriting: url, settings: settings)
                for _ in 0..<12 { try file.write(from: buffer) }
            }
            var saved = try await session.store.commit(stage: stage, source: URL(fileURLWithPath: "곡.wav"), key: "sample")
            saved.manifest.tracks["bass"]?.mute = true
            saved.manifest.tracks["guitar"]?.solo = true
            saved.manifest.tracks["piano"]?.volume = 0.25
            try ProjectStore.write(saved)
            let json = saved.folder.appendingPathComponent("project.json")
            let before = try Data(contentsOf: json)
            session.openProject(json)
            try await wait()
            precondition(session.project?.manifest.schemaVersion == 1, session.message)
            session.savePackage(to: package)
            try await wait()
            precondition(session.project?.manifest.schemaVersion == 2, session.message)
            session.setVolume(0.75, for: .vocals)
            session.setMasterVolume(0.8)
            session.flushSaves()
            let after = try Data(contentsOf: json)
            precondition(before == after)
        } else {
            session.openProject(package)
            try await wait()
            if mode == "damaged" {
                precondition(session.project == nil)
                print("PASS: rejected", session.message)
                return
            }
            precondition(session.project?.manifest.schemaVersion == 2, session.message)
            precondition(session.mix.volume(for: .vocals) == 0.75)
            let target = root.appendingPathComponent("new.stemplay")
            if mode == "cancel" || mode == "full" {
                session.savePackage(to: target)
                if mode == "cancel" {
                    while session.opening != nil {
                        if try fm.contentsOfDirectory(atPath: root.path).contains(where: { $0.hasPrefix(".save-") }) {
                            session.cancelImport()
                            break
                        }
                        await Task.yield()
                    }
                }
                try await wait()
                precondition(session.message.contains(mode == "full" ? "공간" : "취소"), session.message)
                precondition((session.problem != nil) == (mode == "full"))
                precondition(!fm.fileExists(atPath: target.path))
            } else if mode == "copy" {
                session.savePackage(to: target)
                try await wait()
                precondition(session.project?.folder.lastPathComponent == target.lastPathComponent, session.message)
                precondition(session.problem == nil)
            } else {
                session.savePackage(to: package)
                try await wait()
                precondition(session.message.contains("실패"))
                precondition(session.problem?.detail == session.message)
            }
        }
        precondition(session.length == 529200 && session.mix.muted == [.bass] && session.mix.soloed == [.guitar])
        precondition(session.mix.volume(for: .piano) == 0.25 && !session.monitoring)
        precondition(session.mix.masterVolume == 0.8 && session.mix.linkedVolume(for: .piano) == 0.2)
        print("PASS: package", mode, mode == "open" ? "reopened and rejected overwrite" : session.message)
    }
}
