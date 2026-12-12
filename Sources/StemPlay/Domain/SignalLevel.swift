struct SignalLevel {
    static let count = 30
    let decibels: Float?

    init(_ value: Float?) {
        decibels = value.flatMap { $0.isFinite ? $0 : nil }
    }

    var segments: Int {
        guard let decibels else { return 0 }
        let bounded = min(0, max(-60, decibels))
        return Int(((bounded + 60) / 2).rounded(.up))
    }
}
