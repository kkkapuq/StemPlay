import SwiftUI

struct PlaybackControls: View {
    let session: PlayerSession
    @State private var preview: Double?

    private var available: Bool { session.length > 0 && session.separator.song == nil }
    private var frame: Double { preview ?? Double(session.position) }
    private var action: String { session.playing ? "일시정지" : session.paused ? "재개" : "재생" }

    private func time(_ frames: Double) -> String {
        guard available else { return "0:00" }
        let seconds = Int(frames / session.sampleRate)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    var body: some View {
        VStack(spacing: 8) {
            Slider(value: Binding(get: { available ? frame : 0 }, set: { value in
                if preview != nil { preview = value }
                else { session.seek(to: Int64(value.rounded())) }
            }), in: 0...Double(max(1, session.length)), onEditingChanged: { editing in
                if editing {
                    preview = Double(session.position)
                } else if let target = preview {
                    preview = nil
                    session.seek(to: Int64(target.rounded()))
                }
            })
            .tint(.gray)
            .accessibilityLabel("재생 위치")
            .accessibilityValue(time(frame))
            ZStack {
                HStack {
                    Text(time(frame) + " / " + time(Double(session.length)))
                        .monospacedDigit().foregroundStyle(.secondary)
                    Spacer()
                    Button { session.stop() } label: {
                        Image(systemName: "stop.fill").font(.title3).frame(width: 32, height: 32)
                    }
                    .accessibilityLabel("정지").help("정지하고 처음으로")
                }
                Button {
                    if session.playing { session.pause() } else { session.play() }
                } label: {
                    Image(systemName: session.playing ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 36))
                }
                .accessibilityLabel(action).help(action)
            }
            .buttonStyle(.plain)
        }
        .disabled(!available)
        .onChange(of: session.directory) { preview = nil }
        .onChange(of: available) { preview = nil }
        .onReceive(Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()) { _ in
            session.refreshPosition()
        }
    }
}
