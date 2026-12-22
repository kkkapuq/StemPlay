import SwiftUI

private let gold = Color(red: 1, green: 0.79, blue: 0.39)

struct LoopControls: View {
    let session: PlayerSession
    private var selection: Bool { session.recordingRange != nil }
    private var help: String {
        if selection { return "선택한 구간을 A–B로 저장하고 반복합니다. 기존 구간은 교체됩니다." }
        return session.loopEnabled ? "반복 끄기" : "저장한 구간 반복 또는 새 구간 설정"
    }
    var body: some View {
        HStack(spacing: 1) {
            Button { session.toggleLoop() } label: {
                Label(selection ? "반복 저장" : "반복", systemImage: "repeat").fontWeight(.semibold)
                    .padding(.horizontal, 8).frame(height: 30)
                    .background(session.loopEnabled ? gold : Color.clear).contentShape(Rectangle())
            }
            .foregroundStyle(session.loopEnabled ? Color.black : Color.primary)
            .accessibilityLabel(selection ? "선택 구간을 A–B로 저장하고 반복" : "A–B 구간 반복")
            .accessibilityValue(selection ? "" : session.loopEnabled ? "켜짐" : "꺼짐")
            .help(help)
            Divider().frame(height: 19)
            Button {
                session.showLoopSettings.toggle()
                if session.showLoopSettings { session.showClickSettings = false }
            } label: {
                Image(systemName: session.showLoopSettings ? "chevron.up" : "chevron.down")
                    .frame(width: 25, height: 30).contentShape(Rectangle())
            }
            .accessibilityLabel("반복 설정").help("시작·종료 시각과 마디 맞춤")
        }
        .fixedSize().buttonStyle(.plain)
        .foregroundStyle(session.loopEnabled ? gold : Color.primary)
        .background(session.loopEnabled ? gold.opacity(0.19) : Color.white.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 7))
        .disabled(!session.canEdit)
    }
}

struct LoopSettings: View {
    @Bindable var session: PlayerSession

    var body: some View {
        let range = session.recordingRange ?? session.loopRange
        HStack(spacing: 16) {
            if let range {
                endpoint(start: true, frame: range.lowerBound)
                Image(systemName: "arrow.right").foregroundStyle(.secondary)
                endpoint(start: false, frame: range.upperBound)
            } else {
                Text("시간 눈금에서 Shift를 누르고 드래그해 구간을 선택하세요.")
            }
            Divider().frame(height: 20)
            Toggle("마디 맞춤", isOn: Binding(get: { session.snapLoop && session.grid != nil },
                                             set: { session.snapLoop = $0 }))
                .toggleStyle(.switch).tint(gold)
                .disabled(session.grid == nil)
                .help(session.grid == nil ? "메트로놈으로 박자를 먼저 맞추세요." : "다음 조절부터 마디 첫 박에 맞춥니다.")
            Divider().frame(height: 20)
            Button(session.recordingRange == nil ? "구간 지우기" : "선택 취소") { session.clearLoop() }
                .disabled(range == nil)
        }
        .font(.callout).controlSize(.small).fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: .infinity).frame(height: 43)
        .background(gold.opacity(0.055), in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).stroke(gold.opacity(0.23)).allowsHitTesting(false) }
        .disabled(!session.canEdit)
    }

    private func endpoint(start: Bool, frame: Int64) -> some View {
        let name = start ? "A 시작" : "B 종료"
        return HStack(spacing: 7) {
            Text(name).bold().foregroundStyle(gold)
            HStack(spacing: 0) {
                step(start: start, forward: false, name: name)
                Text(songTime(frame, rate: session.sampleRate, precise: true))
                    .monospacedDigit().frame(minWidth: 68)
                step(start: start, forward: true, name: name)
            }
            .background(.black.opacity(0.23), in: RoundedRectangle(cornerRadius: 6))
        }
        .disabled(session.recordingRange != nil)
    }

    private func step(start: Bool, forward: Bool, name: String) -> some View {
        Button { session.stepLoopEdge(start: start, forward: forward) } label: {
            Image(systemName: forward ? "chevron.right" : "chevron.left")
                .frame(width: 26, height: 26).background(.white.opacity(0.08))
        }
        .buttonStyle(.plain).accessibilityLabel(name + (forward ? " 늦추기" : " 앞당기기"))
    }
}

struct LoopStrip: View {
    let session: PlayerSession
    let frames: Range<Int64>
    let left: CGFloat
    @Binding var preview: Range<Int64>?

    private var selection: Bool { session.recordingRange != nil }
    private var range: Range<Int64>? { preview ?? session.recordingRange ?? session.loopRange }
    private var active: Bool { session.activeLoop != nil }
    private var tint: Color { active ? gold : selection ? .primary : .secondary }
    private var title: String {
        if !selection { return session.loopEnabled ? "구간 반복" : "반복 꺼짐" }
        if session.recording { return "구간 녹음" }
        return session.previewingSelection ? "선택 반복 중" : "재생 시 반복"
    }

    private func time(_ frame: Int64) -> String {
        songTime(frame, rate: session.sampleRate, precise: true)
    }

    private func label(_ range: Range<Int64>) -> String {
        if selection { return title }
        guard session.loopEnabled else { return "반복 꺼짐" }
        if let grid = session.grid {
            let a = grid.nearestBar(range.lowerBound, rate: session.sampleRate)
            let b = grid.nearestBar(range.upperBound, rate: session.sampleRate)
            if a < b, grid.barFrame(a, rate: session.sampleRate) == range.lowerBound,
               grid.barFrame(b, rate: session.sampleRate) == range.upperBound {
                return "\(b - a)마디"
            }
        }
        return String(format: "%.1f초", Double(range.count) / session.sampleRate)
    }

    var body: some View {
        HStack(spacing: 0) {
            HStack(spacing: 6) {
                Label(title, systemImage: session.recording && selection ? "record.circle" : "repeat")
                    .foregroundStyle(tint).fontWeight(.semibold)
                Spacer(minLength: 2)
                if let range {
                    Text(time(range.lowerBound) + " – " + time(range.upperBound))
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                if selection {
                    Button { session.clearLoop() } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                        .accessibilityLabel("선택 구간 해제").help("선택 구간 해제 · 반복 종료")
                }
            }
            .padding(.horizontal, 12).frame(width: left)
            GeometryReader { geometry in
                if let range, !frames.isEmpty {
                    let scale = geometry.size.width / CGFloat(frames.count)
                    let start = CGFloat(range.lowerBound - frames.lowerBound) * scale
                    let end = CGFloat(range.upperBound - frames.lowerBound) * scale
                    let x = max(0, start)
                    let w = max(0, min(geometry.size.width, end) - x)
                    let narrow = w < 64
                    ZStack(alignment: .leading) {
                        if w > 0 {
                            RoundedRectangle(cornerRadius: 5)
                                .fill(active ? gold.gradient : tint.opacity(0.16).gradient)
                                .overlay { RoundedRectangle(cornerRadius: 5).stroke(tint.opacity(0.6)) }
                                .overlay {
                                    if w >= 152 {
                                        Label(label(range), systemImage: "repeat").fontWeight(.bold)
                                            .foregroundStyle(active ? .black : tint)
                                    }
                                }
                                .frame(width: w, height: 23).offset(x: x)
                        }
                        if start >= 0 && start < geometry.size.width {
                            handle(start: true, frame: range.lowerBound, scale: scale, narrow: narrow)
                                .offset(x: narrow ? max(0, min(start - 24, geometry.size.width - 48)) : start)
                        }
                        if end > 0 && end <= geometry.size.width {
                            handle(start: false, frame: range.upperBound, scale: scale, narrow: narrow)
                                .offset(x: narrow ? min(geometry.size.width - 24, max(24, end)) : end - 32)
                        }
                    }
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .leading)
                    .clipped()
                } else {
                    Text("시간 눈금에서 Shift를 누르고 드래그하세요.")
                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .background(.black.opacity(0.2))
        }
        .frame(height: 31).font(.callout)
        .background(.white.opacity(0.03))
        .disabled(!session.canEdit)
        .onDisappear { preview = nil }
    }

    private func handle(start: Bool, frame: Int64, scale: CGFloat, narrow: Bool) -> some View {
        let name = start ? "반복 시작 A" : "반복 종료 B"
        return Text(narrow || selection ? (start ? "A" : "B") : (start ? "Ⅱ A" : "B Ⅱ"))
            .font(.caption.bold()).foregroundStyle(active ? Color.black : tint)
            .frame(width: narrow ? 24 : 32, height: 23)
            .background(narrow ? (active ? gold : Color(white: 0.2)) : .clear, in: RoundedRectangle(cornerRadius: 4))
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { event in
                    guard let original = session.loopRange, scale > 0 else { return }
                    let anchor = start ? original.lowerBound : original.upperBound
                    let target = anchor + Int64((event.translation.width / scale).rounded())
                    if let range = session.adjustedLoop(start: start, frame: target) { preview = range }
                }
                .onEnded { _ in
                    if let preview { session.moveLoopEdge(start: start, to: start ? preview.lowerBound : preview.upperBound) }
                    preview = nil
                })
            .focusable(!selection)
            .onMoveCommand { direction in
                if direction == .left || direction == .right {
                    session.stepLoopEdge(start: start, forward: direction == .right)
                }
            }
            .accessibilityLabel(name).accessibilityValue(time(frame))
            .help(name + " · 드래그하거나 좌우 방향키로 조절")
            .disabled(selection)
    }
}
