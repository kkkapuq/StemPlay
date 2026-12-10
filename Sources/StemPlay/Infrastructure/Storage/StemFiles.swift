import AVFoundation

enum StemFiles {
    static func open(_ directory: URL) throws -> [Stem: AVAudioFile] {
        var loaded: [Stem: AVAudioFile] = [:]
        for stem in Stem.allCases {
            let url = directory.appendingPathComponent(stem.rawValue + ".wav")
            let file: AVAudioFile
            do { file = try AVAudioFile(forReading: url) }
            catch { throw PlaybackError(message: "\(url.lastPathComponent) 파일을 열 수 없습니다.") }
            guard file.length > 0, [1, 2].contains(file.processingFormat.channelCount),
                  loaded.values.first.map({ $0.length == file.length && $0.processingFormat.sampleRate == file.processingFormat.sampleRate }) ?? true
            else { throw PlaybackError(message: "스템은 길이와 샘플레이트가 같은 모노 또는 스테레오 WAV여야 합니다.") }
            loaded[stem] = file
        }
        return loaded
    }
}
