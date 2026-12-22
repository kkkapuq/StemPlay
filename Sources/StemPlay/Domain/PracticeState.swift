typealias RecordedTake = PracticeState.Take

struct PracticeState: Codable, Equatable {
    var semitones = 0
    var speed = 1.0
    var tempo: Tempo?
    var metronome: MetronomeSettings?
    var playbackLoop: PlaybackLoop?
    var takes: [Take] = []
    var selectedPath: String?
    var simultaneous: Bool?
    var selection: Int? { takes.firstIndex { $0.path == selectedPath } }

    struct Take: Codable, Equatable {
        let sha256: String
        let path: String
        let rate: Double
        let frames: Int64
        let startFrame: Int64
        let semitones: Int
        let speed: Double
        var recordedBPM: Int?
        var playbackVolume: Float?
        var placement: Int64?
        var removed: Bool?
        var mute: Bool?
        var solo: Bool?
    }
}

extension RecordedTake {
    var position: Int64 { placement ?? startFrame }
    var isRemoved: Bool { removed == true }
    var volume: Float { playbackVolume ?? 1 }

    func duration(at songRate: Double) -> Int64 {
        Int64((Double(frames) * songRate * speed / rate).rounded())
    }

    func constrained(_ frame: Int64, length: Int64, rate songRate: Double) -> Int64 {
        max(0, min(frame, length - duration(at: songRate)))
    }
}

extension PracticeState {
    var audiblePaths: Set<String> {
        if simultaneous != true {
            return Set(takes.filter { !$0.isRemoved && $0.path == selectedPath }.map(\.path))
        }
        let hasSolo = takes.contains { !$0.isRemoved && $0.solo == true }
        return Set(takes.filter {
            !$0.isRemoved && $0.mute != true && (!hasSolo || $0.solo == true)
        }.map(\.path))
    }
}
