import AVFoundation
import Combine
import Observation

@MainActor @Observable
final class PlayerSession {
    private let mixer: StemMixer

    init(mixer: StemMixer = StemMixer()) { self.mixer = mixer }

    let separator = SongSeparator()
    private(set) var title = "원곡 선택"
    private(set) var directory: URL?
    private(set) var mix = MixerState()
    private(set) var playing = false
    private var generation = UUID()
    private(set) var message = ""
    private(set) var output = "재생 시 확인"

    private(set) var inputDevice = InputDevice.current()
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
    }

    func setMuted(_ enabled: Bool, for stem: Stem) {
        mix.setMuted(enabled, for: stem)
        applyMix(for: stem)
    }

    private func applyMix(for stem: Stem) {
        mixer.setVolume(mix.volume(for: stem), for: stem, muted: mix.muted.contains(stem))
    }

    func refreshLevels() {
        if monitoring {
            inputDB = mixer.monitor?.inputLevel(channel: inputChannel)
            monitorDB = mixer.monitor?.outputLevel()
        }
    }

    func refreshDevice() {
        let current = InputDevice.current()
        if current != inputDevice {
            endMonitor()
            inputDevice = current
            message = "입력 장치가 변경되었습니다. 모니터 설정을 확인하세요."
        }
    }

    func configurationChanged() {
        // An input graph activation can deliver a queued notification after start succeeds.
        if monitoring, mixer.engine.isRunning, InputDevice.current() == inputDevice,
           mixer.outputName == output { return }
        stop()
        endMonitor()
        output = "재생 시 확인"
        message = "출력 구성이 변경되었습니다. 장치를 확인하고 다시 재생하세요."
    }

    func startMonitor() {
        inputDevice = InputDevice.current()
        guard inputDevice?.name.localizedCaseInsensitiveContains("Scarlett") == true else {
            message = "시스템 설정 → 사운드 → 입력에서 Scarlett을 선택하세요."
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
                try mixer.enableMonitor(unit: unit, channel: inputChannel, gain: inputGain)
                monitoring = true
                output = mixer.outputName ?? "장치 이름 확인 불가"
                message = ""
            } catch is CancellationError {
                return
            } catch { message = error.localizedDescription }
        }
    }

    func updateInput() {
        guard monitoring else { return }
        do { try mixer.monitor?.route(channel: inputChannel, gain: inputGain) }
        catch { endMonitor(); message = error.localizedDescription }
    }

    func endMonitor() {
        monitorTask?.cancel()
        mixer.disableMonitor()
        monitoring = false
        inputDB = nil
        monitorDB = nil
        if !playing { mixer.stop() }
    }

    func importSong(_ url: URL) {
        stop()
        message = ""
        do {
            try separator.start(url) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let tracks): loadFolder(tracks, name: url.lastPathComponent)
                case .failure(let error):
                    message = error is CancellationError ? "분리를 취소했습니다." : error.localizedDescription
                }
            }
        } catch { message = error.localizedDescription }
    }

    func loadFolder(_ url: URL, name: String? = nil) {
        stop()
        do {
            try mixer.load(url)
            directory = url
            title = name ?? url.lastPathComponent
            message = ""
        } catch { message = error.localizedDescription }
    }

    func stop() {
        generation = UUID()
        mixer.stop()
        playing = false
    }

    func play() {
        let id = UUID()
        generation = id
        do {
            try mixer.play { [weak self] in
                DispatchQueue.main.async { [weak self] in
                    if self?.generation == id { self?.stop() }
                }
            }
            output = mixer.outputName ?? "장치 이름 확인 불가"
            playing = true
            message = ""
        } catch {
            stop()
            output = "확인 필요"
            message = error.localizedDescription
        }
    }
}
