import Foundation
import Observation

/// Runs the local worker in a separate process. All process ownership and completion delivery stay on the main actor.
@MainActor @Observable
final class SongSeparator {
    private(set) var song: URL?
    private(set) var cancelling = false
    private var process: Process?
    private func worker(input: URL, tracks: URL) throws -> Process {
        let bundle = Bundle.main
        let fm = FileManager.default
        let child = Process()
        var environment = ["DEMUCS_MLX_NO_DOWNLOAD": "1", "HF_HUB_OFFLINE": "1"]
        if bundle.object(forInfoDictionaryKey: "StemPlayStandalone") as? Bool == true {
            let contents = bundle.bundleURL.appendingPathComponent("Contents")
            let helper = contents.appendingPathComponent("Helpers/StemPlaySeparator")
            let resources = contents.appendingPathComponent("Resources")
            let models = resources.appendingPathComponent("Models")
            guard fm.isExecutableFile(atPath: helper.path),
                  fm.isReadableFile(atPath: resources.appendingPathComponent("separate.py").path),
                  ["htdemucs_6s.safetensors", "htdemucs_6s_config.json"].allSatisfy({
                      fm.isReadableFile(atPath: models.appendingPathComponent($0).path)
                  }) else {
                throw PlaybackError(message: "앱에 포함된 분리기 또는 모델을 찾을 수 없습니다. DMG에서 StemPlay를 다시 복사하세요.")
            }
            child.executableURL = helper
            child.arguments = [input.path, tracks.path]
            child.currentDirectoryURL = tracks.deletingLastPathComponent()
            environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
            environment["HOME"] = fm.homeDirectoryForCurrentUser.path
            environment["TMPDIR"] = fm.temporaryDirectory.path
            environment["STEMPLAY_MODELS"] = models.path
            child.environment = environment
        } else {
            let item = bundle.bundleURL.pathExtension == "app" ? bundle.bundleURL : bundle.executableURL!
            let root = item.deletingLastPathComponent().deletingLastPathComponent()
            let build = root.appendingPathComponent(".build")
            let python = build.appendingPathComponent("m03-env/bin/python")
            let script = root.appendingPathComponent("Tools/M03/separate.py")
            guard fm.isExecutableFile(atPath: python.path), fm.fileExists(atPath: script.path) else {
                throw PlaybackError(message: "로컬 분리 환경을 찾을 수 없습니다. README의 M0.3 준비 절차를 확인하세요.")
            }
            child.executableURL = python
            child.arguments = [script.path, input.path, tracks.path]
            environment["DEMUCS_MLX_CACHE_DIR"] = build.appendingPathComponent("m03/weights").path
            child.environment = ProcessInfo.processInfo.environment.merging(environment) { _, local in local }
        }
        return child
    }

    func start(_ input: URL, job: URL, completion: @escaping (Result<URL, Error>) -> Void) throws {
        guard process == nil else { throw PlaybackError(message: "분리 작업이 진행 중입니다.") }
        let tracks = job.appendingPathComponent("stems")
        let log = job.appendingPathComponent("worker.log")
        let child = try worker(input: input, tracks: tracks)
        do {
            try Data().write(to: log)
            let handle = try FileHandle(forWritingTo: log)
            defer { try? handle.close() }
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
                    try? FileManager.default.removeItem(at: log)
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
            try? FileManager.default.removeItem(at: log)
            throw error
        }
    }

    func cancel() {
        guard let process, process.isRunning else { return }
        cancelling = true
        process.terminate()
    }
}
