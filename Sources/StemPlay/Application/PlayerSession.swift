import AVFoundation
import Combine
import Observation

@MainActor @Observable
final class PlayerSession {
    private let mixer: StemMixer

    let store: ProjectStore
    private(set) var project: SavedProject?
    private let saves = DispatchQueue(label: "StemPlay.project-saves")
    private var importTask: Task<Void, Never>?
    private(set) var opening: URL?
    private(set) var phase = ""
    private(set) var cancelling = false

    init(mixer: StemMixer = StemMixer(), projectRoot: URL = ProjectStore.library) {
        self.mixer = mixer
        store = ProjectStore(root: projectRoot)
    }

    func flushSaves() { saves.sync {} }

    private func saveMix() {
        guard var current = project else { return }
        current.manifest.update(mix)
        project = current
        let snapshot = current
        saves.async { [weak self] in
            do { try ProjectStore.write(snapshot) }
            catch {
                Task { @MainActor in self?.message = "믹서 저장 실패 · " + error.localizedDescription }
            }
        }
    }

    let separator = SongSeparator()
    private(set) var title = "원곡 선택"
    private(set) var directory: URL?
    private(set) var mix = MixerState()
    private(set) var playing = false
    private(set) var position: Int64 = 0
    private(set) var length: Int64 = 0
    private(set) var sampleRate: Double = 0
    var paused: Bool { !playing && position > 0 && position < length }
    private var generation = UUID()
    private(set) var preparingOutput = false
    private(set) var message = ""
    private(set) var devices = AudioDevice.devices()
    private(set) var inputUID: String?
    private(set) var outputUID: String?
    var inputDevice: AudioDevice? { selected(input: true) }
    var outputDevice: AudioDevice? { selected(input: false) }
    private var defaultInput = AudioDevice.defaultUID(input: true)
    private var defaultOutput = AudioDevice.defaultUID(input: false)

    private func selected(input: Bool) -> AudioDevice? {
        let uid = input ? (inputUID ?? defaultInput) : (outputUID ?? defaultOutput)
        return devices.first { $0.uid == uid && (input ? $0.inputs : $0.outputs) > 0 }
    }

    var inputChannel = 1
    var inputGain: Float = 0.5
    private(set) var monitoring = false
    private(set) var inputDB: Float?
    private(set) var monitorDB: Float?
    private var monitorTask: Task<Void, Never>?

    var monitorPending: Bool { monitorTask != nil }
    var configurationChanges: NotificationCenter.Publisher {
        NotificationCenter.default.publisher(for: .AVAudioEngineConfigurationChange, object: mixer.engine)
    }

    func setVolume(_ value: Float, for stem: Stem) {
        mix.setVolume(value, for: stem)
        applyMix(for: stem)
        saveMix()
    }

    func setMuted(_ enabled: Bool, for stem: Stem) {
        mix.setMuted(enabled, for: stem)
        applyMix(for: stem)
        saveMix()
    }

    func setSolo(_ enabled: Bool, for stem: Stem) {
        mix.setSolo(enabled, for: stem)
        for track in Stem.allCases { applyMix(for: track) }
        saveMix()
    }

    private func applyMix(for stem: Stem) {
        mixer.setVolume(mix.volume(for: stem), for: stem, muted: !mix.isAudible(stem))
    }

    func refreshLevels() {
        if monitoring {
            inputDB = mixer.monitor?.inputLevel(channel: inputChannel)
            monitorDB = mixer.monitor?.outputLevel()
        }
    }

    func selectDevice(_ uid: String?, input: Bool) {
        resetRoute()
        if input { inputUID = uid; inputChannel = 1 }
        else { outputUID = uid }
        message = ""
    }

    private func resetRoute() {
        if playing { pause() }
        generation = UUID()
        preparingOutput = false
        endMonitor()
    }

    func refreshDevice() {
        updateDevices(AudioDevice.devices(), input: AudioDevice.defaultUID(input: true),
                      output: AudioDevice.defaultUID(input: false))
    }

    func updateDevices(_ list: [AudioDevice], input: String?, output: String?) {
        let oldInput = inputDevice
        let oldOutput = outputDevice
        if devices != list { devices = list }
        if defaultInput != input { defaultInput = input }
        if defaultOutput != output { defaultOutput = output }
        guard oldInput != inputDevice || oldOutput != outputDevice else { return }
        resetRoute()
        if inputChannel > (inputDevice?.inputs ?? 0) { inputChannel = 1 }
        message = "오디오 장치가 변경되었습니다. 장치를 확인하고 다시 시작하세요."
    }

    func configurationChanged() {
        refreshDevice()
        guard !preparingOutput, playing || monitoring else { return }
        if mixer.engine.isRunning && mixer.routeMatches { return }
        resetRoute()
        message = "오디오 구성이 변경되었습니다. 장치를 확인하고 다시 시작하세요."
    }

    func startMonitor() {
        guard !preparingOutput, !monitorPending, !monitoring, let input = inputDevice, let output = outputDevice else {
            message = "입력 및 출력 장치를 확인하세요."
            return
        }
        monitorTask = Task { @MainActor in
            defer { monitorTask = nil }
            let allowed = await AVCaptureDevice.requestAccess(for: .audio)
            guard !Task.isCancelled else { return }
            guard allowed else {
                message = "시스템 설정 → 개인정보 보호 및 보안 → 마이크에서 입력 권한을 허용하세요."
                return
            }
            do {
                let unit = try await InstrumentMonitor.makeUnit()
                try Task.checkCancellation()
                guard inputDevice == input, outputDevice == output else { return }
                let resume = playing
                if resume { pause() }
                defer { if resume && monitoring { play() } }
                try mixer.configure(output: output, input: input)
                try await Task.sleep(for: .milliseconds(150))
                try await mixer.enableMonitor(unit: unit, channel: inputChannel, gain: inputGain)
                monitoring = true
                message = ""
            } catch is CancellationError {
                return
            } catch { resetRoute(); message = error.localizedDescription }
        }
    }

    func updateInput() {
        guard monitoring else { return }
        do { try mixer.monitor?.route(channel: inputChannel, gain: inputGain) }
        catch { endMonitor(); message = error.localizedDescription }
    }

    func shutdown() {
        cancelImport()
        stop()
        endMonitor()
        flushSaves()
    }

    func endMonitor() {
        monitorTask?.cancel()
        let resume = monitoring && playing
        if resume { pause() }
        mixer.disableMonitor()
        monitoring = false
        inputDB = nil
        monitorDB = nil
        if !playing {
            mixer.stop()
            mixer.releaseRoute()
        }
        if resume { play() }
    }

    func cancelImport() {
        guard importTask != nil else { return }
        cancelling = true
        importTask?.cancel()
        separator.cancel()
    }

    func importSong(_ url: URL) { beginOpen(url, manifest: false) }
    func openProject(_ url: URL) { beginOpen(url, manifest: true) }

    func savePackage(to destination: URL) {
        guard opening == nil, let source = project else { return }
        stop()
        opening = destination
        phase = "연습 프로젝트 저장 중…"
        message = ""
        importTask = Task {
            defer { opening = nil; importTask = nil; cancelling = false }
            do {
                let saved = try await store.savePackage(source, to: destination)
                guard !Task.isCancelled else { return }
                try activate(saved)
                message = "연습 프로젝트 저장 완료 · " + destination.lastPathComponent
            } catch {
                if Task.isCancelled { message = "저장을 취소했습니다." }
                else if (error as? CocoaError)?.code == .fileWriteOutOfSpace || (error as? POSIXError)?.code == .ENOSPC {
                    message = "디스크 공간이 부족합니다."
                } else { message = "연습 프로젝트 저장 실패 · " + error.localizedDescription }
            }
        }
    }

    private func beginOpen(_ url: URL, manifest: Bool) {
        guard opening == nil else { return }
        stop()
        flushSaves()
        opening = url
        phase = "저장된 프로젝트 확인 중…"
        message = ""
        importTask = Task {
            defer { opening = nil; importTask = nil; cancelling = false }
            do {
                let saved: SavedProject
                if manifest {
                    if url.pathExtension.lowercased() == "stemplay" || url.hasDirectoryPath {
                        saved = try await store.readProject(url)
                    } else if url.lastPathComponent == "project.json" {
                        saved = try await store.readProject(url.deletingLastPathComponent())
                    } else {
                        throw PlaybackError(message: ".stemplay 또는 project.json을 선택하세요.")
                    }
                } else {
                    let key = try await store.sourceKey(url)
                    if let cached = try await store.lookup(key) {
                        saved = cached
                    } else {
                        saved = try await separateAndSave(url, key: key)
                    }
                }
                try Task.checkCancellation()
                try activate(saved)
                message = "저장된 프로젝트 · " + title
            } catch {
                message = Task.isCancelled ? "열기를 취소했습니다." : error.localizedDescription
            }
        }
    }

    private func activate(_ saved: SavedProject) throws {
        try mixer.load(saved.stems)
        endMonitor()
        project = saved
        directory = saved.stems
        title = saved.manifest.schemaVersion == 2 ? saved.folder.lastPathComponent : saved.manifest.name
        length = mixer.length
        sampleRate = mixer.sampleRate
        mix = MixerState()
        for stem in Stem.allCases {
            let track = saved.manifest.tracks[stem.rawValue]!
            mix.setVolume(track.volume, for: stem)
            mix.setMuted(track.mute, for: stem)
            mix.setSolo(track.solo, for: stem)
        }
        for stem in Stem.allCases { applyMix(for: stem) }
    }

    private func separateAndSave(_ source: URL, key: String) async throws -> SavedProject {
        let stage = store.root.appendingPathComponent(".import-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: stage) }
        let copy = stage.appendingPathComponent("source").appendingPathExtension(source.pathExtension)
        try await store.snapshot(source, to: copy, expected: key)
        try Task.checkCancellation()
        phase = "6트랙으로 분리 중…"
        let _: URL = try await withCheckedThrowingContinuation { continuation in
            do { try separator.start(copy, job: stage) { continuation.resume(with: $0) } }
            catch { continuation.resume(throwing: error) }
        }
        try Task.checkCancellation()
        phase = "프로젝트 저장 중…"
        try FileManager.default.removeItem(at: copy)
        return try await store.commit(stage: stage, source: source, key: key)
    }

    func loadFolder(_ url: URL, name: String? = nil) {
        stop()
        do {
            try mixer.load(url)
            length = mixer.length
            sampleRate = mixer.sampleRate
            project = nil
            directory = url
            title = name ?? url.lastPathComponent
            message = ""
        } catch { message = error.localizedDescription }
    }

    func refreshPosition() {
        if playing && !preparingOutput { position = max(position, mixer.currentFrame) }
    }

    func pause() {
        guard playing else { return }
        refreshPosition()
        halt(at: position)
    }

    func seek(to frame: Int64) {
        guard length > 0, opening == nil else { return }
        position = min(length, max(0, frame))
        if position == length { halt(at: length) }
        else if playing && !preparingOutput { play() }
    }

    func stop() { halt(at: 0) }

    private func halt(at frame: Int64) {
        preparingOutput = false
        position = frame
        generation = UUID()
        mixer.stop()
        playing = false
    }

    func play() {
        guard length > 0, opening == nil, !monitorPending || monitoring || playing else { return }
        if position == length { position = 0 }
        let id = UUID()
        generation = id
        do {
            if !mixer.engine.isInManualRenderingMode && !monitoring && !playing {
                guard let outputDevice else { throw PlaybackError(message: "출력 장치를 선택하세요.") }
                let switching = mixer.engine.outputNode.auAudioUnit.deviceID != outputDevice.id
                try mixer.configure(output: outputDevice)
                if switching {
                    // HAL can stop the engine asynchronously after setDeviceID returns.
                    preparingOutput = true
                    playing = true
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(150))
                        guard let self, self.generation == id else { return }
                        self.preparingOutput = false
                        self.playing = false
                        guard self.mixer.routeMatches else {
                            self.message = "출력 장치 연결을 확인하세요."
                            return
                        }
                        self.play()
                    }
                    return
                }
            }
            try mixer.play(from: position) { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.generation == id else { return }
                    self.halt(at: self.length)
                }
            }
            playing = true
            message = ""
        } catch {
            stop()
            message = error.localizedDescription
        }
    }
}
