import Foundation

/// A value that has to stay past a threshold for a while before it counts.
///
/// Used for failures that are unambiguous when sustained but noisy at a single
/// sample: an overheating engine, a charging system that has collapsed, a rail
/// pressure that cannot be held. A dip resets the clock, so a gear change or a
/// cold-start ramp cannot trigger it.
public struct SustainedThreshold {

    public let threshold: Double
    /// True when the value is bad above the threshold (temperature, overvoltage),
    /// false when it is bad below it (charging voltage, rail pressure).
    public let above: Bool
    public let duration: TimeInterval
    public let cooldown: TimeInterval

    private var since: Date?
    private var lastAlertAt: Date?

    public init(threshold: Double, above: Bool, duration: TimeInterval, cooldown: TimeInterval) {
        self.threshold = threshold
        self.above = above
        self.duration = duration
        self.cooldown = cooldown
    }

    public mutating func ingest(_ value: Double?, at date: Date = Date()) -> Bool {
        guard let value, value.isFinite,
              above ? value >= threshold : value <= threshold
        else {
            since = nil
            return false
        }

        if since == nil { since = date }
        guard let since, date.timeIntervalSince(since) >= duration else { return false }
        if let lastAlertAt, date.timeIntervalSince(lastAlertAt) < cooldown { return false }
        lastAlertAt = date
        return true
    }

    public mutating func reset() {
        since = nil
        lastAlertAt = nil
    }
}

/// A measured value that needs several consecutive comparisons against its own
/// target before it is called a fault.
///
/// The rail pressure and EGR position are in swept blocks: each pair (actual and
/// target) is from the same response frame, but a frame arrives roughly every
/// two minutes. Requiring three consecutive qualifying frames therefore means a
/// fault has persisted for several minutes, not that one frame was unlucky.
public struct TrackingDeviationDetector {

    public enum Direction: String, Equatable, Sendable {
        case low
        case high
        case either
    }

    public struct Alert: Equatable, Sendable {
        /// target − actual. Negative means the measured value is above target.
        public let error: Double
        public let actual: Double
        public let target: Double
        public let samples: Int
        public let seconds: TimeInterval

        public var details: [String: String] {
            [
                "error": String(format: "%.2f", error),
                "actual": String(format: "%.2f", actual),
                "target": String(format: "%.2f", target),
                "samples": String(samples),
                "seconds": String(format: "%.0f", seconds)
            ]
        }
    }

    private struct Sample {
        let at: Date
        let error: Double
        let actual: Double
        let target: Double
    }

    public let direction: Direction
    public let minimumError: Double
    public let requiredSamples: Int
    public let span: TimeInterval
    public let cooldown: TimeInterval

    private var samples: [Sample] = []
    private var lastAlertAt: Date?

    public init(
        direction: Direction,
        minimumError: Double,
        requiredSamples: Int = 3,
        span: TimeInterval = 600,
        cooldown: TimeInterval = 1_800
    ) {
        self.direction = direction
        self.minimumError = minimumError
        self.requiredSamples = requiredSamples
        self.span = span
        self.cooldown = cooldown
    }

    public mutating func ingest(actual: Double?, target: Double?, at date: Date = Date()) -> Alert? {
        guard let actual, let target, actual.isFinite, target.isFinite else { return nil }

        let error = target - actual
        let qualifies: Bool
        switch direction {
        case .low: qualifies = error >= minimumError
        case .high: qualifies = -error >= minimumError
        case .either: qualifies = abs(error) >= minimumError
        }

        // A normal frame means the fault is not continuous; start again rather
        // than allowing three bad frames separated by healthy ones to add up.
        guard qualifies else {
            samples.removeAll()
            return nil
        }

        samples.append(Sample(at: date, error: error, actual: actual, target: target))
        let spanSeconds = span
        samples.removeAll { date.timeIntervalSince($0.at) > spanSeconds }

        guard samples.count >= requiredSamples,
              let first = samples.first
        else { return nil }

        if let lastAlertAt, date.timeIntervalSince(lastAlertAt) < cooldown {
            return nil
        }
        lastAlertAt = date

        let alert = Alert(
            error: error,
            actual: actual,
            target: target,
            samples: samples.count,
            seconds: date.timeIntervalSince(first.at))
        samples.removeAll()
        return alert
    }

    public mutating func reset() {
        samples.removeAll()
        lastAlertAt = nil
    }
}
