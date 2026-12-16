import SwiftUI
import UniformTypeIdentifiers

@main
struct StemPlayApp: App {
    init() { NSApplication.shared.setActivationPolicy(.regular) }
    var body: some Scene {
        Window("StemPlay", id: "player") { PlayerView() }
            .defaultSize(width: 720, height: 670)
            .windowResizability(.contentMinSize)
    }
}

private struct PlayerView: View {
    private let packageType = UTType(exportedAs: "local.stemplay.project", conformingTo: .package)
    @State private var session = PlayerSession()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "music.note")
                    .font(.title2).frame(width: 48, height: 48)
                    .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.opening?.lastPathComponent ?? session.title)
                        .font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(session.opening != nil ? (session.cancelling ? "취소 중…" : session.phase) : session.directory == nil ? "원곡을 열어 연습을 시작하세요" :
                            (session.playing ? "6 stems · 재생 중" : session.paused ? "6 stems · 일시정지" : "6 stems · 재생 준비"))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if session.opening != nil {
                    ProgressView().controlSize(.small)
                    Button("취소") { session.cancelImport() }.disabled(session.cancelling)
                } else {
                    Menu {
                        Button("원곡 열기…") { choose(project: false) }
                        Button("프로젝트 열기…") { choose(project: true) }
                        Button("연습 프로젝트로 저장…") { savePackage() }
                            .disabled(session.project == nil)
                            .keyboardShortcut("s", modifiers: [.command, .shift])
                    } label: {
                        Label("원곡 열기…", systemImage: "folder")
                    } primaryAction: { choose(project: false) }
                    .disabled(session.takeBusy)
                }
            }
            PlaybackControls(session: session).disabled(session.takeBusy)
            Divider()
            Text("Stem Mixer").font(.title2.weight(.bold))
            VStack(spacing: 8) {
                ForEach(Stem.allCases, id: \.self) { stem in
                    HStack(spacing: 10) {
                        Circle().fill(stem.trackColor).frame(width: 10, height: 10)
                        Text(stem.rawValue.capitalized).frame(width: 52, alignment: .leading)
                        Slider(value: Binding(get: { session.mix.volume(for: stem) }, set: { value in
                            session.setVolume(value, for: stem)
                        }), in: 0...1)
                        .tint(.gray)
                        .accessibilityLabel(stem.rawValue + " 볼륨")
                        Text(session.mix.volume(for: stem).formatted(.percent.precision(.fractionLength(0))))
                            .monospacedDigit().frame(width: 48, alignment: .trailing)
                        Toggle("M", isOn: Binding(get: { session.mix.muted.contains(stem) }, set: { enabled in
                            session.setMuted(enabled, for: stem)
                        }))
                        .toggleStyle(.button).tint(stem.trackColor)
                        .accessibilityLabel(stem.rawValue + " 음소거")
                        .help(stem.rawValue.capitalized + " 음소거")
                        .frame(width: 40)
                        Toggle("S", isOn: Binding(get: { session.mix.soloed.contains(stem) }, set: { enabled in
                            session.setSolo(enabled, for: stem)
                        }))
                        .toggleStyle(.button).tint(stem.trackColor)
                        .accessibilityLabel(stem.rawValue + " 솔로")
                        .help(stem.rawValue.capitalized + " 솔로 · 여러 트랙 선택 가능, 음소거 우선")
                        .frame(width: 40)
                    }.frame(minHeight: 28)
                }
            }
            .disabled(session.opening != nil || session.takeBusy)
            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("악기 입력").font(.headline)
                    devicePicker(input: true)
                }
                Spacer()
                Picker("채널", selection: $session.inputChannel) {
                    if let device = session.inputDevice {
                        ForEach(1...device.inputs, id: \.self) { index in
                            Text("Input " + String(index)).tag(index)
                        }
                    } else { Text("없음").tag(1) }
                }.fixedSize().disabled(session.inputDevice == nil).onChange(of: session.inputChannel) { session.updateInput() }
                Button(session.monitoring ? "● Monitor ON" : "Monitor OFF") {
                    if session.monitoring { session.endMonitor() } else { session.startMonitor() }
                }.disabled(session.preparingOutput || session.monitorPending || session.inputDevice == nil || session.outputDevice == nil)
            }
            .disabled(session.takeBusy)
            if session.project != nil {
                TakeControls(session: session)
            }
            if session.monitoring {
                InstrumentMeters(session: session)
            }
            HStack {
                Text("입력 Gain")
                Slider(value: $session.inputGain, in: 0...1).onChange(of: session.inputGain) { session.updateInput() }
                Text(session.inputGain.formatted(.percent.precision(.fractionLength(0)))).monospacedDigit()
            }
            Spacer(minLength: 0)
            Divider()
            HStack {
                Label("출력 장치", systemImage: "speaker.wave.2")
                devicePicker(input: false).disabled(session.takeBusy)
            }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
            if !session.message.isEmpty { Text(session.message).foregroundStyle(.secondary) }
        }
        .padding(24)
        .frame(minWidth: 540, minHeight: 600)
        .background(Color(red: 0.15, green: 0.15, blue: 0.17))
        .preferredColorScheme(.dark)
        .onAppear {
            NSApp.activate(ignoringOtherApps: true)
            if session.directory == nil, CommandLine.arguments.count == 2 {
                let url = URL(fileURLWithPath: CommandLine.arguments[1])
                if url.pathExtension.lowercased() == "stemplay" || url.lastPathComponent == "project.json" { session.openProject(url) }
                else if url.hasDirectoryPath { session.loadFolder(url) }
                else { session.importSong(url) }
            }
        }
        .onOpenURL { url in
            if url.pathExtension.lowercased() == "stemplay" || url.lastPathComponent == "project.json" {
                session.openProject(url)
            } else { session.importSong(url) }
        }
        .onDisappear { session.shutdown() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in session.shutdown() }
        .onReceive(Timer.publish(every: 1, on: .main, in: .common).autoconnect()) { _ in
            session.refreshDevice()
        }
        .onReceive(session.configurationChanges.receive(on: RunLoop.main)) { _ in
            session.configurationChanged()
        }
    }

    private func devicePicker(input: Bool) -> some View {
        let uid = input ? session.inputUID : session.outputUID
        let selected = input ? session.inputDevice : session.outputDevice
        return Picker(input ? "입력 장치" : "출력 장치", selection: Binding(
            get: { uid }, set: { session.selectDevice($0, input: input) }
        )) {
            Text(uid == nil ? "시스템 기본 · " + (selected?.name ?? "없음") : "시스템 기본")
                .tag(String?.none)
            if let uid, selected == nil { Text("연결 해제됨").tag(Optional(uid)) }
            ForEach(session.devices.filter { (input ? $0.inputs : $0.outputs) > 0 }) { device in
                Text(device.name).tag(Optional(device.uid))
            }
        }
        .labelsHidden().lineLimit(1)
    }

    private func savePackage() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [packageType]
        let name = (session.title as NSString).lastPathComponent as NSString
        panel.nameFieldStringValue = name.deletingPathExtension + ".stemplay"
        panel.message = "새 이름으로 저장합니다. 기존 프로젝트는 유지됩니다."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        session.savePackage(to: url)
    }

    private func choose(project: Bool) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = project
        panel.allowedContentTypes = project ? [.json, packageType, .folder] : [.wav, .mp3, .mpeg4Audio, .mpeg4Movie]
        if project { panel.directoryURL = session.store.root }

        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if project { session.openProject(url) } else { session.importSong(url) }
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
