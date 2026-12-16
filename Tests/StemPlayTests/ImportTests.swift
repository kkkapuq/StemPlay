import AVFoundation

extension StemMixerTests {
    // Small video-only fixture, then the same MP4 with an audio track.
    static func makeVideo(in root: URL, audio: URL) async throws {
        let silent = root.appendingPathComponent("silent.mp4")
        let writer = try AVAssetWriter(outputURL: silent, fileType: .mp4)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64
        ])
        let pixels = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error! }
        writer.startSession(atSourceTime: .zero)
        var frame: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, pixels.pixelBufferPool!, &frame)
        CVPixelBufferLockBaseAddress(frame!, [])
        memset(CVPixelBufferGetBaseAddress(frame!)!, 0, CVPixelBufferGetDataSize(frame!))
        CVPixelBufferUnlockBaseAddress(frame!, [])
        let deadline = ContinuousClock.now + .seconds(10)
        for i in 0..<5 {
            while !input.isReadyForMoreMediaData {
                guard writer.status == .writing, ContinuousClock.now < deadline else {
                    throw PlaybackError(message: "Video encoder unavailable")
                }
                try await Task.sleep(for: .milliseconds(5))
            }
            guard pixels.append(frame!, withPresentationTime: CMTime(value: Int64(i), timescale: 1)) else {
                throw PlaybackError(message: "MP4 fixture failed")
            }
        }
        input.markAsFinished()
        await writer.finishWriting()
        let composition = AVMutableComposition()
        for (url, kind) in [(silent, AVMediaType.video), (audio, .audio)] {
            let asset = AVURLAsset(url: url)
            let track = try await asset.loadTracks(withMediaType: kind).first!
            let added = composition.addMutableTrack(withMediaType: kind, preferredTrackID: kCMPersistentTrackID_Invalid)!
            try added.insertTimeRange(CMTimeRange(start: .zero, duration: CMTime(value: 4, timescale: 1)), of: track, at: .zero)
        }
        let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetHighestQuality)!
        try await export.export(to: root.appendingPathComponent("backing.mp4"), as: .mp4)
    }

    @MainActor static func checkImport(mode: String, root: URL, source: URL) async throws {
        if mode == "fixtures" { try await makeVideo(in: root, audio: source); return }
        let session = PlayerSession(projectRoot: root)
        func wait() async throws {
            let deadline = ContinuousClock.now + .seconds(180)
            while session.opening != nil {
                if ContinuousClock.now > deadline { throw PlaybackError(message: "import timeout") }
                try await Task.sleep(for: .milliseconds(10))
            }
        }
        session.importSong(source)
        try await wait()
        guard var song = session.project else { throw PlaybackError(message: session.message) }
        precondition(song.manifest.schemaVersion == 1 && !session.monitoring && !session.recording)
        precondition(session.length > 44100 && song.manifest.tracks.count == 6)
        if mode == "record" {
            precondition(session.takes.isEmpty)
            let format = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 1)!
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024)!
            buffer.frameLength = 1024
            let start = AVAudioTime.hostTime(forSeconds: 1)
            let original = try Data(contentsOf: song.folder.appendingPathComponent("project.json"))
            for number in 1...2 {
                for i in 0..<1024 { buffer.floatChannelData![0][i] = i == 0 ? Float(number) / 4 : 0 }
                let stream = TakeCapture(rate: 44100, channel: 0)
                stream.push(buffer, at: AVAudioTime(hostTime: start, sampleTime: 0, atRate: 44100))
                stream.finish(at: start + AVAudioTime.hostTime(forSeconds: 0.02))
                song = try await session.store.record(stream, in: song, start: start, songFrame: Int64(number * 1000))
            }
            let after = try Data(contentsOf: song.folder.appendingPathComponent("project.json"))
            precondition(original == after)
            session.importSong(source)
            try await wait()
            precondition(session.takes.count == 2 && session.selectedTake == 1)
            session.setTakeVolume(0.75)
            session.selectTake(0)
            session.setTakeVolume(0.25)
            session.setMonitorVolume(0.375)
            session.setMasterVolume(0)
            session.setMuted(true, for: .bass)
            session.flushSaves()
        } else {
            precondition(session.selectedTake == 0 && session.mix.muted.contains(.bass))
            precondition(session.mix.monitorVolume == 0.375 && session.mix.masterVolume == 0)
            precondition(session.takes.map(\.playbackVolume) == [0.25, 0.75] && session.takeVolume == 0.25)
            precondition(session.takes.map(\.startFrame) == [1000, 2000])
            if mode == "package" {
                session.importSong(root.deletingLastPathComponent().appendingPathComponent("silent.mp4"))
                try await wait()
                precondition(session.message.contains("오디오 트랙이 없습니다"), session.message)
                precondition(session.takes.count == 2 && session.selectedTake == 0)
                session.savePackage(to: root.deletingLastPathComponent().appendingPathComponent("copy.stemplay"))
                try await wait()
                precondition(session.project?.manifest.schemaVersion == 2, session.message)
                precondition(session.takes == song.practice.takes && session.selectedTake == 0)
                precondition(session.mix.monitorVolume == 0.375 && session.takeVolume == 0.25)
            }
        }
        print("PASS:", source.lastPathComponent, mode, session.length, "frames", session.takes.count, "takes")
    }
}
