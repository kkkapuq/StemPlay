import SwiftUI

struct TakeControls: View {
    let session: PlayerSession

    var body: some View {
        Picker("다시 듣기", selection: Binding(get: { session.selectedTake }, set: session.selectTake)) {
            Text("반주만").tag(Int?.none)
            ForEach(session.takes.indices, id: \.self) { index in
                let seconds = Int(Double(session.takes[index].startFrame) / session.sampleRate)
                Text(String(format: "테이크 %d · %d:%02d", index + 1, seconds / 60, seconds % 60))
                    .tag(Optional(index))
            }
        }
        .labelsHidden().frame(width: 170)
        .disabled(session.takeBusy || session.takes.isEmpty || session.opening != nil || session.monitorPending)
    }
}
