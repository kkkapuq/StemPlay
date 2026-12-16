import AVFoundation

/// Read only the first audio track. Neither the video nor the microphone enters the separator.
enum MediaAudio {
    static func extract(_ source: URL, to wav: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let track = try await asset.loadTracks(withMediaType: .audio).first else {
            throw PlaybackError(message: "가져올 오디오 트랙이 없습니다.")
        }
        try Task.checkCancellation()
        let reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 44100.0, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
        ]
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: settings)
        guard reader.canAdd(output) else { throw PlaybackError(message: "지원하지 않는 오디오 트랙입니다.") }
        reader.add(output)
        guard reader.startReading() else {
            throw reader.error ?? PlaybackError(message: "오디오 트랙을 읽을 수 없습니다.")
        }
        defer { if reader.status == .reading { reader.cancelReading() } }
        let file = try AVAudioFile(forWriting: wav, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: true)
        defer { file.close() }
        var frames: Int64 = 0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let count = sample.numSamples
            guard count > 0 else { continue }
            guard let length = Int32(exactly: count),
                  let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: UInt32(length)) else {
                throw PlaybackError(message: "오디오 블록을 읽을 수 없습니다.")
            }
            buffer.frameLength = UInt32(length)
            guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: length,
                    into: buffer.mutableAudioBufferList) == noErr else {
                throw PlaybackError(message: "오디오 트랙 변환에 실패했습니다.")
            }
            try file.write(from: buffer)
            frames += Int64(count)
        }
        guard reader.status == .completed, frames > 0 else {
            throw reader.error ?? PlaybackError(message: "오디오 트랙을 끝까지 읽지 못했습니다.")
        }
    }
}
