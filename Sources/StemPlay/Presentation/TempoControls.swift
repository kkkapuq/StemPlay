import SwiftUI

struct TempoControls: View {
    let session: PlayerSession
    @State private var draft = ""
    @FocusState private var editing: Bool
    @State private var preview: Int?
    private var target: Int { session.tempo?.target ?? 90 }
    private var enabled: Bool { session.followsTempo }
    private var bounds: ClosedRange<Int> { session.tempo?.bounds ?? 45...135 }

    var body: some View {
        HStack(spacing: 10) {
            Toggle(isOn: Binding(get: { enabled || session.analyzingTempo },
                                 set: session.setTempoFollowing)) {
                Label("템포 따르기", systemImage: "speedometer").font(.headline)
            }
            .toggleStyle(.switch).fixedSize()
            .help("켜면 설정한 BPM을 따르고, 끄면 원래 속도로 돌아갑니다.")
            .disabled(session.analyzingBeats || (!session.canEdit && !session.analyzingTempo))
            Divider().frame(height: 22)
            if session.analyzingTempo {
                ProgressView().controlSize(.small)
                Text("박자 분석 중…").foregroundStyle(.secondary)
            } else {
                HStack(spacing: 0) {
                    step(-1, icon: "minus")
                    Divider().frame(height: 15)
                    Group {
                        if enabled {
                            HStack(spacing: 3) {
                                TextField("BPM", text: $draft)
                                    .textFieldStyle(.plain)
                                    .multilineTextAlignment(.trailing)
                                    .frame(width: 33)
                                    .focused($editing)
                                    .onSubmit { commit() }
                                    .onExitCommand { draft = String(target); editing = false }
                                    .onChange(of: editing) { _, active in
                                        if !active { commit() }
                                    }
                                    .accessibilityLabel("연습 BPM")
                                Text("BPM")
                            }
                            .font(.body.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.cyan)
                            .help("숫자를 입력하고 Return을 누르세요.")
                        } else {
                            Text("기본 속도").foregroundStyle(.secondary)
                        }
                    }
                    .frame(width: 80)
                    Divider().frame(height: 15)
                    step(1, icon: "plus")
                }
                .frame(height: 29)
                .background(.black.opacity(0.17), in: RoundedRectangle(cornerRadius: 6))
                .overlay { RoundedRectangle(cornerRadius: 6).stroke(.white.opacity(0.2)).allowsHitTesting(false) }
                .disabled(!enabled || !session.canEdit)

                Slider(value: Binding(get: { Double(preview ?? target) }, set: { value in
                    let newValue = Int(value.rounded())
                    if preview != nil {
                        preview = newValue
                        draft = String(newValue)
                    } else {
                        session.setTempoBPM(newValue)
                    }
                }), in: Double(bounds.lowerBound)...Double(bounds.upperBound), onEditingChanged: { adjusting in
                    if adjusting {
                        editing = false
                        preview = target
                    } else if let value = preview {
                        preview = nil
                        session.setTempoBPM(value)
                    }
                })
                .frame(minWidth: 68, idealWidth: 150, maxWidth: 206)
                .tint(enabled ? .blue : .gray)
                .disabled(!enabled || !session.canEdit)
                .accessibilityLabel("연습 템포")
                .accessibilityValue(enabled ? String(preview ?? target) + " BPM" : "기본 속도")
            }
        }
        .onChange(of: session.tempo, initial: true) { _, _ in
            preview = nil
            draft = String(target)
        }
        .onChange(of: session.directory) { editing = false; draft = String(target) }
    }

    private func step(_ amount: Int, icon: String) -> some View {
        Button {
            session.setTempoBPM(target + amount)
        } label: {
            Image(systemName: icon).frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!bounds.contains(target + amount))
        .accessibilityLabel(amount < 0 ? "1 BPM 낮추기" : "1 BPM 높이기")
    }

    private func commit() {
        if let bpm = Int(draft), enabled, preview == nil { session.setTempoBPM(bpm) }
        draft = String(preview ?? target)
        editing = false
    }
}
