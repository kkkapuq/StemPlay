import SwiftUI

struct TakeControls: View {
    let session: PlayerSession

    var body: some View {
        HStack {
            Button {
                if session.recording { session.stopRecording() }
                else { session.startRecording() }
            } label: {
                Label(session.recording ? "녹음 정지" : "녹음", systemImage: session.recording ? "stop.fill" : "record.circle")
                    .foregroundStyle(.red)
            }
            .disabled(!session.recording && (session.takeBusy || session.monitorPending ||
                       session.preparingOutput || session.opening != nil))
            .help("현재 위치에서 선택한 채널을 녹음합니다. 모니터를 꺼도 녹음됩니다.")
            Spacer()
            Picker("다시 듣기", selection: Binding(get: { session.selectedTake }, set: session.selectTake)) {
                Text("반주만").tag(Int?.none)
                ForEach(session.takes.indices, id: \.self) { index in
                    let seconds = Int(Double(session.takes[index].startFrame) / session.sampleRate)
                    Text(String(format: "테이크 %d · %d:%02d", index + 1, seconds / 60, seconds % 60))
                        .tag(Optional(index))
                }
            }
            .fixedSize()
            .disabled(session.takeBusy || session.takes.isEmpty || session.opening != nil || session.monitorPending)
        }
    }
}
