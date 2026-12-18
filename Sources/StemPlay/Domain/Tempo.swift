import Foundation

// The reference stays internal. All timeline coordinates remain in source frames.
struct Tempo: Codable, Equatable {
    let reference: Double
    var target: Int
    var enabled: Bool

    static let detectionRange = 55.0...200.0

    init(reference: Double, target: Int = 90) {
        self.reference = reference
        self.target = target
        self.enabled = true
        self.target = clamped(target)
    }

    var bounds: ClosedRange<Int> {
        Int(ceil(reference * 0.5))...Int(floor(reference * 1.5))
    }

    func clamped(_ bpm: Int) -> Int { min(bounds.upperBound, max(bounds.lowerBound, bpm)) }
    var speed: Double { enabled ? Double(target) / reference : 1 }

    var valid: Bool { Self.detectionRange.contains(reference) && bounds.contains(target) }
}
