import Foundation

/// Detects a sustained shortfall between the ECU's boost demand and the
/// manifold pressure actually reached.
///
/// This is the data signature of a split charge-air hose. The turbo is asked for
/// a pressure the engine cannot hold, the ECU keeps fuelling for the air it
/// believes it is getting, and the exhaust turns black — with no dashboard light
/// and often no fault code. The target is the ECU's own value, so no model is
/// needed; the only calibration is this car's normal tracking error, which on the
/// 11 Dec drive was median 4 kPa, p95 12 and max 16 under load.
///
/// A ten-second window and the median rather than a peak are deliberate: a gear
/// change or a tip-in can lose boost for a moment, while a cracked hose loses it
/// for as long as the engine is loaded.
public struct BoostLeakDetector {

    public struct Alert: Equatable, Sendable {
        public let errorKPa: Double
        public let targetKPa: Double
        public let actualKPa: Double
        public let rpm: Double
        public let loadPercent: Double
        public let seconds: TimeInterval

        public var details: [String: String] {
            [
                "errorKPa": String(format: "%.0f", errorKPa),
                "targetKPa": String(format: "%.0f", targetKPa),
                "actualKPa": String(format: "%.0f", actualKPa),
                "rpm": String(format: "%.0f", rpm),
                "loadPercent": String(format: "%.0f", loadPercent),
                "seconds": String(format: "%.0f", seconds)
            ]
        }
    }

    private struct Sample {
        let at: Date
        let error: Double
        let target: Double
        let actual: Double
        let rpm: Double
        let load: Double
    }

    public let window: TimeInterval
    public let minimumSamples: Int
    /// This car tracks its target within 16 kPa under load. Twenty-two leaves a
    /// margin over normal transients while still catching a meaningful split.
    public let minimumErrorKPa: Double
    public let cooldown: TimeInterval

    private var samples: [Sample] = []
    private var lastAlertAt: Date?

    public init(
        window: TimeInterval = 10,
        minimumSamples: Int = 5,
        minimumErrorKPa: Double = 22,
        cooldown: TimeInterval = 600
    ) {
        self.window = window
        self.minimumSamples = minimumSamples
        self.minimumErrorKPa = minimumErrorKPa
        self.cooldown = cooldown
    }

    /// Feed one observation. Returns an alert only for a sustained shortfall, and
    /// only once per cooldown while the condition continues.
    public mutating func ingest(
        actualKPa: Double?,
        targetKPa: Double?,
        rpm: Double?,
        load: Double?,
        speed: Double?,
        coolant: Double?,
        at date: Date = Date()
    ) -> Alert? {
        guard let actualKPa, let targetKPa, let rpm, let load, let speed, let coolant,
              actualKPa.isFinite, targetKPa.isFinite,
              coolant >= 70,
              (1_400...3_200).contains(rpm),
              load >= 35,
              speed >= 40,
              targetKPa >= 140
        else {
            samples.removeAll()
            return nil
        }

        samples.append(Sample(
            at: date,
            error: targetKPa - actualKPa,
            target: targetKPa,
            actual: actualKPa,
            rpm: rpm,
            load: load))
        // Hoisted: reading a self property inside a mutating call's closure is
        // an overlapping access.
        let windowSeconds = window
        samples.removeAll { date.timeIntervalSince($0.at) > windowSeconds }

        guard samples.count >= minimumSamples,
              let first = samples.first,
              date.timeIntervalSince(first.at) >= window * 0.7
        else { return nil }

        let error = median(samples.map(\.error))
        guard error >= minimumErrorKPa else { return nil }

        if let last = lastAlertAt, date.timeIntervalSince(last) < cooldown {
            return nil
        }
        lastAlertAt = date

        let alert = Alert(
            errorKPa: error,
            targetKPa: median(samples.map(\.target)),
            actualKPa: median(samples.map(\.actual)),
            rpm: median(samples.map(\.rpm)),
            loadPercent: median(samples.map(\.load)),
            seconds: date.timeIntervalSince(first.at))
        samples.removeAll()
        return alert
    }

    public mutating func reset() {
        samples.removeAll()
        lastAlertAt = nil
    }

    private func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 0
            ? (sorted[middle - 1] + sorted[middle]) / 2
            : sorted[middle]
    }
}
