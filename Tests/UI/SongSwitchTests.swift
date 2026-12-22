import AVFoundation
import SwiftUI

/// A session-only test misses stale ForEach children. Keep the same timeline
/// mounted while opening different songs through the normal import path.
@main
enum SongSwitchTests {
    @MainActor static func main() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let store = ProjectStore(root: root)
        let format = AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 8192)!
        buffer.frameLength = buffer.frameCapacity
        func song(_ name: String, value: Float) async throws -> URL {
            let stage = root.appendingPathComponent(name)
            let stems = stage.appendingPathComponent("stems")
            try fm.createDirectory(at: stems, withIntermediateDirectories: true)
            let url = root.appendingPathComponent(name + ".wav")
            for channel in 0..<2 {
                buffer.floatChannelData![channel].update(repeating: value, count: 8192)
            }
            var settings = format.settings
            settings[AVLinearPCMIsNonInterleaved] = false
            let file = try AVAudioFile(forWriting: url, settings: settings)
            try file.write(from: buffer)
            file.close()
            for stem in Stem.allCases {
                try fm.copyItem(at: url, to: stems.appendingPathComponent(stem.rawValue + ".wav"))
            }
            let key = try await store.sourceKey(url)
            _ = try await store.commit(stage: stage, source: url, key: key)
            return url
        }
        let a = try await song("A", value: 0.125)
        let b = try await song("B", value: 0.25)
        let mixer = StemMixer()
        try mixer.engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 512)
        let session = PlayerSession(mixer: mixer, projectRoot: root)
        let view = NSHostingView(rootView: TrackTimeline(session: session))
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1080, height: 460),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = view
        window.orderBack(nil)
        defer { window.orderOut(nil); session.shutdown() }

        func display() async throws {
            try await Task.sleep(for: .milliseconds(80))
            view.layoutSubtreeIfNeeded()
            window.display()
        }
        func open(_ url: URL, expecting takes: [RecordedTake]) async throws {
            if url.pathExtension == "stemplay" { session.openProject(url) }
            else { session.importSong(url) }
            for _ in 0..<400 where session.opening != nil { try await Task.sleep(for: .milliseconds(5)) }
            try await display()
            precondition(session.opening == nil && session.problem == nil, session.message)
            precondition(session.takes == takes && session.editingTake == nil)
        }
        func record() async throws {
            let count = session.takes.count
            let capture = TakeCapture(rate: 48000, channel: 0)
            session.seek(to: 512, selectingTo: 4096)
            session.startRecording { capture }
            for _ in 0..<200 where !session.recording { try await Task.sleep(for: .milliseconds(5)) }
            precondition(session.recording, session.message)
            let samples = [Float](repeating: 0.375, count: 4096)
            capture.push(samples, count: samples.count, host: mixer.scheduledHost, sample: 0)
            for _ in 0..<8 { _ = try mixer.engine.renderOffline(512, to: buffer) }
            for _ in 0..<200 where session.takeBusy { try await Task.sleep(for: .milliseconds(5)) }
            precondition(!session.takeBusy && session.takes.count == count + 1, session.message)
            session.selectBlock(count)
            try await display()
        }

        try await open(a, expecting: [])
        try await record()
        let first = session.takes
        try await open(b, expecting: [])
        try await record()
        let second = session.takes
        try await open(a, expecting: first)
        try await record()
        let both = session.takes
        let package = try await store.savePackage(session.project!, to: root.appendingPathComponent("A.stemplay"))
        for _ in 0..<3 {
            try await open(b, expecting: second)
            try await open(package.folder, expecting: both)
            try await open(a, expecting: both)
        }
        print("PASS: SwiftUI song switches after recording, 1 → 0, 1 → 1, 2 → 1, package and original WAVs")
    }
}
