import AVFoundation
import CryptoKit

struct SavedTrack: Codable {
    let path: String
    let frames: Int64
    let rate: Double
    let channels: UInt32
    let sha256: String
    var volume: Float = 1
    var mute = false
    var solo = false
}

struct ProjectManifest: Codable {
    typealias Practice = PracticeState

    var schemaVersion = 1
    var masterVolume: Float?
    var monitorVolume: Float?
    var practice: Practice?
    let projectID: UUID
    let name: String
    let sourceHash: String
    let separation: String
    var tracks: [String: SavedTrack]

    mutating func update(_ mix: MixerState) {
        masterVolume = mix.masterVolume
        monitorVolume = mix.monitorVolume
        for stem in Stem.allCases {
            tracks[stem.rawValue]?.volume = mix.volume(for: stem)
            tracks[stem.rawValue]?.mute = mix.muted.contains(stem)
            tracks[stem.rawValue]?.solo = mix.soloed.contains(stem)
        }
    }
}

struct SavedProject {
    let folder: URL
    var manifest: ProjectManifest
    // Local songs keep the original v1 manifest readable by earlier builds.
    var localPractice = ProjectManifest.Practice()
    var practice: ProjectManifest.Practice {
        get { manifest.practice ?? localPractice }
        set {
            if manifest.schemaVersion == 1 { localPractice = newValue }
            else { manifest.practice = newValue }
        }
    }
    var stems: URL { folder.appendingPathComponent("stems") }
}

struct ProjectStore {
    static let library = URL.applicationSupportDirectory.appending(path: "StemPlay/Projects", directoryHint: .isDirectory)
    static let recipe = "demucs-mlx-1.6.1_htdemucs_6s_batch1_seed0_float32_v1"
    let root: URL
    private let fm = FileManager.default

    private func hash(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var digest = SHA256()
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            try Task.checkCancellation()
            digest.update(data: chunk)
        }
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func location(_ hash: String) -> URL {
        root.appendingPathComponent(hash + "_" + Self.recipe, isDirectory: true)
    }

    private func cached(_ hash: String) throws -> SavedProject? {
        let folder = location(hash)
        guard fm.fileExists(atPath: folder.path) else { return nil }
        try checkPath(folder)
        let project = try open(folder)
        guard project.manifest.sourceHash == hash, project.manifest.separation == Self.recipe else {
            throw PlaybackError(message: "원곡 또는 분리 설정이 저장 기록과 다릅니다.")
        }
        return project
    }

    private func open(_ folder: URL) throws -> SavedProject {
        let root = folder.resolvingSymlinksInPath().standardizedFileURL
        let manifestURL = root.appendingPathComponent("project.json")
        try checkPath(manifestURL)
        let manifest = try JSONDecoder().decode(ProjectManifest.self, from: Data(contentsOf: manifestURL))
        let package = root.pathExtension.lowercased() == "stemplay"
        var project = SavedProject(folder: root, manifest: manifest)
        switch manifest.schemaVersion {
        case 1 where !package && manifest.practice == nil:
            let local = root.appendingPathComponent("practice.json")
            if fm.fileExists(atPath: local.path) {
                try checkPath(local)
                project.localPractice = try JSONDecoder().decode(ProjectManifest.Practice.self, from: Data(contentsOf: local))
            }
        case 2 where package && manifest.practice != nil:
            try checkPath(root.appendingPathComponent("takes"))
        default:
            throw PlaybackError(message: "지원하지 않는 프로젝트 버전 또는 연습 설정입니다.")
        }
        guard (0...1).contains(manifest.masterVolume ?? 1) else {
            throw PlaybackError(message: "저장된 마스터 볼륨이 유효 범위를 벗어났습니다.")
        }
        guard MixerState.monitorVolumeRange.contains(manifest.monitorVolume ?? 1) else {
            throw PlaybackError(message: "저장된 악기 출력 볼륨이 유효 범위를 벗어났습니다.")
        }
        try validatePractice(project)
        guard Set(manifest.tracks.keys) == Set(Stem.allCases.map(\.rawValue)) else {
            throw PlaybackError(message: "6트랙 저장 정보가 불완전합니다.")
        }
        try checkPath(project.stems)
        for stem in Stem.allCases {
            try checkPath(project.stems.appendingPathComponent(stem.rawValue + ".wav"))
        }
        let files = try StemFiles.open(project.stems)
        if let loop = project.practice.playbackLoop, let file = files[.drums],
           loop.range(length: file.length) == nil {
            project.practice.playbackLoop = nil
        }
        if let settings = project.practice.metronome, let file = files[.drums],
           !settings.valid(length: file.length, rate: file.processingFormat.sampleRate) {
            throw PlaybackError(message: "저장된 메트로놈 설정이 유효하지 않습니다.")
        }
        for (stem, file) in files {
            let track = manifest.tracks[stem.rawValue]!
            guard track.path == "stems/" + stem.rawValue + ".wav",
                  track.frames == file.length, track.rate == file.processingFormat.sampleRate,
                  track.channels == file.processingFormat.channelCount, (0...1).contains(track.volume),
                  try hash(file.url) == track.sha256 else {
                throw PlaybackError(message: "\(stem.rawValue) 저장 정보 또는 WAV가 손상되었습니다.")
            }
        }
        return project
    }

    private func validatePractice(_ project: SavedProject) throws {
        let practice = project.practice
        guard practice.tempo?.valid != false, practice.semitones == 0,
              practice.speed == (practice.tempo?.speed ?? 1) else {
            throw PlaybackError(message: "지원하지 않는 연습 설정입니다.")
        }
        if !practice.takes.isEmpty { try checkPath(project.folder.appendingPathComponent("takes")) }
        var paths = Set<String>()
        for take in practice.takes {
            let id = (take.path as NSString).lastPathComponent
            if let bpm = take.recordedBPM {
                guard let tempo = practice.tempo, tempo.bounds.contains(bpm),
                      take.speed == Double(bpm) / tempo.reference else {
                    throw PlaybackError(message: "녹음 템포를 확인할 수 없습니다.")
                }
            } else if take.speed != 1 {
                throw PlaybackError(message: "녹음 속도가 올바르지 않습니다.")
            }
            guard let uuid = UUID(uuidString: (id as NSString).deletingPathExtension),
                  take.path == "takes/" + uuid.uuidString + ".wav", paths.insert(take.path).inserted,
                  take.startFrame >= 0, take.startFrame < (project.manifest.tracks["vocals"]?.frames ?? 0),
                  (0...1).contains(take.playbackVolume ?? 1),
                  take.semitones == 0, take.frames > 0,
                  take.frames <= Int64(UInt32.max) else {
                throw PlaybackError(message: "잘못된 테이크 정보입니다.")
            }
            if let frame = take.placement {
                guard let song = project.manifest.tracks["vocals"], take.rate > 0,
                      frame >= 0, frame < song.frames,
                      Double(frame) + (Double(take.frames) * song.rate * take.speed / take.rate).rounded() <= Double(song.frames)
                else { throw PlaybackError(message: "테이크 배치가 곡 범위를 벗어났습니다.") }
            }
            let url = project.folder.appendingPathComponent(take.path)
            try checkPath(url)
            let audio = try AVAudioFile(forReading: url)
            guard audio.length == take.frames, audio.processingFormat.sampleRate == take.rate,
                  audio.processingFormat.channelCount == 1, try hash(url) == take.sha256 else {
                throw PlaybackError(message: "녹음 테이크가 손상되었습니다.")
            }
        }
        if let selected = practice.selectedPath, !practice.takes.contains(where: { $0.path == selected && !$0.isRemoved }) {
            throw PlaybackError(message: "선택한 테이크를 찾을 수 없습니다.")
        }
    }

    private func checkPath(_ url: URL) throws {
        if try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
            throw PlaybackError(message: "프로젝트 내부에 심볼릭 링크가 있습니다.")
        }
    }

    func commit(stage: URL, source: URL, key sourceHash: String) async throws -> SavedProject {
        let files = try StemFiles.open(stage.appendingPathComponent("stems"))
        var tracks: [String: SavedTrack] = [:]
        for (stem, file) in files {
            tracks[stem.rawValue] = try SavedTrack(path: "stems/" + stem.rawValue + ".wav",
                frames: file.length, rate: file.processingFormat.sampleRate,
                channels: file.processingFormat.channelCount, sha256: hash(file.url))
        }
        let manifest = ProjectManifest(projectID: UUID(), name: source.lastPathComponent,
            sourceHash: sourceHash, separation: Self.recipe, tracks: tracks)
        try Self.write(SavedProject(folder: stage, manifest: manifest))
        try Task.checkCancellation()
        let destination = location(sourceHash)
        do { try fm.moveItem(at: stage, to: destination) }
        catch {
            if let existing = try cached(sourceHash) { return existing }
            throw error
        }
        return SavedProject(folder: destination, manifest: manifest)
    }

    static func writePractice(_ project: SavedProject) throws {
        if project.manifest.schemaVersion == 1 {
            let url = project.folder.appendingPathComponent("practice.json")
            try JSONEncoder().encode(project.practice).write(to: url, options: .atomic)
        } else {
            try write(project)
        }
    }

    static func write(_ project: SavedProject) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(project.manifest).write(to: project.folder.appendingPathComponent("project.json"), options: .atomic)
    }
}

// File reads, copies and checksums run off the UI actor.
extension ProjectStore {
    func savePackage(_ source: SavedProject, to destination: URL) async throws -> SavedProject {
        let parent = destination.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let target = parent.appendingPathComponent(destination.lastPathComponent, isDirectory: true)
        var relation = FileManager.URLRelationship.other
        try fm.getRelationship(&relation, ofDirectoryAt: source.folder, toItemAt: parent)
        guard target.pathExtension.lowercased() == "stemplay", relation == .other,
              !parent.pathComponents.contains(where: { $0.lowercased().hasSuffix(".stemplay") }),
              !fm.fileExists(atPath: target.path) else {
            throw PlaybackError(message: "프로젝트 밖에 새 .stemplay 이름을 선택하세요. 기존 파일은 덮어쓰지 않습니다.")
        }
        try Task.checkCancellation()
        let stage = parent.appendingPathComponent(".save-" + UUID().uuidString + ".stemplay", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        var manifest = source.manifest
        manifest.schemaVersion = 2
        manifest.practice = source.practice
        let copy = SavedProject(folder: stage, manifest: manifest)
        try fm.createDirectory(at: copy.stems, withIntermediateDirectories: false)
        try fm.createDirectory(at: stage.appendingPathComponent("takes"), withIntermediateDirectories: false)
        let paths = Stem.allCases.map { "stems/" + $0.rawValue + ".wav" } + (manifest.practice?.takes.map(\.path) ?? [])
        for name in paths {
            try Task.checkCancellation()
            let original = source.folder.appendingPathComponent(name)
            try checkPath(original)
            let input = try FileHandle(forReadingFrom: original)
            defer { try? input.close() }
            let url = copy.folder.appendingPathComponent(name)
            try Data().write(to: url, options: .withoutOverwriting)
            let output = try FileHandle(forWritingTo: url)
            defer { try? output.close() }
            while let chunk = try input.read(upToCount: 1024 * 1024), !chunk.isEmpty {
                try Task.checkCancellation()
                try output.write(contentsOf: chunk)
            }
            try output.synchronize()
        }
        try Self.write(copy)
        _ = try open(stage)
        try Task.checkCancellation()
        // Publish only a verified sibling, without replacing a racing destination.
        guard renamex_np(stage.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return SavedProject(folder: target, manifest: manifest)
    }

    func record(_ capture: TakeCapture, in project: SavedProject, start: UInt64,
                songFrame: Int64, until endFrame: Int64? = nil) async throws -> SavedProject {
        guard let song = project.manifest.tracks["vocals"] else { throw PlaybackError(message: "반주 정보가 없습니다.") }
        let end = endFrame ?? song.frames
        guard songFrame >= 0, songFrame < end, end <= song.frames else {
            throw PlaybackError(message: "녹음 위치를 확인하세요.")
        }
        let directory = project.folder.appendingPathComponent("takes")
        if project.manifest.schemaVersion == 1 && !fm.fileExists(atPath: directory.path) {
            try fm.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        try checkPath(directory)
        let id = UUID().uuidString
        let temp = directory.appendingPathComponent("." + id + ".wav")
        defer { try? fm.removeItem(at: temp) }
        let speed = project.practice.speed
        let bpm = project.practice.tempo.flatMap { $0.enabled ? $0.target : nil }
        let limit = Int64((Double(end - songFrame) * capture.rate / (song.rate * speed)).rounded())
        let offset = try await capture.write(to: temp, start: start, maxFrames: limit)
        let audio = try AVAudioFile(forReading: temp)
        let position = songFrame + Int64((Double(offset) * song.rate * speed / capture.rate).rounded())
        guard position < end, audio.length > 0, audio.length <= Int64(UInt32.max) else {
            throw PlaybackError(message: "테이크 길이를 확인하세요.")
        }
        let path = "takes/" + id + ".wav"
        let take = try RecordedTake(sha256: hash(temp), path: path, rate: capture.rate,
                                    frames: audio.length, startFrame: position, semitones: 0, speed: speed, recordedBPM: bpm)
        var saved = project
        saved.practice.takes.append(take)
        saved.practice.selectedPath = path
        let target = project.folder.appendingPathComponent(path)
        try Task.checkCancellation()
        try fm.moveItem(at: temp, to: target)
        do {
            try Task.checkCancellation()
            try Self.writePractice(saved)
        } catch {
            try? fm.removeItem(at: target)
            throw error
        }
        return saved
    }

    func sourceKey(_ url: URL) async throws -> String { try hash(url) }
    func lookup(_ key: String) async throws -> SavedProject? { try cached(key) }
    func readProject(_ folder: URL) async throws -> SavedProject { try open(folder) }

    func snapshot(_ source: URL, to copy: URL, expected: String) async throws {
        try FileManager.default.copyItem(at: source, to: copy)
        guard try hash(copy) == expected else { throw PlaybackError(message: "원곡이 변경되었습니다. 다시 열어 주세요.") }
    }

}
