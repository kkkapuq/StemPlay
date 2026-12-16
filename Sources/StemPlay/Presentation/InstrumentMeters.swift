import SwiftUI

struct InstrumentMeters: View {
    let session: PlayerSession

    var body: some View {
        VStack(spacing: 5) {
            meter("입력", SignalLevel(session.inputDB))
            meter("모니터 출력", SignalLevel(session.monitorDB))
        }
        .onReceive(Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()) { _ in
            session.refreshLevels()
        }
    }

    private func meter(_ title: String, _ level: SignalLevel) -> some View {
        let value = level.decibels.map {
            level.segments == 0 ? "−60 dBFS 이하" : String(format: "%.0f dBFS", $0)
        } ?? "측정 대기"
        return HStack(spacing: 8) {
            Text(title).font(.caption).foregroundStyle(.secondary).frame(width: 62, alignment: .trailing)
            Canvas { context, size in
                let step = size.width / CGFloat(SignalLevel.count)
                for index in 0..<SignalLevel.count {
                    let rect = CGRect(x: CGFloat(index) * step, y: 0,
                                      width: max(1, step * 0.65), height: size.height)
                    let color = Color(hue: 0.33 - Double(index) * 0.006, saturation: 0.62, brightness: 0.91)
                    context.fill(Path(rect), with: .color(index < level.segments ? color : .white.opacity(0.2)))
                }
            }
            .frame(height: 10)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .help(title + " · " + value)
    }
}
