enum Stem: String, CaseIterable {
    case vocals, drums, bass, guitar, piano, other
}

struct MixerState {
    private var volumes: [Stem: Float] = [:]
    private(set) var masterVolume: Float = 1
    private(set) var monitorVolume: Float = 1
    private(set) var muted: Set<Stem> = []

    private(set) var soloed: Set<Stem> = []

    func isAudible(_ stem: Stem) -> Bool {
        !muted.contains(stem) && (soloed.isEmpty || soloed.contains(stem))
    }

    mutating func setSolo(_ enabled: Bool, for stem: Stem) {
        if enabled { soloed.insert(stem) } else { soloed.remove(stem) }
    }

    func volume(for stem: Stem) -> Float { volumes[stem] ?? 1 }

    // Keep the original mix even at zero. Mute and Solo only affect audibility.
    func linkedVolume(for stem: Stem) -> Float { volume(for: stem) * masterVolume }

    mutating func setMasterVolume(_ value: Float) {
        masterVolume = min(1, max(0, value))
    }

    mutating func setMonitorVolume(_ value: Float) {
        monitorVolume = min(1, max(0, value))
    }

    mutating func setVolume(_ value: Float, for stem: Stem) {
        volumes[stem] = min(1, max(0, value))
    }

    mutating func setMuted(_ enabled: Bool, for stem: Stem) {
        if enabled { muted.insert(stem) } else { muted.remove(stem) }
    }
}
