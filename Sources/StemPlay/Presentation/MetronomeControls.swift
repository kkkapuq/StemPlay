import SwiftUI

struct ClickControls: View {
    @Bindable var session: PlayerSession
    let compact: Bool

    var body: some View {
        let on = session.clickEnabled
        let pending = session.analyzingBeats
        let volume = session.metronome.volume
        let value = volume.formatted(.percent.precision(.fractionLength(0)))
        HStack(spacing: compact ? 6 : 10) {
            HStack(spacing: 0) {
                Button {
                    session.toggleClick()
                } label: {
                    Label(pending ? "분석 취소" : "메트로놈", systemImage: pending ? "xmark.circle" : "metronome")
                        .fontWeight(.semibold).padding(.horizontal, 8).frame(height: 30).contentShape(Rectangle())
                }
                .accessibilityValue(pending ? "박자 분석 중" : on ? "켜짐" : "꺼짐")
                .help(pending ? "박자 분석 취소" : "메트로놈 켜기 또는 끄기")
                .disabled(!pending && session.grid == nil && !session.canAlign)
                Divider().frame(height: 20)
                Button {
                    session.showClickSettings.toggle()
                    if session.showClickSettings { session.showLoopSettings = false }
                } label: {
                    Image(systemName: session.showClickSettings ? "chevron.up" : "chevron.down")
                        .frame(width: 26, height: 30).contentShape(Rectangle())
                }
                .accessibilityLabel("메트로놈 설정").help("첫 박 강조와 박자 정렬")
            }
            .buttonStyle(.plain)
            .foregroundStyle(on ? Color.mint : Color.primary)
            .background(on ? Color.mint.opacity(0.17) : Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
            Image(systemName: !on || volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .foregroundStyle(on ? Color.mint : .secondary).frame(width: 18).accessibilityHidden(true)
            if !compact { Text("클릭 음량").font(.callout).fixedSize() }
            VolumeSlider(level: volume, set: { session.setClickVolume(($0 * 100).rounded() / 100) },
                         color: on ? .mint : .gray)
                .frame(minWidth: 75, maxWidth: 170)
                .accessibilityLabel("메트로놈 클릭 음량")
                .accessibilityValue(value + (!on ? " · 꺼짐" : volume == 0 ? " · 무음" : ""))
                .onMoveCommand { direction in
                    if direction == .left || direction == .right {
                        session.setClickVolume(((volume * 100).rounded() + (direction == .right ? 1 : -1)) / 100)
                    }
                }
            Text(value).monospacedDigit().fontWeight(.semibold)
                .foregroundStyle(on ? Color.mint : .secondary).frame(width: 41, alignment: .trailing)
        }
        .help("클릭 음량만 조절합니다. 다중 출력에서는 헤드폰과 OBS에 함께 적용됩니다.")
        .disabled(session.project == nil)
    }
}

struct BeatReadout: View {
    let session: PlayerSession
    let frame: Int64

    var body: some View {
        if session.clickEnabled, let grid = session.grid, session.sampleRate > 0 {
            let beat = grid.beat(at: frame, rate: session.sampleRate)
            let pulse = BeatGrid.pulse(beat)
            HStack(spacing: 5) {
                Text(beat < grid.firstBeat ? "도입부" : beat < 0 ? "못갖춘마디" :
                     "\(beat / 4 + 1)마디 \(pulse + 1)박")
                    .font(.headline).monospacedDigit()
                ForEach(0..<4, id: \.self) { i in
                    Circle().fill(beat >= grid.firstBeat && i == pulse ? Color.mint : Color.white.opacity(0.22))
                        .frame(width: i == 0 ? 10 : 7, height: i == 0 ? 10 : 7)
                }
                Text("4/4").font(.caption).foregroundStyle(.secondary)
            }
            .fixedSize()
        }
    }
}

struct BeatSettings: View {
    @Bindable var session: PlayerSession
    @State private var first: Int64?
    @State private var bars = 4

    private var status: String {
        if session.analyzingBeats { return "분석 중…" }
        if session.metronome.adjusted { return "수동 보정" }
        guard let grid = session.grid else { return "정렬 전" }
        return grid.uncertain ? "첫 박 확인" : "자동 정렬"
    }

    var body: some View {
        HStack(spacing: 10) {
            Toggle("첫 박 강조", isOn: Binding(get: { session.metronome.accent }, set: session.setAccent))
                .toggleStyle(.switch).controlSize(.small).fixedSize()
            Divider().frame(height: 20)
            Group {
                if let first {
                    Text("시작 " + songTime(first, rate: session.sampleRate, precise: true)).monospacedDigit()
                    Stepper("\(bars)마디 뒤", value: $bars, in: 1...64).fixedSize()
                    Button("여기까지 적용") {
                        if session.markBars(start: first, end: session.position, bars: bars) { self.first = nil }
                    }
                    .disabled(session.position <= first)
                    Button("취소") { self.first = nil }
                } else {
                    Text(status).foregroundStyle(.mint)
                    Button("여기를 첫 박으로") { session.markDownbeat() }
                        .disabled((session.grid == nil && session.tempo == nil) || session.position == session.length)
                    Button("두 지점") {
                        if session.playing { session.pause() }
                        first = session.position
                    }
                    .disabled(session.position == session.length)
                    .help("첫 박을 지정한 뒤 다른 마디의 첫 박으로 이동하고 두 지점 사이의 마디 수를 선택하세요.")
                    HStack(spacing: 4) {
                        Button("−10") { session.nudgeClick(-10) }.help("클릭을 10 ms 앞당기기")
                            .disabled(session.metronome.milliseconds <= -2000)
                        Text("\(session.metronome.milliseconds) ms").monospacedDigit().frame(width: 63)
                        Button("+10") { session.nudgeClick(10) }.help("클릭을 10 ms 늦추기")
                            .disabled(session.metronome.milliseconds >= 2000)
                    }
                    .disabled(session.grid == nil)
                    Button(session.metronome.automatic == nil ? "초기화" : "자동 복원") { session.restoreBeatGrid() }
                        .disabled(!session.metronome.adjusted)
                }
            }
            .disabled(!session.canAlign)
            Spacer(minLength: 0)
            Button(session.zoomToBars ? "전체 보기" : "8마디 확대") { session.zoomToBars.toggle() }
                .disabled(!session.clickEnabled || session.grid == nil)
        }
        .controlSize(.small).font(.callout)
        .padding(.horizontal, 10).frame(height: 43)
        .background(Color.mint.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(.mint.opacity(0.23)).allowsHitTesting(false) }
        .disabled(session.project == nil)
    }
}
