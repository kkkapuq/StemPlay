import SwiftUI

struct TrackTimeline: View {
    let session: PlayerSession
    @State private var expanded = true
    @State private var toggledBacking = false
    @State private var showTakes = true
    @State private var waveforms: SongWaveforms?
    @State private var songError = false
    @State private var hover: Int?
    @State private var preview: Range<Int64>?
    @State private var moving: (index: Int, start: Int64)?
    @State private var cancelled = false
    @State private var titleHover: Int?
    @FocusState private var focus: Int?
    private let ruler: CGFloat = 38
    @State private var loopPreview: Range<Int64>?
    @State private var page: Int64 = 0

    // SwiftUI can update an old ForEach child after the session switches songs.
    // Keep its index, take and file URL together, including the original index
    // of each visible take when deleted rows are hidden.
    private struct TakeRow: Identifiable {
        let index: Int
        let take: RecordedTake
        let id: URL
    }

    private var takeRows: [TakeRow] {
        guard let project = session.project else { return [] }
        return project.practice.takes.enumerated().compactMap { index, take in
            guard !take.isRemoved else { return nil }
            return TakeRow(index: index, take: take, id: project.folder.appendingPathComponent(take.path))
        }
    }

    private var visibleFrames: Range<Int64> {
        guard session.zoomToBars, session.clickEnabled, let grid = session.grid else { return 0..<session.length }
        let span = min(session.length, max(1, Int64((grid.period(session.sampleRate) * 32).rounded())))
        let start = max(0, min(page, session.length - span))
        return start..<(start + span)
    }

    private func followPosition() {
        guard session.zoomToBars, let grid = session.grid else { page = 0; return }
        let beat = grid.beat(at: session.position, rate: session.sampleRate)
        let anchor = grid.frame(max(0, beat / 32 * 32), rate: session.sampleRate)
        page = max(0, Int64(anchor.rounded()))
        if !visibleFrames.contains(session.position) {
            page = max(0, session.position - Int64(visibleFrames.count / 2))
        }
    }

    private func visiblePart(start: Int64, length: Int64) -> Range<Double> {
        guard length > 0 else { return 0..<0 }
        let left = min(1, max(0, Double(visibleFrames.lowerBound - start) / Double(length)))
        let right = min(1, max(0, Double(visibleFrames.upperBound - start) / Double(length)))
        return left..<right
    }

    var body: some View {
        GeometryReader { geometry in
            let left = min(350, max(282, geometry.size.width * 0.31))
            let width = max(1, geometry.size.width - left)
            let portion = visiblePart(start: 0, length: session.length)
            let rows = takeRows
            let count = showTakes ? max(1, rows.count) : 1
            let strip: CGFloat = session.loopRange != nil || session.recordingRange != nil || session.showLoopSettings ? 31 : 0
            let height = geometry.size.height - ruler - strip
            let row = max(46, height / (CGFloat(count + 1) * 1.4 + (expanded ? 6 : 0)))
            let lane = max(70, row * 1.4)
            VStack(spacing: 0) {
                if strip > 0 {
                    LoopStrip(session: session, frames: visibleFrames, left: left, preview: $loopPreview)
                }
                HStack(spacing: 0) {
                    toolbar.frame(width: left)
                    TimeRuler(session: session, frames: visibleFrames, preview: $preview)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(height: ruler)
                ScrollView(.vertical) {
                    VStack(spacing: 0) {
                        if showTakes && !rows.isEmpty {
                            ForEach(rows) { row in
                                takeRow(row, left: left, width: width)
                                    .frame(height: lane)
                                    .overlay(alignment: .top) { Divider() }
                            }
                        } else {
                            summary(rows: rows, left: left, width: width).frame(height: lane)
                        }
                        HStack(spacing: 0) {
                            Button { expanded.toggle(); toggledBacking = true } label: {
                                HStack {
                                    Image(systemName: "waveform").foregroundStyle(.blue).font(.title2)
                                    VStack(alignment: .leading) {
                                        Text("반주").font(.headline)
                                        Text(session.project?.manifest.name ?? session.title)
                                            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    }
                                    Spacer()
                                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                                }
                                .padding(.horizontal, 12).frame(maxHeight: .infinity).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).frame(width: left)
                            .accessibilityLabel(expanded ? "반주 접기" : "반주 펼치기")
                            .help(expanded ? "반주 접기" : "반주 펼치기")
                            PeakLane(peaks: waveforms?.backing ?? [], color: .blue, primary: true, portion: portion)
                                .contentShape(Rectangle()).gesture(seek(width))
                        }
                        .frame(height: lane).background(.white.opacity(0.055))
                        if expanded {
                            ForEach(Stem.allCases, id: \.self) { stem in
                                HStack(spacing: 0) {
                                    StemControls(session: session, stem: stem)
                                        .frame(width: left).disabled(session.opening != nil)
                                    PeakLane(peaks: waveforms?.tracks[stem] ?? [], color: stem.trackColor, portion: portion)
                                        .contentShape(Rectangle()).gesture(seek(width))
                                }
                                .frame(height: row).overlay(alignment: .top) { Divider() }
                            }
                        }
                    }
                    .frame(width: geometry.size.width)
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .background(alignment: .trailing) { Color.black.opacity(0.24).frame(width: width) }
            .overlay(alignment: .trailing) {
                TimelineCursor(session: session, ruler: ruler, drag: preview,
                               loop: loopPreview ?? session.activeLoop, frames: visibleFrames)
                    .padding(.top, strip)
                    .frame(width: width).allowsHitTesting(false)
            }
        }
        .coordinateSpace(name: "timeline")
        .frame(minHeight: 355 - (session.showClickSettings ? 50 : 0) - (session.showLoopSettings ? 50 : 0))
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(.white.opacity(0.13)).allowsHitTesting(false) }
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
        .onChange(of: session.position) {
            if session.zoomToBars && !visibleFrames.contains(session.position) { followPosition() }
        }
        .onChange(of: session.zoomToBars, initial: true) { followPosition() }
        .onChange(of: session.grid) { followPosition() }
        .onChange(of: session.clickEnabled) { followPosition() }
        .onChange(of: session.directory) {
            loopPreview = nil
            focus = nil
            hover = nil
            moving = nil
            preview = nil
            cancelled = false
        }
        .onChange(of: session.activeTakes.count, initial: true) { before, after in
            if after > before { showTakes = true }
            if after > 1 && !toggledBacking { expanded = false }
        }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            Button { showTakes.toggle() } label: {
                HStack(spacing: 6) {
                    Image(systemName: showTakes ? "chevron.down" : "chevron.right")
                    Image(systemName: "guitars").foregroundStyle(takeColor)
                    Text("내 연주").font(.headline)
                }
            }
            .buttonStyle(.plain).help(showTakes ? "내 연주 접기" : "내 연주 펼치기")
            .accessibilityValue(showTakes ? "펼침" : "접힘")
            Spacer(minLength: 0)
            if !session.simultaneous {
                Button("반주만") { session.selectTake(nil) }
                    .controlSize(.small).tint(session.selectedTake == nil ? takeColor : .gray)
                    .disabled(!session.canEdit)
            }
            Picker("듣기", selection: Binding(get: { session.simultaneous }, set: session.setSimultaneous)) {
                Text("단일").tag(false)
                Text("동시").tag(true)
            }
            .labelsHidden().pickerStyle(.segmented).frame(width: 100).tint(takeColor)
            .disabled(!session.canEdit)
        }
        .padding(.horizontal, 9)
    }

    private func summary(rows: [TakeRow], left: CGFloat, width: CGFloat) -> some View {
        let selected = session.selectedTake.flatMap { index in rows.first { $0.index == index } }
        return HStack(spacing: 0) {
            Group {
                if songError { Text("반주 파형 읽기 실패") }
                else if rows.isEmpty { Text("녹음한 테이크 없음") }
                else if session.simultaneous { Text("동시 재생 · " + String(session.audibleTakes.count) + "개") }
                else if let selected { Text("테이크 " + String(selected.index + 1)) }
                else { Text("반주만") }
            }
            .foregroundStyle(.secondary).frame(width: left)
            ZStack(alignment: .leading) {
                Color.clear
                if !session.simultaneous, let selected {
                    let take = selected.take
                    let scale = width / CGFloat(max(1, visibleFrames.count))
                    let duration = take.duration(at: session.sampleRate)
                    let part = visiblePart(start: take.position, length: duration)
                    TakeWaveform(url: selected.id, portion: part)
                        .frame(width: CGFloat(duration) * scale * (part.upperBound - part.lowerBound))
                        .offset(x: CGFloat(max(0, take.position - visibleFrames.lowerBound)) * scale)
                } else if !rows.isEmpty {
                    Text("내 연주를 펼쳐 테이크 편집").font(.caption).foregroundStyle(.secondary).padding()
                }
            }
            .contentShape(Rectangle()).gesture(seek(width))
        }
    }

    private func clipTitle(_ index: Int, take: RecordedTake, clipWidth: CGFloat, scale: CGFloat) -> some View {
        HStack(spacing: 5) {
            VStack(spacing: 2) {
                ForEach(0..<2) { _ in
                    HStack(spacing: 2) {
                        ForEach(0..<3) { _ in Circle().frame(width: 2, height: 2) }
                    }
                }
            }
            Text("테이크 " + String(index + 1)).lineLimit(1).fixedSize()
            if let bpm = take.recordedBPM, clipWidth >= 134 {
                Spacer(minLength: 0)
                Text(String(bpm) + " BPM").monospacedDigit().foregroundStyle(.white.opacity(0.85))
            }
        }
        .font(.caption.weight(.semibold)).padding(.horizontal, 6)
        .frame(width: clipWidth, height: 20, alignment: .leading).clipped()
        .background(.purple.opacity(0.48)).contentShape(Rectangle())
        .gesture(move(index, take: take, scale: scale))
        .onHover { inside in
            if inside && session.canEdit {
                titleHover = index
                NSCursor.openHand.set()
            } else if titleHover == index {
                titleHover = nil
                NSCursor.arrow.set()
            }
        }
        .help("제목 줄을 드래그해 이동 · Esc로 취소")
    }

    @ViewBuilder private func clipMenu(_ index: Int, take: RecordedTake) -> some View {
        if session.tempo != nil {
            Button(take.recordedBPM.map { "녹음 템포로 맞추기 · " + String($0) + " BPM" } ?? "녹음 템포로 맞추기 · 기본 속도") {
                session.restoreTempo(of: index)
            }
            .disabled(!session.canEdit || session.analyzingTempo)
            Divider()
        }
        Button("테이크 삭제", role: .destructive) { session.deleteTake(index) }
            .disabled(!session.canEdit)
    }

    private func takeRow(_ row: TakeRow, left: CGFloat, width: CGFloat) -> some View {
        let index = row.index, take = row.take
        let scale = width / CGFloat(max(1, visibleFrames.count))
        let start = moving.flatMap { $0.index == index ? $0.start : nil } ?? take.position
        let duration = take.duration(at: session.sampleRate)
        let part = visiblePart(start: start, length: duration)
        let clipWidth = min(width, max(5, CGFloat(duration) * scale * (part.upperBound - part.lowerBound)))
        let x = min(width - clipWidth, CGFloat(max(0, start - visibleFrames.lowerBound)) * scale)
        let selected = session.editingTake == index
        return HStack(spacing: 0) {
            TakeControls(session: session, index: index, take: take, hovering: hover == index || selected) {
                session.deleteTake(index)
            }
            .frame(width: left)
            ZStack(alignment: .leading) {
                Color.clear.contentShape(Rectangle()).gesture(seek(width))
                VStack(spacing: 0) {
                    clipTitle(index, take: take, clipWidth: clipWidth, scale: scale)
                    TakeWaveform(url: row.id, portion: part)
                        .contentShape(Rectangle()).gesture(seek(width, clip: index, offset: x))
                }
                .frame(width: clipWidth)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .opacity(session.audibleTakes.contains(take.path) ? 1 : 0.5)
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.white.opacity(selected ? 1 : 0.15), lineWidth: selected ? 2 : 1).allowsHitTesting(false) }
                .contextMenu { clipMenu(index, take: take) }
                .focusable().focusEffectDisabled().focused($focus, equals: index)
                .onDeleteCommand {
                    if focus == index && selected { session.deleteTake(index) }
                }
                .onExitCommand {
                    if moving != nil { cancelled = true; moving = nil }
                    else { session.selectBlock(nil); focus = nil }
                }
                .accessibilityLabel("테이크 " + String(index + 1))
                .accessibilityValue(selected ? "편집 선택" : "선택 안 됨")
                .accessibilityAction(named: "테이크 삭제") { session.deleteTake(index) }
                .opacity(part.isEmpty ? 0 : 1)
                .allowsHitTesting(!part.isEmpty)
                .accessibilityHidden(part.isEmpty)
                .offset(x: x)
                if moving?.index == index {
                    let delta = Double(start - take.position) / session.sampleRate
                    Text(songTime(start, rate: session.sampleRate, precise: true) + String(format: "  %+.2f초", delta))
                        .monospacedDigit().padding(4).background(.black.opacity(0.9), in: RoundedRectangle(cornerRadius: 4))
                        .offset(x: min(x, width - 150)).allowsHitTesting(false)
                }
            }
            .padding(.vertical, 5)
        }
        .contentShape(Rectangle())
        .onHover { inside in
            if inside { hover = index } else if hover == index { hover = nil }
        }
    }

    private func seek(_ width: CGFloat, clip: Int? = nil, offset: CGFloat = 0) -> some Gesture {
        func frame(_ x: CGFloat) -> Int64 {
            visibleFrames.lowerBound + Int64((min(1, max(0, (x + offset) / width)) * CGFloat(visibleFrames.count)).rounded())
        }
        return DragGesture(minimumDistance: 0)
            .onChanged { value in
                guard !session.takeBusy, session.opening == nil else { return }
                if clip == nil || abs(value.translation.width) >= 3 {
                    let target = frame(value.location.x)
                    preview = target..<target
                }
            }
            .onEnded { value in
                defer { preview = nil }
                guard !session.takeBusy, session.opening == nil else { return }
                if let clip, abs(value.translation.width) < 3 {
                    session.selectBlock(clip)
                    focus = clip
                    return
                }
                let target = frame(value.location.x)
                focus = nil
                session.selectBlock(nil)
                session.seek(to: target)
            }
    }

    private func move(_ index: Int, take: RecordedTake, scale: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .named("timeline"))
            .onChanged { value in
                guard session.canEdit, !cancelled else { return }
                focus = index
                session.selectBlock(index)
                let frame = take.position + Int64((value.translation.width / scale).rounded())
                moving = (index, take.constrained(frame, length: session.length, rate: session.sampleRate))
            }
            .onEnded { value in
                if !cancelled, moving?.index == index, abs(value.translation.width) >= 3 {
                    let frame = take.position + Int64((value.translation.width / scale).rounded())
                    session.moveTake(index, to: frame)
                }
                moving = nil
                cancelled = false
            }
    }
}

private struct TakeWaveform: View {
    let url: URL
    let portion: Range<Double>
    @State private var peaks: [Float] = []
    @State private var failed = false

    var body: some View {
        PeakLane(peaks: peaks, color: takeColor, primary: true, portion: portion)
            .overlay { if failed { Image(systemName: "exclamationmark.triangle").help("연주 파형 읽기 실패") } }
            .task(id: url, priority: .utility) {
                peaks = []
                failed = false
                do {
                    let result = try await WaveformReader.take(url)
                    try Task.checkCancellation()
                    peaks = result
                } catch { if !Task.isCancelled { failed = true } }
            }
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
    var portion: Range<Double>

    var body: some View {
        Canvas { context, size in
            guard !peaks.isEmpty, size.width > 0 else { return }
            guard !portion.isEmpty else { return }
            let first = Int(portion.lowerBound * Double(peaks.count))
            let count = max(1, Int(ceil(portion.upperBound * Double(peaks.count))) - first)
            let columns = max(1, Int(size.width * 1.5))
            let step = size.width / CGFloat(columns)
            let maximum = max(peaks.max() ?? 0, 0.001)
            let center = size.height / 2
            var path = Path()
            for column in 0..<columns {
                let lower = first + column * count / columns
                let upper = max(lower + 1, first + (column + 1) * count / columns)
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

// Capture Shift once at mouse-down, independent of the system's modifier
// state when the drag finishes. Only the ruler can create a recording range.
private struct TimeRuler: NSViewRepresentable {
    let session: PlayerSession
    let frames: Range<Int64>
    @Binding var preview: Range<Int64>?

    func makeNSView(context: Context) -> RulerView {
        let view = RulerView()
        view.toolTip = "드래그로 이동 · Shift+드래그로 녹음 또는 반복 구간 선택"
        view.setAccessibilityElement(true)
        view.setAccessibilityLabel("시간 눈금")
        view.setAccessibilityHelp(view.toolTip)
        return view
    }

    func updateNSView(_ view: RulerView, context: Context) {
        view.frames = frames
        view.update = { range, finished in
            guard !session.takeBusy, session.opening == nil else { preview = nil; return }
            preview = finished ? nil : range
            if finished {
                session.selectBlock(nil)
                session.seek(to: range.lowerBound, selectingTo: range.upperBound)
            }
        }
    }

    final class RulerView: NSView {
        var frames: Range<Int64> = 0..<0
        var update: ((Range<Int64>, Bool) -> Void)?
        private var anchor: Int64?

        private func frameAt(_ event: NSEvent) -> Int64 {
            let x = convert(event.locationInWindow, from: nil).x
            return frames.lowerBound + Int64((min(1, max(0, x / max(1, bounds.width))) * CGFloat(frames.count)).rounded())
        }

        override func mouseDown(with event: NSEvent) {
            anchor = event.modifierFlags.contains(.shift) ? frameAt(event) : nil
            mouseDragged(with: event)
        }

        override func mouseDragged(with event: NSEvent) {
            let end = frameAt(event), start = anchor ?? end
            update?(min(start, end)..<max(start, end), false)
        }

        override func mouseUp(with event: NSEvent) {
            let end = frameAt(event), start = anchor ?? end
            update?(min(start, end)..<max(start, end), true)
            anchor = nil
        }
    }
}

private struct TimelineCursor: View {
    let session: PlayerSession
    let ruler: CGFloat
    let drag: Range<Int64>?
    let loop: Range<Int64>?
    let frames: Range<Int64>

    private func drawGrid(_ grid: BeatGrid, rate: Double, scale: CGFloat, size: CGSize, context: inout GraphicsContext) {
        let spacing = grid.period(rate) * scale
        var stride = 1
        while spacing * Double(stride) < 5 { stride *= 2 }
        var labelEvery = 4
        while spacing * Double(labelEvery) < 42 { labelEvery *= 2 }
        let first = max(grid.firstBeat, grid.beat(at: frames.lowerBound, rate: rate))
        let last = grid.beat(at: frames.upperBound, rate: rate)
        guard first <= last else { return }
        for beat in Swift.stride(from: first - first % stride, through: last, by: stride) {
            let x = (grid.frame(beat, rate: rate) - Double(frames.lowerBound)) * scale
            guard x >= 0, x < size.width else { continue }
            guard beat >= grid.firstBeat else { continue }
            let down = BeatGrid.pulse(beat) == 0
            let color: Color = down ? .mint : .white
            let top = ruler - (down ? 14 : 7)
            context.fill(Path(CGRect(x: x, y: top, width: 1, height: ruler - top)), with: .color(color.opacity(0.65)))
            context.fill(Path(CGRect(x: x, y: ruler, width: 1, height: size.height - ruler)),
                         with: .color(color.opacity(down ? 0.26 : 0.08)))
            if beat % labelEvery == 0 && x + 21 < size.width {
                context.draw(Text(String(beat / 4 + 1)).font(.caption.bold()).foregroundStyle(.mint),
                             at: CGPoint(x: x + 4, y: 10), anchor: .leading)
            } else if !down && spacing >= 14 {
                context.draw(Text(String(BeatGrid.pulse(beat) + 1)).font(.caption2).foregroundStyle(.secondary),
                             at: CGPoint(x: x + 4, y: 20), anchor: .leading)
            }
        }
    }

    var body: some View {
        GeometryReader { geometry in
            let range = drag ?? session.recordingRange ?? loop
            let position = drag?.lowerBound ?? session.position
            let length = Int64(frames.count)
            let showBars = session.clickEnabled || (session.snapLoop && (loop != nil || session.showLoopSettings))
            let grid = showBars ? session.grid : nil
            let rate = session.sampleRate
            Canvas { context, size in
                guard rate > 0, length > 0, size.width > 0 else { return }
                let scale = size.width / CGFloat(length)
                if let grid {
                    drawGrid(grid, rate: rate, scale: scale, size: size, context: &context)
                } else {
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
                }
                if let range, !range.isEmpty {
                    let rect = CGRect(x: CGFloat(range.lowerBound - frames.lowerBound) * scale, y: ruler - 12,
                                      width: CGFloat(range.count) * scale, height: size.height - ruler + 12)
                    let repeating = loop != nil && drag == nil
                    if repeating {
                        var mask = Path(CGRect(origin: .zero, size: size))
                        mask.addRect(rect)
                        context.fill(mask, with: .color(.black.opacity(0.27)), style: FillStyle(eoFill: true))
                        context.fill(Path(rect), with: .color(.orange.opacity(0.04)))
                    } else {
                        context.fill(Path(rect), with: .color(.white.opacity(0.10)))
                    }
                    context.stroke(Path(rect), with: .color(repeating ? .yellow.opacity(0.85) : .white.opacity(0.65)), lineWidth: 1)
                }
                let x = CGFloat(position - frames.lowerBound) * scale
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
            .allowsHitTesting(false)
        }
    }
}
