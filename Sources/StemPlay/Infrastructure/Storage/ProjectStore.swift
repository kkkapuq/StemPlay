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
    struct Practice: Codable, Equatable {
        var semitones = 0
        var speed = 1.0
        var takes: [Take] = []

        struct Take: Codable, Equatable {
            let path: String
            let rate: Double
            let frames: Int64
            let startFrame: Int64
            let semitones: Int
            let speed: Double
        }
    }

    var schemaVersion = 1
    var practice: Practice?
    let projectID: UUID
    let name: String
    let sourceHash: String
    let separation: String
    var tracks: [String: SavedTrack]

    mutating func update(_ mix: MixerState) {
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
        switch manifest.schemaVersion {
        case 1 where !package && manifest.practice == nil:
            break
        case 2 where package && manifest.practice == .init():
            let takes = root.appendingPathComponent("takes")
            try checkPath(takes)
            guard try fm.contentsOfDirectory(atPath: takes.path).allSatisfy({ $0 == ".DS_Store" }) else {
                throw PlaybackError(message: "녹음이 포함된 프로젝트는 아직 지원하지 않습니다.")
            }
        default:
            throw PlaybackError(message: "지원하지 않는 프로젝트 버전 또는 연습 설정입니다.")
        }
        guard Set(manifest.tracks.keys) == Set(Stem.allCases.map(\.rawValue)) else {
            throw PlaybackError(message: "6트랙 저장 정보가 불완전합니다.")
        }
        let project = SavedProject(folder: root, manifest: manifest)
        try checkPath(project.stems)
        for stem in Stem.allCases {
            try checkPath(project.stems.appendingPathComponent(stem.rawValue + ".wav"))
        }
        let files = try StemFiles.open(project.stems)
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
        manifest.practice = .init()
        let copy = SavedProject(folder: stage, manifest: manifest)
        try fm.createDirectory(at: copy.stems, withIntermediateDirectories: false)
        try fm.createDirectory(at: stage.appendingPathComponent("takes"), withIntermediateDirectories: false)
        for stem in Stem.allCases {
            try Task.checkCancellation()
            let name = stem.rawValue + ".wav"
            let original = source.stems.appendingPathComponent(name)
            try checkPath(original)
            let input = try FileHandle(forReadingFrom: original)
            defer { try? input.close() }
            let url = copy.stems.appendingPathComponent(name)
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

    func sourceKey(_ url: URL) async throws -> String { try hash(url) }
    func lookup(_ key: String) async throws -> SavedProject? { try cached(key) }
    func readProject(_ folder: URL) async throws -> SavedProject { try open(folder) }

    func snapshot(_ source: URL, to copy: URL, expected: String) async throws {
        try FileManager.default.copyItem(at: source, to: copy)
        guard try hash(copy) == expected else { throw PlaybackError(message: "원곡이 변경되었습니다. 다시 열어 주세요.") }
    }

}
