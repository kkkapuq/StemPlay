import SwiftUI

func songTime(_ frames: Int64, rate: Double, precise: Bool = false) -> String {
    let tenths = rate > 0 ? Int((Double(frames) * 10 / rate).rounded(.down)) : 0
    let clock = String(format: "%d:%02d", tenths / 600, tenths / 10 % 60)
    return precise ? clock + "." + String(tenths % 10) : clock
}

struct PlaybackControls: View {
    let session: PlayerSession
    @State private var preview: Double?

    private var available: Bool { session.length > 0 && session.opening == nil }
    private var frame: Double { preview ?? Double(session.position) }
    private var action: String { session.playing ? "일시정지" : session.paused ? "재개" : "재생" }
    private var recordAction: String { session.recording ? "녹음 정지" : "녹음 시작" }

    private func time(_ frames: Int64) -> String { songTime(frames, rate: session.sampleRate) }

    var body: some View {
        VStack(spacing: 4) {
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
            .accessibilityValue(time(Int64(frame)))
            .disabled(session.takeBusy)
            ZStack {
                HStack {
                    Text(time(Int64(frame)) + " / " + time(session.length))
                    Spacer()
                    if let range = session.recordingRange {
                        Image(systemName: "arrow.left.and.right").foregroundStyle(.yellow)
                        Text(songTime(range.lowerBound, rate: session.sampleRate, precise: true) + " – " +
                             songTime(range.upperBound, rate: session.sampleRate, precise: true))
                            .accessibilityLabel("녹음 구간 " + time(range.lowerBound) + "부터 " + time(range.upperBound) + "까지")
                    }
                }
                .monospacedDigit()
                HStack(spacing: 12) {
                    Button {
                        if session.recording { session.stopRecording() } else { session.startRecording() }
                    } label: {
                        Image(systemName: session.recording ? "stop.fill" : "circle.fill")
                            .font(.system(size: 18)).foregroundStyle(.red).frame(width: 36, height: 36)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(recordAction).help(recordAction)
                    .disabled(!session.recording && (session.project == nil || session.takeBusy || session.analyzingTempo ||
                              session.monitorPending || session.preparingOutput))
                    Button {
                        if session.playing { session.pause() } else { session.play() }
                    } label: {
                        Image(systemName: session.playing ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 35))
                    }
                    .accessibilityLabel(action).help(action).disabled(session.takeBusy)
                    Button { session.stop() } label: {
                        Image(systemName: "stop.fill").font(.title3).frame(width: 36, height: 36)
                    }
                    .accessibilityLabel("정지").help("정지하고 처음으로").disabled(session.takeBusy)
                }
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
