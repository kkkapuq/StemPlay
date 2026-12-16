import SwiftUI

struct TrackTimeline: View {
    let session: PlayerSession
    @State private var expanded = true
    @State private var waveforms: SongWaveforms?
    @State private var takePeaks: [Float] = []
    @State private var songError = false
    @State private var takeError = false
    private let ruler: CGFloat = 32
    private let violet = Color(red: 0.68, green: 0.45, blue: 1)

    private var take: RecordedTake? {
        guard let index = session.selectedTake, session.takes.indices.contains(index) else { return nil }
        return session.takes[index]
    }

    private var takeURL: URL? {
        guard let take else { return nil }
        return session.project?.folder.appendingPathComponent(take.path)
    }

    var body: some View {
        GeometryReader { geometry in
            let height = geometry.size.height - ruler
            let row = height / 8.5
            let mainRow = expanded ? row * 1.25 : height / 2
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    status.frame(height: ruler)
                    header("내 연주", session.selectedTake.map { "테이크 " + String($0 + 1) } ?? "반주만",
                           "guitars", violet, takeIndex: session.selectedTake).frame(height: mainRow)
                    Button { expanded.toggle() } label: {
                        header("반주", session.project?.manifest.name ?? session.title, "waveform", .blue)
                            .overlay(alignment: .trailing) {
                                Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                    .fontWeight(.semibold).padding(.trailing, 12)
                            }
                    }
                    .buttonStyle(.plain).frame(height: mainRow)
                    .help(expanded ? "반주 접기" : "반주 펼치기")
                    .accessibilityLabel(expanded ? "반주 접기" : "반주 펼치기")
                    .accessibilityValue(expanded ? "펼침" : "접힘")
                    if expanded {
                        ForEach(Stem.allCases, id: \.self) { stem in
                            StemControls(session: session, stem: stem)
                                .frame(height: row)
                                .overlay(alignment: .top) { Divider() }
                                .disabled(session.opening != nil)
                        }
                    }
                }
                .frame(width: min(346, max(270, geometry.size.width * 0.30)))
                VStack(spacing: 0) {
                    Color.clear.frame(height: ruler)
                    GeometryReader { lane in
                        if let take, session.length > 0 {
                            let scale = lane.size.width / CGFloat(session.length)
                            PeakLane(peaks: takePeaks, color: violet, primary: true)
                                .frame(width: CGFloat(take.frames) * session.sampleRate / take.rate * scale)
                                .offset(x: CGFloat(take.startFrame) * scale)
                        }
                    }
                    .frame(height: mainRow)
                    PeakLane(peaks: waveforms?.backing ?? [], color: .blue, primary: true)
                        .frame(height: mainRow)
                    if expanded {
                        ForEach(Stem.allCases, id: \.self) { stem in
                            PeakLane(peaks: waveforms?.tracks[stem] ?? [], color: stem.trackColor)
                                .frame(height: row)
                        }
                    }
                }
                .background(.black.opacity(0.24))
                .overlay { TimelineCursor(session: session, ruler: ruler) }
            }
        }
        .frame(minHeight: 355)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.13)) }
        .task(id: session.directory, priority: .utility) {
            waveforms = nil
            songError = false
            guard let directory = session.directory else { return }
            do {
                let result = try await WaveformReader.song(directory)
                try Task.checkCancellation()
                waveforms = result
            } catch { if !Task.isCancelled { songError = true } }
        }
        .task(id: takeURL, priority: .utility) {
            takePeaks = []
            takeError = false
            guard let url = takeURL else { return }
            do {
                let result = try await WaveformReader.take(url)
                try Task.checkCancellation()
                takePeaks = result
            } catch { if !Task.isCancelled { takeError = true } }
        }
    }

    private var status: some View {
        Group {
            if songError || takeError {
                Text(songError ? "반주 파형을 읽을 수 없습니다" : "연주 파형을 읽을 수 없습니다")
            } else if waveforms == nil && session.directory != nil {
                Text("파형 읽는 중…")
            } else {
                Text("클릭으로 이동 · 드래그로 녹음 구간 선택")
            }
        }
        .font(.caption).foregroundStyle(.secondary)
    }

    private func header(_ title: String, _ subtitle: String, _ icon: String, _ color: Color,
                        takeIndex: Int? = nil) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title2).foregroundStyle(color)
                .frame(width: 36, height: 36)
                .background(.black.opacity(0.26), in: RoundedRectangle(cornerRadius: 7))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            if let takeIndex {
                VolumeSlider(level: session.takeVolume, set: session.setTakeVolume, color: violet, inTrack: true)
                    .accessibilityLabel("테이크 \(takeIndex + 1) 재생 볼륨")
                    .help("선택한 테이크의 재생 음량만 조절합니다.")
                    .disabled(session.takeBusy || session.opening != nil)
                Text(session.takeVolume.formatted(.percent.precision(.fractionLength(0))))
                    .monospacedDigit().frame(width: 44, alignment: .trailing)
            } else {
                Spacer(minLength: 20)
            }
        }
        .padding(.horizontal, 10).frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.white.opacity(0.065))
        .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.12)).frame(height: 1) }
        .contentShape(Rectangle())
    }
}

private struct StemControls: View {
    let session: PlayerSession
    let stem: Stem

    var body: some View {
        HStack(spacing: 7) {
            Circle().fill(stem.trackColor).frame(width: 11, height: 11)
            VStack(alignment: .leading, spacing: 0) {
                Text(stem.rawValue.capitalized).font(.subheadline.weight(.semibold))
                Slider(value: Binding(get: { session.mix.linkedVolume(for: stem) },
                                      set: { session.setLinkedVolume($0, for: stem) }), in: 0...1)
                    .controlSize(.small).tint(.gray)
                    .accessibilityLabel(stem.rawValue + " 볼륨")
                    .disabled(session.mix.masterVolume == 0)
                    .help("Master에 연동된 볼륨 · 최대 " + session.mix.masterVolume.formatted(.percent.precision(.fractionLength(0))))
            }
            Text(session.mix.linkedVolume(for: stem).formatted(.percent.precision(.fractionLength(0))))
                .monospacedDigit().frame(width: 44, alignment: .trailing)
            toggle("M", "음소거", session.mix.muted.contains(stem)) { session.setMuted($0, for: stem) }
            toggle("S", "솔로", session.mix.soloed.contains(stem)) { session.setSolo($0, for: stem) }
        }
        .padding(.horizontal, 12)
    }

    private func toggle(_ name: String, _ label: String, _ active: Bool, set: @escaping (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { active }, set: set)) {
            Text(name).frame(width: 29, height: 21)
                .background(active ? stem.trackColor : Color.black.opacity(0.16), in: Capsule())
                .overlay { Capsule().stroke(.white.opacity(0.35)) }
        }
        .toggleStyle(.button).buttonStyle(.plain)
        .accessibilityLabel(stem.rawValue + " " + label)
        .help(stem.rawValue.capitalized + " " + label)
    }
}

private struct PeakLane: View {
    let peaks: [Float]
    let color: Color
    var primary = false

    var body: some View {
        Canvas { context, size in
            guard !peaks.isEmpty, size.width > 0 else { return }
            let columns = max(1, Int(size.width * 1.5))
            let step = size.width / CGFloat(columns)
            let maximum = max(peaks.max() ?? 0, 0.001)
            let center = size.height / 2
            var path = Path()
            for column in 0..<columns {
                let lower = column * peaks.count / columns
                let upper = max(lower + 1, (column + 1) * peaks.count / columns)
                let peak = peaks[lower..<upper].max() ?? 0
                let amplitude = center * 0.92 * CGFloat(peak / maximum)
                let x = (CGFloat(column) + 0.5) * step
                path.move(to: CGPoint(x: x, y: center - amplitude))
                path.addLine(to: CGPoint(x: x, y: center + amplitude))
            }
            context.stroke(path, with: .color(color), lineWidth: step + 0.15)
            context.stroke(path, with: .color(.white.opacity(primary ? 0.55 : 0.18)), lineWidth: step)
        }
        .background(color.opacity(primary ? 0.50 : 0.13).gradient, in: RoundedRectangle(cornerRadius: 5))
        .padding(.vertical, 1)
    }
}

private struct TimelineCursor: View {
    let session: PlayerSession
    let ruler: CGFloat
    @GestureState private var drag: Range<Int64>?

    private func selection(_ gesture: DragGesture.Value, width: CGFloat) -> Range<Int64> {
        func frame(_ x: CGFloat) -> Int64 {
            Int64((min(1, max(0, x / width)) * CGFloat(session.length)).rounded())
        }
        let a = frame(gesture.startLocation.x)
        let b = abs(gesture.translation.width) < 3 ? a : frame(gesture.location.x)
        return min(a, b)..<max(a, b)
    }

    var body: some View {
        GeometryReader { geometry in
            let range = drag ?? session.recordingRange
            let position = drag?.lowerBound ?? session.position
            let length = session.length
            let rate = session.sampleRate
            Canvas { context, size in
                guard rate > 0, length > 0 else { return }
                let scale = size.width / CGFloat(length)
                let seconds = Double(length) / rate
                let target = seconds * 76 / size.width
                let major = [1.0, 2, 5, 10, 15, 30, 60, 120, 300, 600].first { $0 >= target } ?? ceil(target / 60) * 60
                let step = major / 5
                for i in 0...Int(seconds / step) {
                    let time = Double(i) * step
                    let x = size.width * time / seconds
                    let top = ruler - (i % 5 == 0 ? 12 : 6)
                    context.fill(Path(CGRect(x: x, y: top, width: 1, height: ruler - top)), with: .color(.secondary))
                    if i % 5 == 0 {
                        context.fill(Path(CGRect(x: x, y: ruler, width: 1, height: size.height - ruler)),
                                     with: .color(.white.opacity(0.08)))
                        let text = Text(songTime(Int64((time * rate).rounded()), rate: rate)).font(.caption.monospacedDigit())
                        context.draw(text, at: CGPoint(x: min(size.width - 19, max(19, x)), y: 10))
                    }
                }
                if let range, !range.isEmpty {
                    let rect = CGRect(x: CGFloat(range.lowerBound) * scale, y: ruler - 12,
                                      width: CGFloat(range.count) * scale, height: size.height - ruler + 12)
                    context.fill(Path(rect), with: .color(.orange.opacity(0.16)))
                    context.stroke(Path(rect), with: .color(.yellow.opacity(0.85)), lineWidth: 1)
                }
                let x = CGFloat(position) * scale
                context.fill(Path(CGRect(x: x - 0.8, y: ruler - 10, width: 1.6, height: size.height)), with: .color(.white))
                var arrow = Path()
                arrow.move(to: CGPoint(x: x - 6, y: ruler - 12))
                arrow.addLine(to: CGPoint(x: x + 6, y: ruler - 12))
                arrow.addLine(to: CGPoint(x: x, y: ruler - 3))
                context.fill(arrow, with: .color(.white))
                if let drag {
                    let label = songTime(drag.lowerBound, rate: rate, precise: true) +
                        (drag.isEmpty ? "" : " – " + songTime(drag.upperBound, rate: rate, precise: true))
                    let box = CGRect(x: min(size.width - 154, max(2, x - 76)), y: ruler + 5, width: 152, height: 23)
                    context.fill(Path(roundedRect: box, cornerRadius: 5), with: .color(.black.opacity(0.85)))
                    context.draw(Text(label).font(.caption.monospacedDigit()), at: CGPoint(x: box.midX, y: box.midY))
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($drag) { value, state, _ in state = selection(value, width: geometry.size.width) }
                .onEnded { value in
                    let result = selection(value, width: geometry.size.width)
                    session.seek(to: result.lowerBound, selectingTo: result.upperBound)
                })
            .allowsHitTesting(length > 0 && !session.takeBusy && session.opening == nil)
        }
    }
}
