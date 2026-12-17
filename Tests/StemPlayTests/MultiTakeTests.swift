import AVFoundation

extension StemMixerTests {
    // Both timeline fixtures contain two overlapping mono takes of 0.375.
    @MainActor static func checkMultiTake(_ session: PlayerSession, mixer: StemMixer, source: SavedProject) async throws {
        func finishEdit() async throws {
            for _ in 0..<200 where session.takeBusy { try await Task.sleep(for: .milliseconds(5)) }
            precondition(!session.takeBusy, session.message)
        }
        let output = AVAudioPCMBuffer(pcmFormat: mixer.engine.manualRenderingFormat, frameCapacity: 512)!
        func render(_ expected: Float, at frame: Int64) throws {
            session.seek(to: frame)
            session.play()
            let status = try mixer.engine.renderOffline(512, to: output)
            precondition(status == .success)
            for i in 0..<512 {
                let value = output.floatChannelData![0][i]
                precondition(abs(value - expected) < 0.0001, "v\(source.manifest.schemaVersion) \(session.title) frame \(frame) + \(i) got \(value), expected \(expected)")
            }
            session.pause()
        }

        let first = session.takes[0], second = session.takes[1]
        precondition(!session.simultaneous && first.position == first.startFrame)
        session.setMasterVolume(0)
        session.setSimultaneous(true)
        session.selectBlock(1)
        precondition(session.selectedTake == 0 && session.editingTake == 1)
        try render(0.375 * 0.75, at: 512)
        session.setTakeMuted(true, at: 0)
        try render(0.375 * 0.5, at: 1024)
        session.setTakeSolo(true, at: 0)
        try render(0, at: 1024)
        session.setTakeSolo(true, at: 1)
        session.setTakeVolume(0.75, at: 1)
        try render(0.375 * 0.75, at: 1024)
        session.setSimultaneous(false)
        try render(0.375 * 0.25, at: 512)
        session.setSimultaneous(true)
        session.setTakeMuted(false, at: 0)
        session.moveTake(1, to: 1536)
        try await finishEdit()
        precondition(session.takes[1].startFrame == 512 && session.takes[1].position == 1536)
        try render(0.375 * 0.25, at: 512)
        try render(0.375, at: 1536)
        try render(0.375 * 0.75, at: 3301)
        try render(0, at: 4325)
        session.moveTake(1, to: Int64.max)
        try await finishEdit()
        precondition(session.takes[1].position == session.length - second.frames)
        session.undoTakeEdit()
        try await finishEdit()
        session.deleteTake(1)
        try await finishEdit()
        precondition(session.activeTakes == [0] && session.editingTake == nil)
        try render(0.375 * 0.25, at: 1536)
        session.undoTakeEdit()
        try await finishEdit()
        precondition(session.editingTake == 1 && session.takes[1].position == 1536)
        try render(0.375, at: 1536)
        session.deleteTake(0)
        try await finishEdit()
        precondition(session.activeTakes == [1] && session.selectedTake == nil && session.editingTake == 1)
        session.setTakeMuted(true, at: 1)
        session.flushSaves()
        let saved = try await session.store.readProject(source.folder)
        precondition(saved.practice == session.project?.practice)
        precondition(saved.practice.takes.map(\.sha256) == [first.sha256, second.sha256])
        let copy = source.folder.deletingLastPathComponent()
            .appendingPathComponent("multi-\(source.manifest.schemaVersion).stemplay")
        _ = try await session.store.savePackage(saved, to: copy)
        session.openProject(copy)
        while session.opening != nil { try await Task.sleep(for: .milliseconds(5)) }
        precondition(session.project?.folder.lastPathComponent == copy.lastPathComponent, session.message)
        precondition(session.simultaneous && session.activeTakes == [1] && !session.canUndoEdit)
        precondition(session.takes[1].position == 1536 && session.takes[1].mute == true && session.takes[1].solo == true)
        try render(0, at: 1536)
        session.setTakeMuted(false, at: 1)
        try render(0.375 * 0.75, at: 1536)
        // Simulate a missing destination during the atomic metadata write.
        session.flushSaves()
        let moved = copy.appendingPathExtension("moved")
        try FileManager.default.moveItem(at: copy, to: moved)
        session.deleteTake(1)
        try await finishEdit()
        precondition(session.activeTakes == [1] && !session.canUndoEdit && session.message.contains("저장 실패"))
        try FileManager.default.moveItem(at: moved, to: copy)
        print("PASS: v\(source.manifest.schemaVersion) overlap, M/S, move, delete, undo, preserved WAVs, package copy and failed edit")
    }
}

extension StemMixerTests {
    @MainActor static func checkMixedRates(_ project: SavedProject, format: AVAudioFormat) async throws {
        let mixer = StemMixer()
        try mixer.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        let session = PlayerSession(mixer: mixer)
        session.openProject(project.folder)
        while session.opening != nil { try await Task.sleep(for: .milliseconds(5)) }
        precondition(session.activeTakes == [0, 1, 2])
        session.setSimultaneous(true)
        session.setTakeMuted(true, at: 0)
        session.setMasterVolume(0)
        session.moveTake(2, to: 1100)
        while session.takeBusy { try await Task.sleep(for: .milliseconds(5)) }
        precondition(session.takes[2].position == 1100 && session.takes[2].startFrame == 960)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
        func check(from start: Int) throws {
            let status = try mixer.engine.renderOffline(512, to: buffer)
            precondition(status == .success)
            for i in 0..<512 {
                let frame = start + i
                let click: Float = frame >= 1000 && (frame - 1000) % 128 == 0 ? 0.5 : 0
                // The 44.1 kHz source is a linear ramp. Skip the resampler's leading edge.
                if i < 64 || abs(frame - 1100) < 64 { continue }
                let ramp = Float(max(0, frame - 1100)) * 44100 / 48000 / 8192
                let sample = buffer.floatChannelData![0][i]
                // Bound the system rate converter's group delay to 20 source
                // frames (<0.46 ms) across all three starts, without accumulating drift.
                let errorInFrames = abs(sample - click - ramp) * 8192
                precondition(errorInFrames < 20, "frame \(frame) error \(errorInFrames) source frames")
            }
        }
        session.seek(to: 800)
        session.play()
        try check(from: 800)
        session.pause()
        session.play()
        try check(from: 1312)
        session.seek(to: 2000)
        try check(from: 2000)
        session.stop()
        print("PASS: three takes, 44.1/48 kHz overlap, mute, moved start, resume and mid-clip seek")
    }
}
