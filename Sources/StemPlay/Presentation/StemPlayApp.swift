import SwiftUI
import UniformTypeIdentifiers

#if !STEMPLAY_UI_TEST
@main
#endif
struct StemPlayApp: App {
    @State private var session = PlayerSession()

    init() { NSApplication.shared.setActivationPolicy(.regular) }
    var body: some Scene {
        Window("StemPlay", id: "player") { PlayerView(session: session) }
            .defaultSize(width: 1080, height: 760)
            .windowResizability(.contentMinSize)
            .commands {
                CommandGroup(replacing: .undoRedo) {
                    Button("테이크 편집 실행 취소") { session.undoTakeEdit() }
                        .keyboardShortcut("z", modifiers: .command)
                        .disabled(!session.canUndoEdit)
                }
            }
    }
}

private struct PlayerView: View {
    private let packageType = UTType(exportedAs: "local.stemplay.project", conformingTo: .package)
    @Bindable var session: PlayerSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image(systemName: "music.note")
                    .font(.title2).frame(width: 48, height: 48)
                    .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.opening?.lastPathComponent ?? session.title)
                        .font(.title3.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    if session.opening == nil && session.problem == nil && !session.message.isEmpty {
                        Text(session.message).font(.subheadline).foregroundStyle(.secondary)
                            .lineLimit(2).help(session.message)
                    } else {
                        Text(session.opening != nil ? (session.cancelling ? "취소 중…" : session.phase) : session.directory == nil ? "원곡을 열어 연습을 시작하세요" :
                                (session.recording ? "6 stems · 녹음 중" : session.playing ? "6 stems · 재생 중" :
                                    session.paused ? "6 stems · 일시정지" : "6 stems · 재생 준비"))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }
                .frame(minWidth: 140, maxWidth: 330, alignment: .leading)
                .layoutPriority(1)
                Spacer(minLength: 0)
                if session.opening == nil {
                    TempoControls(session: session).layoutPriority(2)
                    Spacer(minLength: 0)
                }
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
                    .fixedSize()
                    .disabled(session.takeBusy)
                }
            }
            TrackTimeline(session: session)
            PlaybackControls(session: session)
            Divider()
            HStack(spacing: 12) {
                Label("악기 입력", systemImage: "guitars").font(.headline)
                devicePicker(input: true)
                Picker("채널", selection: $session.inputChannel) {
                    if let device = session.inputDevice {
                        ForEach(1...device.inputs, id: \.self) { index in
                            Text("Input " + String(index)).tag(index)
                        }
                    } else { Text("없음").tag(1) }
                }
                .labelsHidden().frame(width: 105).disabled(session.inputDevice == nil)
                .onChange(of: session.inputChannel) { session.updateInput() }
                Spacer(minLength: 0)
                Button {
                    if session.monitoring { session.endMonitor() } else { session.startMonitor() }
                } label: {
                    Label(session.monitoring ? "Monitor ON" : "Monitor OFF", systemImage: "headphones")
                        .frame(width: 114)
                }
                .tint(session.monitoring ? .blue : .gray)
                .disabled(session.preparingOutput || session.monitorPending || session.inputDevice == nil || session.outputDevice == nil)
            }
            .disabled(session.takeBusy)
            HStack(spacing: 12) {
                Text("Gain")
                Slider(value: $session.inputGain, in: 0...1)
                    .accessibilityLabel("입력 Gain")
                    .onChange(of: session.inputGain) { session.updateInput() }
                Text(session.inputGain.formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit().frame(width: 44, alignment: .trailing)
                Divider().frame(height: 18)
                Text("악기 출력").fixedSize()
                VolumeSlider(level: session.mix.monitorVolume, set: session.setMonitorVolume,
                             maximum: MixerState.monitorVolumeRange.upperBound)
                    .accessibilityLabel("악기 모니터 출력 볼륨")
                    .help("가운데는 100%, 최대 200%입니다. 다중 출력에서는 방송 음량도 함께 바뀝니다. 녹음 원본은 유지됩니다.")
                    .disabled(session.opening != nil)
                Text(session.mix.monitorVolume.formatted(.percent.precision(.fractionLength(0))))
                    .foregroundStyle(session.mix.monitorVolume > 1 ? Color.orange : Color.primary)
                    .monospacedDigit().frame(width: 44, alignment: .trailing)
                InstrumentMeters(session: session).frame(minWidth: 200, maxWidth: 290)
            }
            Divider()
            HStack(spacing: 12) {
                Label("출력 장치", systemImage: "speaker.wave.2")
                devicePicker(input: false).disabled(session.takeBusy).frame(maxWidth: 235, alignment: .leading)
                if let info = session.routeInfo {
                    Text(info).font(.subheadline).foregroundStyle(.secondary).monospacedDigit().fixedSize()
                }
                Divider().frame(height: 18)
                MasterVolumeControl(session: session)
            }
            .frame(height: 34)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .frame(minWidth: 820, minHeight: 660)
        .background(Color(red: 0.15, green: 0.15, blue: 0.17))
        .preferredColorScheme(.dark)
        .sheet(isPresented: Binding(
            get: { session.problem != nil },
            set: { if !$0 { session.acknowledgeProblem() } }
        )) {
            if let problem = session.problem {
                ProblemDialog(problem: problem, acknowledge: session.acknowledgeProblem)
                    .id(problem)
                    .interactiveDismissDisabled()
            }
        }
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

private struct ProblemDialog: View {
    let problem: PlayerSession.Problem
    let acknowledge: () -> Void

    private var details: some View {
        Text(verbatim: problem.detail)
            .lineLimit(nil)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title2).foregroundStyle(.yellow).accessibilityHidden(true)
                Text(problem.title).font(.title3.bold()).accessibilityAddTraits(.isHeader)
            }
            ViewThatFits(in: .vertical) {
                details
                ScrollView { details.padding(.trailing, 12) }.frame(height: 220)
            }
            .frame(maxHeight: 220)
            HStack {
                Button("내용 복사") {
                    let clipboard = NSPasteboard.general
                    clipboard.clearContents()
                    clipboard.setString(problem.title + "\n" + problem.detail, forType: .string)
                }
                Spacer()
                Button("확인", action: acknowledge).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 440)
        .background(Color(red: 0.17, green: 0.17, blue: 0.19))
        .fixedSize(horizontal: false, vertical: true)
        .onExitCommand(perform: acknowledge)
    }
}

struct VolumeSlider: View {
    let level: Float
    let set: (Float) -> Void
    var maximum: Float = 1
    var color: Color = .blue
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        // Keep the native slider for dragging, keyboard and VoiceOver.
        Slider(value: Binding(get: { level }, set: set), in: 0...maximum)
            .overlay {
                GeometryReader { geometry in
                    let width = geometry.size.width
                    let travel = max(0, width - 20) / CGFloat(maximum)
                    let center = 10 + travel * CGFloat(level)
                    let unity = 10 + travel
                    ZStack(alignment: .leading) {
                        ZStack(alignment: .leading) {
                            Color.white.opacity(0.14)
                            color.frame(width: center)
                            if maximum > 1 {
                                Color.orange.opacity(0.22).frame(width: max(0, width - unity)).offset(x: unity)
                                Color.orange.frame(width: max(0, center - unity)).offset(x: unity)
                            }
                        }
                        .frame(height: 6).clipShape(Capsule())
                        if maximum > 1 {
                            Capsule().fill(.white.opacity(0.85)).frame(width: 2, height: 12).offset(x: unity - 1)
                        }
                        Circle().fill(.white).frame(width: 18, height: 18)
                            .shadow(color: (level > 1 ? Color.orange : color).opacity(0.55), radius: 3)
                            .offset(x: center - 9)
                    }
                    .frame(maxHeight: .infinity)
                    .opacity(enabled ? 1 : 0.45)
                    .background(Color(red: 0.15, green: 0.15, blue: 0.17))
                }
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            .accessibilityValue(level.formatted(.percent.precision(.fractionLength(0))))
    }
}

private struct MasterVolumeControl: View {
    @Bindable var session: PlayerSession

    var body: some View {
        let level = session.mix.masterVolume
        let percent = level.formatted(.percent.precision(.fractionLength(0)))
        HStack(spacing: 12) {
            Image(systemName: level == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .frame(width: 20).accessibilityHidden(true)
            Text("반주 Master").fixedSize()
            VolumeSlider(level: level, set: session.setMasterVolume)
                .frame(minWidth: 130)
                .accessibilityLabel("반주 마스터 볼륨")
                .help("반주 6스템의 음량만 조절합니다. 악기 출력과 테이크 재생 볼륨은 유지됩니다.")
            Text(percent).monospacedDigit().frame(width: 46, alignment: .trailing)
        }
        .font(.headline)
        .disabled(session.opening != nil)
    }
}

extension Stem {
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
