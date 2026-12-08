import Foundation

/// Runs the local M0.3 worker. All process ownership and completion delivery stay on the main actor.
@MainActor
final class SongSeparator: ObservableObject {
    @Published private(set) var song: URL?
    @Published private(set) var cancelling = false
    private var process: Process?
    private let root = Bundle.main.executableURL!.deletingLastPathComponent().deletingLastPathComponent()

    func start(_ input: URL, completion: @escaping (Result<URL, Error>) -> Void) throws {
        guard process == nil else { throw PlaybackError(message: "분리 작업이 진행 중입니다.") }
        let build = root.appendingPathComponent(".build")
        let python = build.appendingPathComponent("m03-env/bin/python")
        let worker = root.appendingPathComponent("Tools/M03/separate.py")
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: python.path), fm.fileExists(atPath: worker.path) else {
            throw PlaybackError(message: "로컬 분리 환경을 찾을 수 없습니다. README의 M0.3 준비 절차를 확인하세요.")
        }
        let job = build.appendingPathComponent("imports").appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: job, withIntermediateDirectories: true)
        let tracks = job.appendingPathComponent("tracks")
        let log = job.appendingPathComponent("worker.log")
        let child = Process()
        do {
            try Data().write(to: log)
            let handle = try FileHandle(forWritingTo: log)
            defer { try? handle.close() }
            child.executableURL = python
            child.arguments = [worker.path, input.path, tracks.path]
            child.environment = ProcessInfo.processInfo.environment.merging([
                "DEMUCS_MLX_CACHE_DIR": build.appendingPathComponent("m03/weights").path,
                "DEMUCS_MLX_NO_DOWNLOAD": "1", "HF_HUB_OFFLINE": "1"
            ]) { _, local in local }
            child.standardOutput = handle
            child.standardError = handle
            child.terminationHandler = { finished in
                Task { @MainActor in
                    let result: Result<URL, Error>
                    if self.cancelling {
                        result = .failure(CancellationError())
                    } else if finished.terminationStatus == 0 {
                        result = .success(tracks)
                    } else {
                        let detail = (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n").last
                        result = .failure(PlaybackError(message: "분리 실패 · " + (detail.map(String.init) ?? "로컬 실행 환경과 음원을 확인하세요.")))
                    }
                    if case .failure = result { try? FileManager.default.removeItem(at: job) }
                    self.process = nil
                    self.song = nil
                    self.cancelling = false
                    completion(result)
                }
            }
            try child.run()
            process = child
            song = input
        } catch {
            try? fm.removeItem(at: job)
            throw error
        }
    }

    func cancel() {
        guard let process, process.isRunning else { return }
        cancelling = true
        process.terminate()
    }
}
