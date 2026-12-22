import AVFoundation
import Combine
import Observation

@MainActor @Observable
final class PlayerSession {
    private let mixer: StemMixer

    let store: ProjectStore
    private(set) var project: SavedProject?
    private let saves = DispatchQueue(label: "StemPlay.project-saves")
    private var mixNeedsSave = false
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
        // A package stores takes and mixer settings in the same manifest.
        if takeBusy { mixNeedsSave = true; return }
        mixNeedsSave = false
        current.manifest.update(mix)
        project = current
        enqueueSave(current, practice: false)
    }

    private func enqueueSave(_ snapshot: SavedProject, practice: Bool) {
        saves.async { [weak self] in
            do {
                if practice { try ProjectStore.writePractice(snapshot) }
                else { try ProjectStore.write(snapshot) }
            }
            catch {
                Task { @MainActor in
                    let prefix = practice ? "연습 설정 저장 실패 · " : "믹서 저장 실패 · "
                    self?.report("변경 내용을 저장하지 못했습니다", prefix + error.localizedDescription)
                }
            }
        }
    }

    let separator = SongSeparator()
    private(set) var title = "원곡 선택"
    private(set) var directory: URL?
    private(set) var mix = MixerState()
    private(set) var playing = false
    private(set) var position: Int64 = 0
    private(set) var recordingRange: Range<Int64>?
    private(set) var loopEnabled = false
    var showLoopSettings = false
    var snapLoop = true
    var loopRange: Range<Int64>? { project?.practice.playbackLoop?.range(length: length) }
    // Audition the exact selection without snapping or replacing the saved A–B.
    private var playbackRange: Range<Int64>? { recordingRange ?? (loopEnabled ? loopRange : nil) }
    var previewingSelection: Bool { playing && !recording && recordingRange != nil }
    var activeLoop: Range<Int64>? { previewingSelection || loopEnabled ? playbackRange : nil }
    private(set) var length: Int64 = 0
    private(set) var sampleRate: Double = 0
    var paused: Bool { !playing && position > 0 && position < length }
    private var generation = UUID()
    private(set) var preparingOutput = false
    private(set) var message = ""

    struct Problem: Hashable {
        let title: String
        let detail: String
    }

    // A later status update must not erase a pending error. Repeated writes
    // (for example dragging a fader on a full disk) share a single dialog.
    private var problems: [Problem] = []
    var problem: Problem? { problems.first }

    private func report(_ title: String, _ detail: String) {
        message = detail
        let problem = Problem(title: title, detail: detail)
        if !problems.contains(problem) { problems.append(problem) }
    }

    func acknowledgeProblem() {
        guard let problem else { return }
        problems.removeFirst()
        if message == problem.detail { message = "" }
    }

    private(set) var routeInfo: String?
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
    private(set) var monitorClipping = false
    private var monitorTask: Task<Void, Never>?

    var monitorPending: Bool { monitorTask != nil }
    var configurationChanges: NotificationCenter.Publisher {
        NotificationCenter.default.publisher(for: .AVAudioEngineConfigurationChange, object: mixer.engine)
    }

    func setMasterVolume(_ value: Float) {
        guard opening == nil, value != mix.masterVolume else { return }
        mix.setMasterVolume(value)
        for stem in Stem.allCases { applyMix(for: stem) }
        saveMix()
    }

    func setMonitorVolume(_ value: Float) {
        guard opening == nil, value != mix.monitorVolume else { return }
        mix.setMonitorVolume(value)
        updateInput()
        saveMix()
    }

    func setLinkedVolume(_ value: Float, for stem: Stem) {
        guard mix.masterVolume > 0 else { return }
        setVolume(value / mix.masterVolume, for: stem)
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
        // Master scales the backing players only. The shared output stays at unity.
        mixer.setVolume(mix.linkedVolume(for: stem), for: stem, muted: !mix.isAudible(stem))
    }

    func refreshLevels() {
        if monitoring {
            inputDB = mixer.monitor?.inputLevel(channel: inputChannel)
            monitorDB = mixer.monitor?.outputLevel()
            monitorClipping = mixer.monitor?.isOutputClipping() ?? false
        }
    }

    func selectDevice(_ uid: String?, input: Bool) {
        resetRoute()
        if input { inputUID = uid; inputChannel = 1 }
        else { outputUID = uid }
        message = ""
    }

    private func resetRoute() {
        routeInfo = nil
        if takeBusy {
            recordTask?.cancel()
            mixer.removeCapture()
        }
        if playing { pause() }
        generation = UUID()
        preparingOutput = false
        endMonitor()
    }

    func refreshDevice() {
        updateDevices(AudioDevice.devices(), input: AudioDevice.defaultUID(input: true),
                      output: AudioDevice.defaultUID(input: false))
        if (monitoring || recording) && !mixer.engine.isInManualRenderingMode && !mixer.receivingInput {
            if recording { resetRoute() } else { endMonitor() }
            report("악기 입력이 중단되었습니다", "입력 장치를 확인하고 모니터를 다시 켜세요.")
        }
        guard mixer.engine.isRunning, let route = mixer.route else { routeInfo = nil; return }
        let device = HALBufferDevice(id: route.id)
        guard let rate = device.nominalRate, let frames = device.frames else { routeInfo = nil; return }
        routeInfo = "\((rate / 1000).formatted()) kHz · \(frames) frames"
    }

    func updateDevices(_ list: [AudioDevice], input: String?, output: String?) {
        let oldInput = inputDevice
        let oldOutput = outputDevice
        if devices != list { devices = list }
        if defaultInput != input { defaultInput = input }
        if defaultOutput != output { defaultOutput = output }
        guard oldInput != inputDevice || oldOutput != outputDevice else { return }
        let interrupted = playing || monitoring || recording || monitorPending
        resetRoute()
        if inputChannel > (inputDevice?.inputs ?? 0) { inputChannel = 1 }
        if interrupted || (oldInput != nil && inputDevice == nil) || (oldOutput != nil && outputDevice == nil) {
            report("오디오 장치가 변경되었습니다", "입출력 장치와 채널을 확인하고 다시 시작하세요.")
        } else {
            message = "오디오 장치가 변경되었습니다."
        }
    }

    func configurationChanged() {
        refreshDevice()
        guard !preparingOutput, playing || monitoring || recording else { return }
        if mixer.engine.isRunning && mixer.routeMatches { return }
        resetRoute()
        report("오디오 구성이 변경되었습니다", "입출력 장치와 채널을 확인하고 다시 시작하세요.")
    }

    private(set) var metronome = MetronomeSettings()
    private(set) var clickEnabled = false
    private var beatTask: Task<Void, Never>?
    private var clickNeedsSave = false
    var showClickSettings = false
    var zoomToBars = false
    var analyzingBeats: Bool { beatTask != nil }
    var grid: BeatGrid? { metronome.grid(rate: sampleRate) }

    private var tempoTask: Task<Void, Never>?
    var analyzingTempo: Bool { tempoTask != nil }
    var tempo: Tempo? { project?.practice.tempo }
    var followsTempo: Bool { tempo?.enabled == true }
    var playbackSpeed: Double { project?.practice.speed ?? 1 }

    private func cancelTempoAnalysis() {
        tempoTask?.cancel()
        tempoTask = nil
    }

    func setTempoFollowing(_ enabled: Bool) {
        if !enabled { cancelTempoAnalysis() }
        guard canEdit, enabled != followsTempo, !analyzingTempo, !analyzingBeats, let directory else { return }
        if var saved = tempo {
            saved.enabled = enabled
            applyTempo(saved)
            return
        }
        guard enabled else { return }
        if let grid {
            applyTempo(Tempo(reference: grid.bpm))
            return
        }
        tempoTask = Task(priority: .utility) { [weak self] in
            do {
                let reference = try await TempoAnalyzer.estimate(in: directory)
                guard let self, !Task.isCancelled else { return }
                self.tempoTask = nil
                guard self.directory == directory, self.canEdit else { return }
                self.applyTempo(Tempo(reference: reference))
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.tempoTask = nil
                self.report("템포를 분석하지 못했습니다", error.localizedDescription)
            }
        }
    }

    func setTempoBPM(_ value: Int) {
        guard canEdit, var setting = tempo, setting.enabled else { return }
        setting.target = setting.clamped(value)
        applyTempo(setting)
    }

    func restoreTempo(of index: Int) {
        guard canEdit, visible(index), !analyzingTempo, var setting = tempo else { return }
        let recorded = takes[index].recordedBPM
        setting.enabled = recorded != nil
        if let recorded { setting.target = recorded }
        applyTempo(setting)
    }

    private func applyTempo(_ setting: Tempo) {
        guard setting.valid, setting != tempo else { return }
        let resume = playing
        if resume { pause() }
        updatePractice {
            $0.tempo = setting
            $0.speed = setting.speed
        }
        message = ""
        if resume { play() }
    }

    var takes: [RecordedTake] { project?.practice.takes ?? [] }
    var selectedTake: Int? { project?.practice.selection }
    var simultaneous: Bool { project?.practice.simultaneous == true }
    var activeTakes: [Int] { takes.indices.filter { !takes[$0].isRemoved } }
    var audibleTakes: Set<String> { project?.practice.audiblePaths ?? [] }
    private(set) var editingTake: Int?
    private struct Edit {
        let index: Int
        let take: RecordedTake
        let selection: String?
        let editing: Int?
    }
    private var history: [Edit] = []
    private var savingEdit = false
    var canEdit: Bool { project != nil && !takeBusy && opening == nil && !monitorPending && !preparingOutput }
    var canUndoEdit: Bool { canEdit && !history.isEmpty }
    private var captureStart: Int64 = 0
    private var capture: TakeCapture?
    private var recordTask: Task<Void, Never>?
    private(set) var recording = false
    var takeBusy: Bool { recordTask != nil || savingEdit }

    var takeVolume: Float {
        guard let selectedTake, takes.indices.contains(selectedTake) else { return 1 }
        return takes[selectedTake].playbackVolume ?? 1
    }

    func setTakeVolume(_ value: Float) {
        if let selectedTake { setTakeVolume(value, at: selectedTake) }
    }

    private func updatePractice(_ change: (inout PracticeState) -> Void) {
        guard !takeBusy, opening == nil, var current = project else { return }
        change(&current.practice)
        guard current.practice != project?.practice else { return }
        project = current
        mixer.applyTakes(current.practice)
        enqueueSave(current, practice: true)
    }

    private func visible(_ index: Int) -> Bool {
        takes.indices.contains(index) && !takes[index].isRemoved
    }

    func setTakeVolume(_ value: Float, at index: Int) {
        guard visible(index) else { return }
        updatePractice { $0.takes[index].playbackVolume = min(1, max(0, value)) }
    }

    func setTakeMuted(_ value: Bool, at index: Int) {
        guard simultaneous, visible(index) else { return }
        updatePractice { $0.takes[index].mute = value }
    }

    func setTakeSolo(_ value: Bool, at index: Int) {
        guard simultaneous, visible(index) else { return }
        updatePractice { $0.takes[index].solo = value }
    }

    func setSimultaneous(_ value: Bool) {
        updatePractice { $0.simultaneous = value }
    }

    func selectTake(_ index: Int?) {
        guard canEdit, index != selectedTake else { return }
        if let index, !visible(index) { return }
        // Restart at the exact common frame to avoid a crossfade between comparison targets.
        let resume = playing && !simultaneous
        if resume { pause() }
        defer { if resume { play() } }
        updatePractice { practice in
            practice.selectedPath = index.map { practice.takes[$0].path }
        }
    }

    func selectBlock(_ index: Int?) {
        guard canEdit else { return }
        if let index, !visible(index) { return }
        editingTake = index
    }

    func moveTake(_ index: Int, to frame: Int64) {
        guard canEdit, visible(index), var practice = project?.practice else { return }
        let take = takes[index]
        let position = take.constrained(frame, length: length, rate: sampleRate)
        guard take.position != position, take.duration(at: sampleRate) <= length else { return }
        practice.takes[index].placement = position
        commitEdit(practice, index: index, editing: index)
    }

    func deleteTake(_ index: Int) {
        guard canEdit, visible(index), var practice = project?.practice else { return }
        practice.takes[index].removed = true
        if index == selectedTake { practice.selectedPath = nil }
        commitEdit(practice, index: index, editing: editingTake == index ? nil : editingTake)
    }

    func undoTakeEdit() {
        guard canUndoEdit, let edit = history.last, var practice = project?.practice else { return }
        practice.takes[edit.index] = edit.take
        practice.selectedPath = edit.selection
        commitEdit(practice, index: edit.index, editing: edit.editing, undo: true)
    }

    // Publish an edit only after the atomic metadata write succeeds. No WAV is
    // changed, and later mixer saves are merged with the committed practice.
    private func commitEdit(_ practice: PracticeState, index: Int, editing: Int?, undo: Bool = false) {
        guard var current = project else { return }
        let previous = Edit(index: index, take: takes[index], selection: current.practice.selectedPath, editing: editingTake)
        current.practice = practice
        let snapshot = current
        savingEdit = true
        saves.async { [weak self] in
            let result = Result { try ProjectStore.writePractice(snapshot) }
            Task { @MainActor in
                guard let self else { return }
                self.savingEdit = false
                switch result {
                case .success:
                    let reschedule = self.playing &&
                        (previous.take.isRemoved || previous.take.position != practice.takes[index].position)
                    if reschedule { self.pause() }
                    self.project = snapshot
                    self.editingTake = editing
                    if undo { self.history.removeLast() }
                    else { self.history.append(previous) }
                    self.mixer.applyTakes(practice)
                    if reschedule { self.play() }
                case .failure(let error):
                    self.report("테이크 편집을 적용하지 못했습니다", "테이크 편집 저장 실패 · " + error.localizedDescription)
                }
                if self.clickNeedsSave { self.saveClick() }
                if self.mixNeedsSave { self.saveMix() }
            }
        }
    }

    // Reject a loopback before requesting permission or interrupting playback.
    private func validInput(_ input: AudioDevice, output: AudioDevice) -> Bool {
        do {
            _ = try AudioRoute(output: output, input: input)
            return true
        } catch {
            report("악기 입력을 확인하세요", error.localizedDescription)
            return false
        }
    }

    private func prepareInput(input: AudioDevice, output: AudioDevice) async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw PlaybackError(message: "시스템 설정 → 개인정보 보호 및 보안 → 마이크에서 입력 권한을 허용하세요.")
        }
        try Task.checkCancellation()
        let unit = try await InstrumentMonitor.makeUnit()
        try Task.checkCancellation()
        guard inputDevice == input, outputDevice == output else { throw CancellationError() }
        try mixer.configure(output: output, input: input)
        try await Task.sleep(for: .milliseconds(150))
        try await mixer.enableMonitor(unit: unit, channel: inputChannel)
    }

    func startRecording() {
        guard let input = inputDevice, let output = outputDevice else {
            report("오디오 장치를 확인하세요", "악기 입력과 출력 장치를 선택한 후 다시 시도하세요.")
            return
        }
        guard validInput(input, output: output) else { return }
        startRecording { [self] in
            if !monitoring { try await prepareInput(input: input, output: output) }
            try Task.checkCancellation()
            return try mixer.capture(channel: inputChannel)
        }
    }

    func startRecording(using prepare: @escaping @MainActor () async throws -> TakeCapture) {
        guard !takeBusy, !analyzingTempo, !analyzingBeats, !monitorPending, !preparingOutput, opening == nil,
              let source = project else { return }
        let resume = playing
        if playing { pause() }
        let wasLooping = loopEnabled
        loopEnabled = false
        let previous = position
        let origin = recordingRange?.lowerBound ?? (position == length ? 0 : position)
        let end = recordingRange?.upperBound ?? length
        position = origin
        captureStart = origin
        let silent = !monitoring
        message = "녹음 준비 중…"
        recordTask = Task {
            var failedToStart = false
            defer {
                mixer.removeCapture()
                capture = nil
                recording = false
                if silent { endMonitor() }
                recordTask = nil
                if clickNeedsSave { saveClick() }
                if mixNeedsSave { saveMix() }
                if failedToStart { loopEnabled = wasLooping }
                if failedToStart && resume && !Task.isCancelled {
                    let reason = message
                    position = previous
                    play()
                    if playing { message = reason }
                }
            }
            do {
                // Serialize pending mixer autosaves before adding a take to the manifest.
                await withCheckedContinuation { continuation in
                    saves.async { continuation.resume() }
                }
                try Task.checkCancellation()
                let stream = try await prepare()
                try Task.checkCancellation()
                capture = stream
                recording = true
                try schedulePlayback(recordingUntil: end)
                message = "녹음 중 · 테이크 " + String(takes.count + 1)
                let saved = try await store.record(stream, in: source, start: mixer.scheduledHost,
                                                   songFrame: origin, until: end)
                mixer.removeCapture()
                project = saved
                editingTake = nil
                try mixer.prepareTakes(saved.practice, folder: saved.folder)
                message = "테이크 " + String(takes.count) + " 저장 완료"
            } catch {
                failedToStart = capture == nil
                if playing { halt(at: origin) }
                if Task.isCancelled {
                    if problem == nil { report("녹음이 중단되었습니다", "입력 장치가 변경되어 녹음을 중단했습니다.") }
                } else {
                    report("녹음을 완료하지 못했습니다", error.localizedDescription)
                }
            }
        }
    }

    func stopRecording() {
        guard recording else { return }
        halt(at: captureStart)
    }

    func startMonitor() {
        guard !takeBusy, !preparingOutput, !monitorPending, !monitoring, let input = inputDevice, let output = outputDevice else {
            report("오디오 장치를 확인하세요", "악기 입력과 출력 장치를 선택한 후 다시 시도하세요.")
            return
        }
        guard validInput(input, output: output) else { return }
        monitorTask = Task { @MainActor in
            defer { monitorTask = nil }
            guard !Task.isCancelled else { return }
            let resume = playing
            if resume { pause() }
            do {
                try await prepareInput(input: input, output: output)
                try mixer.monitor?.route(channel: inputChannel, gain: inputGain, outputVolume: mix.monitorVolume)
                monitoring = true
                message = ""
                if resume { play() }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                resetRoute()
                monitorTask = nil
                if resume && outputDevice == output { play() }
                report("모니터링을 시작하지 못했습니다", error.localizedDescription)
            }
        }
    }

    func updateInput() {
        guard monitoring else { return }
        do { try mixer.monitor?.route(channel: inputChannel, gain: inputGain, outputVolume: mix.monitorVolume) }
        catch { endMonitor(); report("모니터링이 중단되었습니다", error.localizedDescription) }
    }

    func shutdown() {
        cancelBeatAnalysis()
        cancelTempoAnalysis()
        recordTask?.cancel()
        mixer.removeCapture()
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
        monitorClipping = false
        if !playing {
            routeInfo = nil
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
        guard !takeBusy, opening == nil, let source = project else { return }
        cancelBeatAnalysis()
        cancelTempoAnalysis()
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
                    report("연습 프로젝트 저장 실패", "디스크 공간이 부족합니다.")
                } else { report("프로젝트를 저장하지 못했습니다", "연습 프로젝트 저장 실패 · " + error.localizedDescription) }
            }
        }
    }

    private func beginOpen(_ url: URL, manifest: Bool) {
        guard !takeBusy, opening == nil else { return }
        cancelBeatAnalysis()
        cancelTempoAnalysis()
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
                message = saved.manifest.schemaVersion == 1 ? "연주 녹음 가능 · 앱에 자동 저장" : "프로젝트 · " + title
            } catch {
                if Task.isCancelled { message = "열기를 취소했습니다." }
                else { report(manifest ? "프로젝트를 열지 못했습니다" : "원곡을 열지 못했습니다", error.localizedDescription) }
            }
        }
    }

    private func activate(_ saved: SavedProject) throws {
        try mixer.load(saved.stems)
        endMonitor()
        try mixer.prepareTakes(saved.practice, folder: saved.folder)
        editingTake = nil
        history.removeAll()
        project = saved
        directory = saved.stems
        resetLoop()
        title = saved.manifest.schemaVersion == 2 ? saved.folder.lastPathComponent : saved.manifest.name
        length = mixer.length
        sampleRate = mixer.sampleRate
        resetMetronome(saved.practice.metronome)
        mix = MixerState()
        mix.setMasterVolume(saved.manifest.masterVolume ?? 1)
        mix.setMonitorVolume(saved.manifest.monitorVolume ?? 1)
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
        let input: URL
        if ["mp4", "m4a"].contains(source.pathExtension.lowercased()) {
            phase = "오디오 트랙 추출 중…"
            input = stage.appendingPathComponent("audio.wav")
            try await MediaAudio.extract(copy, to: input)
            try FileManager.default.removeItem(at: copy)
            try Task.checkCancellation()
        } else {
            input = copy
        }
        phase = "6트랙으로 분리 중…"
        let _: URL = try await withCheckedThrowingContinuation { continuation in
            do { try separator.start(input, job: stage) { continuation.resume(with: $0) } }
            catch { continuation.resume(throwing: error) }
        }
        try Task.checkCancellation()
        phase = "분리 결과 자동 저장 중…"
        try FileManager.default.removeItem(at: input)
        return try await store.commit(stage: stage, source: source, key: key)
    }

    func loadFolder(_ url: URL, name: String? = nil) {
        cancelBeatAnalysis()
        cancelTempoAnalysis()
        stop()
        do {
            try mixer.load(url)
            resetMetronome(nil)
            length = mixer.length
            sampleRate = mixer.sampleRate
            project = nil
            editingTake = nil
            history.removeAll()
            resetLoop()
            directory = url
            title = name ?? url.lastPathComponent
            message = ""
        } catch { report("스템 폴더를 열지 못했습니다", error.localizedDescription) }
    }

    func refreshPosition() {
        if playing && !preparingOutput {
            position = activeLoop != nil ? mixer.currentFrame : max(position, mixer.currentFrame)
        }
    }

    func pause() {
        guard playing else { return }
        refreshPosition()
        halt(at: position)
    }

    func seek(to frame: Int64, selectingTo other: Int64? = nil) {
        guard !takeBusy, length > 0, opening == nil else { return }
        let a = min(length, max(0, frame))
        let b = min(length, max(0, other ?? frame))
        position = min(a, b)
        if a != b {
            recordingRange = position..<max(a, b)
            loopEnabled = false
        } else if !previewingSelection || recordingRange?.contains(position) != true {
            recordingRange = nil
            if loopRange?.contains(position) == false { loopEnabled = false }
        }
        if position == length { halt(at: length) }
        else if playing && !preparingOutput { play() }
    }

    func stop() { halt(at: playbackRange?.lowerBound ?? 0) }

    private func halt(at frame: Int64, captureEnd: UInt64? = nil) {
        if recording {
            capture?.finish(at: captureEnd ?? mach_absolute_time())
            recording = false
            message = "테이크 저장 중…"
        }
        preparingOutput = false
        position = frame
        generation = UUID()
        mixer.stop()
        if !mixer.engine.isRunning { routeInfo = nil }
        playing = false
    }

    func play() {
        guard !takeBusy, length > 0, opening == nil, !monitorPending || monitoring || playing else { return }
        if let range = playbackRange, !range.contains(position) { position = range.lowerBound }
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
                            self.report("재생을 시작하지 못했습니다", "출력 장치 연결을 확인하세요.")
                            return
                        }
                        self.play()
                    }
                    return
                }
            }
            try schedulePlayback()
        } catch {
            stop()
            report("재생을 시작하지 못했습니다", error.localizedDescription)
        }
    }

    private func schedulePlayback(recordingUntil end: Int64? = nil) throws {
        let id = UUID()
        generation = id
        let loop = end == nil ? playbackRange : nil
        try mixer.play(from: position, recordingUntil: end, speed: playbackSpeed, loop: loop) { [weak self] in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.generation == id else { return }
                if let end {
                    // The callback can arrive after the final sample. Trim by song time.
                    let duration = Double(end - self.captureStart) / (self.sampleRate * self.playbackSpeed)
                    let host = self.mixer.scheduledHost + AVAudioTime.hostTime(forSeconds: duration)
                    self.halt(at: self.captureStart, captureEnd: host)
                } else {
                    self.halt(at: self.length)
                }
            }
        }
        playing = true
        message = ""
    }
}

extension PlayerSession {
    private func cancelBeatAnalysis() {
        beatTask?.cancel()
        beatTask = nil
    }

    private func resetMetronome(_ saved: MetronomeSettings?) {
        metronome = saved ?? MetronomeSettings()
        clickNeedsSave = false
        clickEnabled = false
        showClickSettings = false
        zoomToBars = false
        applyClick()
    }

    private func applyClick() {
        mixer.setClick(grid: grid, accent: metronome.accent, volume: clickEnabled ? metronome.volume : 0)
    }

    // A pending take/edit owns its snapshot. Merge fader changes after its
    // commit so that a v2 autosave cannot overwrite a newly recorded take.
    private func saveClick() {
        applyClick()
        if takeBusy { clickNeedsSave = true; return }
        clickNeedsSave = false
        guard var current = project else { return }
        current.practice.metronome = metronome
        project = current
        enqueueSave(current, practice: true)
    }

    func setClickVolume(_ value: Float) {
        guard opening == nil, project != nil, value.isFinite else { return }
        let volume = min(1, max(0, value))
        guard volume != metronome.volume else { return }
        metronome.volume = volume
        saveClick()
    }

    func setAccent(_ value: Bool) {
        guard opening == nil, project != nil else { return }
        metronome.accent = value
        saveClick()
    }

    func toggleClick() {
        guard opening == nil, project != nil else { return }
        if analyzingBeats { cancelBeatAnalysis(); return }
        if grid != nil {
            clickEnabled.toggle()
            applyClick()
            return
        }
        guard canEdit, !analyzingTempo, let directory else { return }
        let reference = tempo?.reference
        beatTask = Task(priority: .utility) { [weak self] in
            do {
                let result = try await TempoAnalyzer.beatGrid(in: directory, reference: reference)
                guard let self, !Task.isCancelled, self.directory == directory else { return }
                self.beatTask = nil
                self.metronome.automatic = result
                self.clickEnabled = true
                if result.uncertain { self.showClickSettings = true }
                self.saveClick()
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.beatTask = nil
                self.showClickSettings = true
                self.report("메트로놈 자동 정렬 실패", error.localizedDescription +
                    " 설정에서 두 지점의 첫 박과 마디 수를 지정할 수 있습니다.")
            }
        }
    }

    var canAlign: Bool { canEdit && !analyzingTempo && !analyzingBeats }

    func markDownbeat() {
        guard canAlign, position < length else { return }
        if playing { pause() }
        guard let current = grid ?? tempo.map({ BeatGrid(bpm: $0.reference, origin: Double(position)) }) else { return }
        metronome.manual = current.aligning(position, rate: sampleRate)
        metronome.milliseconds = 0
        clickEnabled = true
        saveClick()
    }

    @discardableResult
    func markBars(start: Int64, end: Int64, bars: Int) -> Bool {
        guard canAlign, start >= 0, end <= length, end > start, (1...64).contains(bars) else { return false }
        let bpm = Double(bars * 4) * 60 * sampleRate / Double(end - start)
        guard Tempo.detectionRange.contains(bpm) else {
            report("마디 간격을 확인하세요", "두 지점의 첫 박과 그 사이의 마디 수를 다시 확인하세요.")
            return false
        }
        if playing { pause() }
        // Extend the new interval back across preceding bars, preserving any
        // known unmetered introduction without using the old, drifting BPM.
        let interval = Double(end - start) / Double(bars)
        let intro = max(0, grid?.origin ?? 0)
        let preceding = max(0, ((Double(start) - intro) / interval).rounded())
        metronome.manual = BeatGrid(bpm: bpm, origin: Double(start) - preceding * interval)
        metronome.milliseconds = 0
        clickEnabled = true
        saveClick()
        return true
    }

    func nudgeClick(_ delta: Int) {
        guard canAlign, grid != nil, delta == 10 || delta == -10 else { return }
        metronome.milliseconds = min(2000, max(-2000, metronome.milliseconds + delta))
        saveClick()
    }

    func restoreBeatGrid() {
        guard canAlign else { return }
        metronome.manual = nil
        metronome.milliseconds = 0
        if grid == nil {
            clickEnabled = false
            zoomToBars = false
        }
        saveClick()
    }
}

extension PlayerSession {
    private func resetLoop() {
        position = 0
        recordingRange = nil
        loopEnabled = false
        showLoopSettings = false
        snapLoop = true
    }

    private func applyLoop(_ range: Range<Int64>?, enabled: Bool) {
        let reschedule = playing && (enabled || activeLoop != nil)
        if reschedule { refreshPosition() }
        recordingRange = nil
        updatePractice { $0.playbackLoop = range.map(PlaybackLoop.init) }
        loopEnabled = enabled && range != nil
        if let loop = activeLoop, !loop.contains(position) { position = loop.lowerBound }
        if reschedule { play() }
    }

    func toggleLoop() {
        guard canEdit else { return }
        if let selection = recordingRange {
            let range = snapLoop ? grid?.snappedLoop(selection, rate: sampleRate, length: length) ?? selection : selection
            applyLoop(range, enabled: true)
        } else if let range = loopRange {
            applyLoop(range, enabled: !loopEnabled)
        } else {
            showClickSettings = false
            showLoopSettings = true
        }
    }

    func clearLoop() {
        guard canEdit else { return }
        if recordingRange != nil {
            if playing { refreshPosition() }
            recordingRange = nil
            if playing { play() }
        } else {
            applyLoop(nil, enabled: false)
        }
    }

    // Preview only while dragging. Commit once so dragging never repeatedly
    // restarts the transport or enqueues a stream of project writes.
    func adjustedLoop(start: Bool, frame: Int64) -> Range<Int64>? {
        guard canEdit, recordingRange == nil, let range = loopRange else { return nil }
        var value = frame
        if snapLoop, let grid {
            value = grid.barFrame(grid.nearestBar(value, rate: sampleRate), rate: sampleRate)
        }
        value = min(length, max(0, value))
        if start { return value < range.upperBound ? value..<range.upperBound : nil }
        return value > range.lowerBound ? range.lowerBound..<value : nil
    }

    func moveLoopEdge(start: Bool, to frame: Int64) {
        guard let next = adjustedLoop(start: start, frame: frame), next != loopRange else { return }
        applyLoop(next, enabled: loopEnabled)
    }

    func stepLoopEdge(start: Bool, forward: Bool) {
        guard canEdit, recordingRange == nil, let range = loopRange else { return }
        let current = start ? range.lowerBound : range.upperBound
        let target: Int64
        if snapLoop, let grid {
            target = grid.stepBar(from: current, forward: forward, rate: sampleRate)
        } else {
            target = current + Int64((sampleRate / 10).rounded()) * (forward ? 1 : -1)
        }
        let value = max(0, min(length, target))
        guard value != current, start ? value < range.upperBound : value > range.lowerBound else { return }
        applyLoop(start ? value..<range.upperBound : range.lowerBound..<value, enabled: loopEnabled)
    }
}
