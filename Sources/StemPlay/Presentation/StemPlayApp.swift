import SwiftUI
import AVFoundation
import UniformTypeIdentifiers

@main
struct StemPlayApp: App {
    init() { NSApplication.shared.setActivationPolicy(.regular) }
    var body: some Scene {
        Window("StemPlay", id: "player") { PlayerView() }
            .defaultSize(width: 720, height: 620)
            .windowResizability(.contentMinSize)
    }
}

private struct PlayerView: View {
    @State private var mixer = StemMixer()
    @StateObject private var separator = SongSeparator()
    @State private var title = "원곡 선택"
    @State private var directory: URL?
    @State private var levels = Dictionary(uniqueKeysWithValues: Stem.allCases.map { ($0, Float(1)) })
    @State private var muted: Set<Stem> = []
    @State private var playing = false
    @State private var generation = UUID()
    @State private var message = ""
    @State private var output = "재생 시 확인"

    @State private var inputDevice = InputDevice.current()
    @State private var inputChannel = 1
    @State private var inputGain: Float = 0.5
    @State private var monitoring = false
    @State private var inputDB: Float?
    @State private var monitorDB: Float?
    @State private var monitorTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "music.note")
                    .font(.title2).frame(width: 48, height: 48)
                    .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text(separator.song?.lastPathComponent ?? title)
                        .font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(separator.song != nil ? (separator.cancelling ? "취소 중…" : "6트랙으로 분리 중…") : directory == nil ? "원곡을 열어 연습을 시작하세요" :
                            (playing ? "6 stems · 재생 중" : "6 stems · 재생 준비"))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if separator.song != nil {
                    ProgressView().controlSize(.small)
                    Button("취소") { separator.cancel() }.disabled(separator.cancelling)
                } else {
                    Menu {
                        Button("원곡 열기…") { choose(folder: false) }
                        Button("스템 폴더 열기…") { choose(folder: true) }
                    } label: {
                        Label("원곡 열기…", systemImage: "folder")
                    } primaryAction: { choose(folder: false) }
                }
            }
            Button {
                if playing { stop() } else { play() }
            } label: {
                Image(systemName: playing ? "stop.circle.fill" : "play.circle.fill")
                    .font(.system(size: 36))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(playing ? "정지" : "처음부터 재생")
            .help(playing ? "정지" : "처음부터 재생")
            .disabled(directory == nil || separator.song != nil)
            .frame(maxWidth: .infinity)
            Divider()
            Text("Stem Mixer").font(.title2.weight(.bold))
            VStack(spacing: 8) {
                ForEach(Stem.allCases, id: \.self) { stem in
                    HStack(spacing: 10) {
                        Circle().fill(stem.trackColor).frame(width: 10, height: 10)
                        Text(stem.rawValue.capitalized).frame(width: 52, alignment: .leading)
                        Slider(value: Binding(get: { levels[stem]! }, set: { value in
                            levels[stem] = value
                            mixer.setVolume(value, for: stem, muted: muted.contains(stem))
                        }), in: 0...1)
                        .tint(.gray)
                        .accessibilityLabel(stem.rawValue + " 볼륨")
                        Text(levels[stem]!.formatted(.percent.precision(.fractionLength(0))))
                            .monospacedDigit().frame(width: 48, alignment: .trailing)
                        Toggle("M", isOn: Binding(get: { muted.contains(stem) }, set: { enabled in
                            if enabled { muted.insert(stem) } else { muted.remove(stem) }
                            mixer.setVolume(levels[stem]!, for: stem, muted: enabled)
                        }))
                        .toggleStyle(.button).tint(stem.trackColor)
                        .accessibilityLabel(stem.rawValue + " 음소거")
                        .help(stem.rawValue.capitalized + " 음소거")
                        .frame(width: 40)
                    }.frame(minHeight: 28)
                }
            }
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("악기 입력").font(.headline)
                    Text(inputDevice?.name ?? "입력 장치 없음").foregroundStyle(.secondary)
                }
                Spacer()
                Picker("채널", selection: $inputChannel) {
                    Text("Input 1").tag(1)
                    Text("Input 2").tag(2)
                }.fixedSize().onChange(of: inputChannel) { updateInput() }
                Button(monitoring ? "● Monitor ON" : "Monitor OFF") {
                    if monitoring { endMonitor() } else { startMonitor() }
                }.disabled(monitorTask != nil)
            }
            if monitoring {
                Text("입력 " + meterText(inputDB) + "   ·   모니터 출력 " + meterText(monitorDB))
                    .font(.caption).monospacedDigit()
            }
            HStack {
                Text("입력 Gain")
                Slider(value: $inputGain, in: 0...1).onChange(of: inputGain) { updateInput() }
                Text(inputGain.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
            }
            Spacer(minLength: 0)
            Divider()
            Label("출력 장치 · " + output, systemImage: "speaker.wave.2")
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
        }
        .padding(24)
        .frame(minWidth: 540, minHeight: 600)
        .background(Color(red: 0.15, green: 0.15, blue: 0.17))
        .preferredColorScheme(.dark)
        .onAppear {
            NSApp.activate(ignoringOtherApps: true)
            if directory == nil, CommandLine.arguments.count == 2 {
                let url = URL(fileURLWithPath: CommandLine.arguments[1])
                if url.hasDirectoryPath { loadFolder(url) } else { importSong(url) }
            }
        }
        .onReceive(Timer.publish(every: 0.2, on: .main, in: .common).autoconnect()) { _ in
            if monitoring {
                inputDB = mixer.monitor?.inputLevel(channel: inputChannel)
                monitorDB = mixer.monitor?.outputLevel()
            }
        }
        .onDisappear { separator.cancel(); endMonitor(); stop() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            let current = InputDevice.current()
            if current != inputDevice {
                endMonitor()
                inputDevice = current
                message = "입력 장치가 변경되었습니다. 모니터 설정을 확인하세요."
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .AVAudioEngineConfigurationChange, object: mixer.engine).receive(on: RunLoop.main)) { _ in
            // An input graph activation can deliver a queued notification after start succeeds.
            if monitoring, mixer.engine.isRunning, InputDevice.current() == inputDevice,
               mixer.outputName == output { return }
            stop()
            endMonitor()
            output = "재생 시 확인"
            message = "출력 구성이 변경되었습니다. 장치를 확인하고 다시 재생하세요."
        }
    }

    private func startMonitor() {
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

    private func meterText(_ value: Float?) -> String {
        guard let value else { return "확인 중" }
        return value <= -100 ? "신호 없음" : String(Int(value.rounded())) + " dBFS"
    }

    private func updateInput() {
        guard monitoring else { return }
        do { try mixer.monitor?.route(channel: inputChannel, gain: inputGain) }
        catch { endMonitor(); message = error.localizedDescription }
    }

    private func endMonitor() {
        monitorTask?.cancel()
        mixer.disableMonitor()
        monitoring = false
        inputDB = nil
        monitorDB = nil
        if !playing { mixer.stop() }
    }

    private func choose(folder: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = !folder
        panel.canChooseDirectories = folder
        if !folder { panel.allowedContentTypes = [.wav, .mp3] }
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if folder { loadFolder(url) } else { importSong(url) }
    }

    private func importSong(_ url: URL) {
        stop()
        message = ""
        do {
            try separator.start(url) { result in
                switch result {
                case .success(let tracks): loadFolder(tracks, name: url.lastPathComponent)
                case .failure(let error):
                    message = error is CancellationError ? "분리를 취소했습니다." : error.localizedDescription
                }
            }
        } catch { message = error.localizedDescription }
    }

    private func loadFolder(_ url: URL, name: String? = nil) {
        stop()
        do {
            try mixer.load(url)
            directory = url
            title = name ?? url.lastPathComponent
            message = ""
        } catch { message = error.localizedDescription }
    }

    private func stop() {
        generation = UUID()
        mixer.stop()
        playing = false
    }

    private func play() {
        let id = UUID()
        generation = id
        do {
            try mixer.play {
                DispatchQueue.main.async {
                    if generation == id { stop() }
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

private extension Stem {
    var trackColor: Color {
        switch self {
        case .vocals: Color(red: 0.408, green: 0.608, blue: 0.957)
        case .drums: Color(red: 0.439, green: 0.729, blue: 0.557)
        case .bass: Color(red: 0.631, green: 0.490, blue: 0.729)
        case .guitar: .teal
        case .piano: .pink
        case .other: Color(red: 0.906, green: 0.702, blue: 0.400)
        }
    }
}
