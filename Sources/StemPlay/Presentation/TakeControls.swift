import SwiftUI

let takeColor = Color(red: 0.69, green: 0.46, blue: 1)

struct TakeControls: View {
    let session: PlayerSession
    let index: Int
    let take: RecordedTake
    let hovering: Bool
    let remove: () -> Void

    private var name: String { "테이크 " + String(index + 1) }
    private var chosen: Bool { !session.simultaneous && session.selectedTake == index }

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: chosen ? "headphones" : "guitars")
                .font(.title3).foregroundStyle(takeColor).frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    if session.simultaneous {
                        Text(name).font(.headline)
                    } else {
                        Button(name) { session.selectTake(index) }
                            .buttonStyle(.plain).font(.headline)
                            .foregroundStyle(chosen ? takeColor : .primary)
                            .disabled(!session.canEdit)
                            .help("이 테이크 듣기")
                    }
                    Spacer()
                    Button(role: .destructive, action: remove) {
                        Image(systemName: "trash").frame(width: 22, height: 20)
                    }
                    .buttonStyle(.plain).help("테이크 삭제")
                    .accessibilityLabel(name + " 삭제")
                    .opacity(hovering ? 1 : 0)
                    .allowsHitTesting(hovering)
                    .disabled(!session.canEdit)
                }
                Slider(value: Binding(get: { take.volume },
                                      set: { session.setTakeVolume($0, at: index) }), in: 0...1)
                    .controlSize(.small).tint(.gray).accessibilityLabel(name + " 볼륨")
            }
            Text(take.volume.formatted(.percent.precision(.fractionLength(0))))
                .monospacedDigit().frame(width: 40, alignment: .trailing)
            toggle("M", "음소거", take.mute == true) { session.setTakeMuted($0, at: index) }
            toggle("S", "솔로", take.solo == true) { session.setTakeSolo($0, at: index) }
        }
        .padding(.horizontal, 10)
        .disabled(session.takeBusy || session.opening != nil)
    }

    private func toggle(_ symbol: String, _ label: String, _ active: Bool,
                        set: @escaping (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { session.simultaneous && active }, set: set)) {
            Text(symbol).frame(width: 29, height: 21)
                .background(session.simultaneous && active ? takeColor.opacity(0.8) : .black.opacity(0.16), in: Capsule())
                .overlay { Capsule().stroke(.white.opacity(0.35)) }
        }
        .toggleStyle(.button).buttonStyle(.plain)
        .disabled(!session.simultaneous)
        .accessibilityLabel(name + " " + label)
        .help(session.simultaneous ? name + " " + label : "동시 모드에서 사용")
    }
}
