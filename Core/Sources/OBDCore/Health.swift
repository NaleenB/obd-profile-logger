import Foundation

/// One engine-health dimension that is tracked across sessions.
///
/// A health indicator is a number that can be compared with the same number from
/// previous drives. It is deliberately not a live value: the extractor reduces a
/// whole session to one robust figure under a stated condition, so a trend is
/// not confused with a moment.
public enum HealthStatus: String, Codable, Equatable, Sendable {
    /// Fewer than the minimum sessions have been observed.
    case learning
    case ok
    case watch
    case alert
}

public struct HealthIndicator: Identifiable, Equatable, Sendable {

    public enum Kind: String, Sendable {
        case railError
        case egrError
        case boostError
        case dpfReference
        case postRegenSoot
        case regenInterval
        case injectorCell
        case warmup
        case crank
    }

    public let id: String
    public let name: String
    public let unit: String
    public let kind: Kind
    /// The smallest change worth calling a change, in the indicator's unit.
    /// A statistical outlier below this is noise, not deterioration.
    public let minimumChange: Double
    public let higherIsWorse: Bool

    public init(
        id: String,
        name: String,
        unit: String,
        kind: Kind,
        minimumChange: Double,
        higherIsWorse: Bool
    ) {
        self.id = id
        self.name = name
        self.unit = unit
        self.kind = kind
        self.minimumChange = minimumChange
        self.higherIsWorse = higherIsWorse
    }
}

public enum HealthIndicators {

    public static let rail = HealthIndicator(
        id: "rail.error_mpa",
        name: "Rail pressure tracking",
        unit: "MPa",
        kind: .railError,
        minimumChange: 1.0,
        higherIsWorse: true)

    public static let egr = HealthIndicator(
        id: "egr.error_pct",
        name: "EGR tracking",
        unit: "%",
        kind: .egrError,
        minimumChange: 2.0,
        higherIsWorse: true)

    public static let boost = HealthIndicator(
        id: "boost.error_kpa",
        name: "Boost pressure tracking",
        unit: "kPa",
        kind: .boostError,
        minimumChange: 5.0,
        higherIsWorse: true)

    public static let dpfReference = HealthIndicator(
        id: "dpf.reference_dp_kpa",
        name: "DPF Δp at reference point",
        unit: "kPa",
        kind: .dpfReference,
        minimumChange: 1.0,
        higherIsWorse: true)

    public static let postRegenSoot = HealthIndicator(
        id: "dpf.post_regen_soot_gl",
        name: "Soot after regeneration",
        unit: "g/L",
        kind: .postRegenSoot,
        minimumChange: 0.25,
        higherIsWorse: true)

    public static let regenInterval = HealthIndicator(
        id: "dpf.regen_interval_km",
        name: "Distance between regenerations",
        unit: "km",
        kind: .regenInterval,
        minimumChange: 50,
        higherIsWorse: false)

    public static let warmup = HealthIndicator(
        id: "engine.warmup_s",
        name: "Warm-up to 70 °C",
        unit: "s",
        kind: .warmup,
        minimumChange: 30,
        higherIsWorse: true)

    public static let crank = HealthIndicator(
        id: "battery.crank_min_v",
        name: "Crank minimum",
        unit: "V",
        kind: .crank,
        minimumChange: 0.3,
        higherIsWorse: false)

    public static func injector(item: Int) -> HealthIndicator {
        HealthIndicator(
            id: "injector.\(item)",
            name: "Injector learning \(item)",
            unit: "ms",
            kind: .injectorCell,
            minimumChange: 0.005,
            higherIsWorse: true)
    }

    /// Only the indicators this profile can supply. A profile without the roles
    /// produces no health view rather than an empty one full of guesses.
    public static func forProfile(_ profile: VehicleProfile) -> [HealthIndicator] {
        guard let roles = profile.roles else { return [] }
        var out: [HealthIndicator] = []
        if roles.railPressure != nil, roles.railPressureTarget != nil { out.append(rail) }
        if roles.egrPosition != nil, roles.egrTarget != nil { out.append(egr) }
        if roles.boostTarget != nil { out.append(boost) }
        if roles.dpfPressure != nil { out.append(dpfReference) }
        if roles.sootByAccumulation != nil { out.append(postRegenSoot) }
        if roles.distanceSinceRegeneration != nil { out.append(regenInterval) }
        for item in roles.injectorLearningItems ?? [] { out.append(injector(item: item)) }
        // Warm-up needs a coolant signal, which is a standard PID, and a crank
        // needs the battery test, which only runs on a specific vehicle.
        if profile.signals.contains(where: { $0.pid == "05" }) { out.append(warmup) }
        if !profile.blocks.isEmpty { out.append(crank) }
        return out
    }
}

/// One finished session, reduced to health indicators.
public struct SessionHealth: Codable, Equatable, Sendable {
    public let sessionID: String
    public let startedAt: String?
    public let values: [String: Double]
    /// How many observations each value came from, so a thin value can be shown
    /// as thin rather than trusted like a well-sampled one.
    public let counts: [String: Int]

    public init(sessionID: String, startedAt: String?, values: [String: Double], counts: [String: Int] = [:]) {
        self.sessionID = sessionID
        self.startedAt = startedAt
        self.values = values
        self.counts = counts
    }
}

/// Reduces a recorded session to the health indicators declared by its profile.
///
/// Everything is computed from the session directory rather than from live state:
/// the same code can re-read the archive after a decoder fix, and a value is
/// never a last-known sample carried across a gap. The extractor reads one file
/// line at a time because a long session is tens of megabytes.
public enum SessionHealthExtractor {

    public static func extract(directory: URL, profile: VehicleProfile) throws -> SessionHealth {
        let sessionID = directory.lastPathComponent
        let startedAt = startTime(in: directory)
        var values: [String: Double] = [:]
        var counts: [String: Int] = [:]

        guard let roles = profile.roles else {
            return SessionHealth(sessionID: sessionID, startedAt: startedAt, values: values)
        }

        let railLid = roles.railPressure?.lid
        let railActual = roles.railPressure?.itemNumber
        let railTarget = roles.railPressureTarget?.itemNumber
        let egrLid = roles.egrPosition?.lid
        let egrActual = roles.egrPosition?.itemNumber
        let egrTarget = roles.egrTarget?.itemNumber
        let boostLid = roles.boostTarget?.lid
        let boostTargetItem = roles.boostTarget?.itemNumber
        let dpfLid = roles.dpfPressure?.lid
        let dpfPressureItem = roles.dpfPressure?.itemNumber
        let dpfTempItem = roles.dpfTemperature?.itemNumber
        let distanceLid = roles.distanceSinceRegeneration?.lid
        let distanceItem = roles.distanceSinceRegeneration?.itemNumber
        let injectorItems = Set(roles.injectorLearningItems ?? [])

        var targetLIDs = Set<String>()
        for lid in [railLid, egrLid, boostLid, dpfLid, distanceLid, roles.dpfTemperature?.lid] {
            if let lid { targetLIDs.insert(lid) }
        }

        var standard: [String: [(t: Int, v: Double)]] = [:]
        var framesByLID: [String: [Frame]] = [:]
        var injectorValues: [Int: [Double]] = [:]
        var currentFrame: Frame?
        var currentLID: String?

        func flush() {
            if let frame = currentFrame, let lid = currentLID {
                framesByLID[lid, default: []].append(frame)
            }
            currentFrame = nil
            currentLID = nil
        }

        let decoder = JSONDecoder()
        try forEachLine(at: directory.appendingPathComponent("samples.ndjson")) { line in
            guard let data = line.data(using: .utf8),
                  let sample = try? decoder.decode(SampleLine.self, from: data)
            else { return }

            if let pid = sample.pid {
                if ["04", "05", "0B", "0C", "0D", "10"].contains(pid) {
                    standard[pid, default: []].append((sample.elapsedMs, sample.value))
                }
                return
            }
            guard let lid = sample.lid else { return }
            if let item = sample.itemNumber, injectorItems.contains(item) {
                injectorValues[item, default: []].append(sample.value)
            }
            guard targetLIDs.contains(lid), let item = sample.itemNumber else { return }

            if currentLID == lid, var frame = currentFrame,
               sample.elapsedMs - frame.t <= 100 {
                frame.items[item] = sample.value
                currentFrame = frame
            } else {
                flush()
                currentLID = lid
                currentFrame = Frame(t: sample.elapsedMs, items: [item: sample.value])
            }
        }
        flush()

        let dpfTemperatures: [(t: Int, v: Double)] = (dpfLid.flatMap { framesByLID[$0] } ?? [])
            .compactMap { frame in
                guard let item = dpfTempItem, let temp = frame.items[item] else { return nil }
                return (frame.t, temp)
            }

        // Rail pressure error: both values come from the same response frame, so
        // they describe the same instant. The coolant gate keeps cold-start and
        // post-stop frames out, and an active regeneration is excluded.
        if let lid = railLid, let actual = railActual, let target = railTarget {
            let errors = (framesByLID[lid] ?? []).compactMap { frame -> Double? in
                guard let a = frame.items[actual], let t = frame.items[target],
                      let coolant = nearest(standard["05"] ?? [], frame.t), (80...95).contains(coolant)
                else { return nil }
                if let temp = nearest(dpfTemperatures, frame.t), temp >= 450 { return nil }
                return abs(a - t)
            }
            if let value = median(errors) {
                values[HealthIndicators.rail.id] = value
                counts[HealthIndicators.rail.id] = errors.count
            }
        }

        if let lid = egrLid, let actual = egrActual, let target = egrTarget {
            let errors = (framesByLID[lid] ?? []).compactMap { frame -> Double? in
                guard let a = frame.items[actual], let t = frame.items[target],
                      let coolant = nearest(standard["05"] ?? [], frame.t), (80...95).contains(coolant)
                else { return nil }
                if let temp = nearest(dpfTemperatures, frame.t), temp >= 450 { return nil }
                return abs(a - t)
            }
            if let value = median(errors) {
                values[HealthIndicators.egr.id] = value
                counts[HealthIndicators.egr.id] = errors.count
            }
        }

        // Boost tracking is the charge-air leak detector. The target is the
        // ECU's own demand, and the normal tracking error on this car is a few
        // kPa; a split hose shows a sustained deficit under load.
        if let lid = boostLid, let targetItem = boostTargetItem {
            let errors = (framesByLID[lid] ?? []).compactMap { frame -> Double? in
                guard let target = frame.items[targetItem],
                      let map = nearest(standard["0B"] ?? [], frame.t),
                      let rpm = nearest(standard["0C"] ?? [], frame.t),
                      let load = nearest(standard["04"] ?? [], frame.t),
                      let speed = nearest(standard["0D"] ?? [], frame.t),
                      let coolant = nearest(standard["05"] ?? [], frame.t),
                      coolant >= 70, (1_400...3_200).contains(rpm),
                      load >= 35, speed >= 40, target >= 140
                else { return nil }
                return target - map
            }
            if let value = median(errors) {
                values[HealthIndicators.boost.id] = value
                counts[HealthIndicators.boost.id] = errors.count
            }
        }

        // A reference-point Δp is only comparable when the exhaust flow is
        // similar; this is the condition ReferencePointDetector was written for.
        if let lid = dpfLid, let pressureItem = dpfPressureItem {
            let pressures = (framesByLID[lid] ?? []).compactMap { frame -> Double? in
                guard let dp = frame.items[pressureItem] else { return nil }
                if let item = dpfTempItem, let temp = frame.items[item], temp >= 450 { return nil }
                guard let rpm = nearest(standard["0C"] ?? [], frame.t), (1900...2100).contains(rpm),
                      let maf = nearest(standard["10"] ?? [], frame.t), (50...70).contains(maf)
                else { return nil }
                return dp
            }
            if let value = median(pressures) {
                values[HealthIndicators.dpfReference.id] = value
                counts[HealthIndicators.dpfReference.id] = pressures.count
            }
        }

        if !injectorItems.isEmpty {
            for item in injectorItems {
                guard let samples = injectorValues[item], !samples.isEmpty else { continue }
                let id = HealthIndicators.injector(item: item).id
                values[id] = median(samples)
                counts[id] = samples.count
            }
        }

        // Cold-start warm-up: a thermostat that opens early shows as a longer
        // time to reach 70 °C. A warm start has no warm-up to measure.
        if let coolant = standard["05"], let first = coolant.first, first.v < 50,
           let warm = coolant.first(where: { $0.v >= 70 }) {
            values[HealthIndicators.warmup.id] = Double(warm.t - first.t) / 1_000
            counts[HealthIndicators.warmup.id] = 1
        }

        let events = (try? eventLines(in: directory)) ?? []
        if let battery = events.last(where: {
            $0.type == "battery_test" && $0.details["startObserved"] == "true"
        }), let crank = Double(battery.details["crankMinimumVolts"] ?? "") {
            values[HealthIndicators.crank.id] = crank
            counts[HealthIndicators.crank.id] = 1
        }
        if let soot = events.last(where: { $0.type == "regen_ended" })
            .flatMap({ Double($0.details["sootAfterGL"] ?? "") }) {
            values[HealthIndicators.postRegenSoot.id] = soot
            counts[HealthIndicators.postRegenSoot.id] = 1
        }

        if let lid = distanceLid, let item = distanceItem,
           let regen = events.last(where: { $0.type == "regen_started" }) {
            let intervals = (framesByLID[lid] ?? []).compactMap { frame -> (Int, Double)? in
                guard let value = frame.items[item] else { return nil }
                return (frame.t, value)
            }
            // The counter is reset by the regeneration, so use the last value at
            // or before the event, not the first one after it.
            if let value = nearestBefore(intervals, regen.elapsedMs, tolerance: 600_000) {
                values[HealthIndicators.regenInterval.id] = value
                counts[HealthIndicators.regenInterval.id] = 1
            }
        }

        return SessionHealth(
            sessionID: sessionID,
            startedAt: startedAt,
            values: values,
            counts: counts)
    }

    // MARK: - Parsing

    private struct SampleLine: Decodable {
        let elapsedMs: Int
        let pid: String?
        let lid: String?
        let itemNumber: Int?
        let value: Double
    }

    private struct Frame {
        let t: Int
        var items: [Int: Double]
    }

    private struct EventLine {
        let elapsedMs: Int
        let type: String
        let details: [String: String]
    }

    private static func startTime(in directory: URL) -> String? {
        struct Manifest: Decodable { let startedAt: String? }
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json")),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data)
        else { return nil }
        return manifest.startedAt
    }

    private static func eventLines(in directory: URL) throws -> [EventLine] {
        let decoder = JSONDecoder()
        var out: [EventLine] = []
        try forEachLine(at: directory.appendingPathComponent("events.ndjson")) { line in
            struct RawEvent: Decodable {
                let elapsedMs: Int
                let type: String
                let details: [String: String]?
            }
            guard let data = line.data(using: .utf8),
                  let event = try? decoder.decode(RawEvent.self, from: data)
            else { return }
            out.append(EventLine(
                elapsedMs: event.elapsedMs,
                type: event.type,
                details: event.details ?? [:]))
        }
        return out
    }

    private static func forEachLine(at url: URL, _ body: (String) -> Void) throws {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return }
        for line in text.split(separator: "\n") {
            if !line.isEmpty { body(String(line)) }
        }
    }

    // MARK: - Statistics

    private static func median(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 0
            ? (sorted[middle - 1] + sorted[middle]) / 2
            : sorted[middle]
    }

    private static func nearest(_ series: [(t: Int, v: Double)], _ time: Int, tolerance: Int = 3_000) -> Double? {
        guard !series.isEmpty else { return nil }
        var low = 0
        var high = series.count - 1
        while low <= high {
            let mid = (low + high) / 2
            if series[mid].t < time { low = mid + 1 } else { high = mid - 1 }
        }
        var best: (distance: Int, value: Double)?
        for index in [low - 1, low] where series.indices.contains(index) {
            let distance = abs(series[index].t - time)
            if best == nil || distance < best!.distance {
                best = (distance, series[index].v)
            }
        }
        guard let best, best.distance <= tolerance else { return nil }
        return best.value
    }

    private static func nearestBefore(_ series: [(Int, Double)], _ time: Int, tolerance: Int) -> Double? {
        guard !series.isEmpty else { return nil }
        var best: (t: Int, v: Double)?
        for entry in series where entry.0 <= time + 1_000 {
            if best == nil || entry.0 > best!.t { best = (entry.0, entry.1) }
        }
        guard let best, time - best.t <= tolerance else { return nil }
        return best.v
    }
}

/// The per-profile history used to decide whether the latest session is normal.
///
/// A health claim is a change, so it needs a baseline: the median of previous
/// sessions and a robust scale (MAD). Median/MAD rather than mean/standard
/// deviation because one bad session must not move the reference.
public struct HealthBaseline {

    public static let minimumBaseline = 5

    public private(set) var sessions: [SessionHealth]
    public let maxSessions: Int

    public init(sessions: [SessionHealth] = [], maxSessions: Int = 30) {
        self.maxSessions = maxSessions
        self.sessions = []
        for session in sessions.sorted(by: Self.order) {
            add(session)
        }
    }

    public mutating func add(_ health: SessionHealth) {
        sessions.removeAll { $0.sessionID == health.sessionID }
        sessions.append(health)
        sessions.sort(by: Self.order)
        if sessions.count > maxSessions {
            sessions.removeFirst(sessions.count - maxSessions)
        }
    }

    private static func order(_ lhs: SessionHealth, _ rhs: SessionHealth) -> Bool {
        (lhs.startedAt ?? lhs.sessionID) < (rhs.startedAt ?? rhs.sessionID)
    }

    public func evaluation(for indicator: HealthIndicator, current: SessionHealth) -> HealthEvaluation? {
        guard let value = current.values[indicator.id] else { return nil }
        let prior = sessions
            .filter { $0.sessionID != current.sessionID }
            .compactMap { $0.values[indicator.id] }
        return evaluate(
            indicator: indicator,
            value: value,
            prior: prior,
            observedAt: current.startedAt)
    }

    /// The most recent value for each indicator, compared with the sessions
    /// before it. A drive without a regeneration still has a DPF state from the
    /// last one, so that row must not disappear just because this session did
    /// not burn soot; its observation date is carried so the age is visible.
    public func latestEvaluations(for indicators: [HealthIndicator]) -> [HealthEvaluation] {
        indicators.compactMap { indicator in
            for index in sessions.indices.reversed() {
                let current = sessions[index]
                guard let value = current.values[indicator.id] else { continue }
                let prior = sessions[..<index].compactMap { $0.values[indicator.id] }
                return evaluate(
                    indicator: indicator,
                    value: value,
                    prior: prior,
                    observedAt: current.startedAt)
            }
            return nil
        }
    }

    public func evaluations(for indicators: [HealthIndicator], current: SessionHealth) -> [HealthEvaluation] {
        indicators.compactMap { evaluation(for: $0, current: current) }
    }

    private func evaluate(
        indicator: HealthIndicator,
        value: Double,
        prior: [Double],
        observedAt: String?
    ) -> HealthEvaluation {
        guard prior.count >= Self.minimumBaseline else {
            return HealthEvaluation(
                indicator: indicator,
                current: value,
                median: nil,
                mad: nil,
                baselineCount: prior.count,
                status: .learning,
                delta: nil,
                observedAt: observedAt)
        }

        let center = Self.median(prior)
        let spread = Self.median(prior.map { abs($0 - center) })
        // A perfectly constant baseline has zero MAD; a real change must still
        // exceed the indicator's floor, and the tiny scale keeps z finite.
        let scale = max(1.4826 * spread, 1e-9)
        let delta = value - center
        let z = abs(delta) / scale

        var status: HealthStatus = .ok
        let significant = abs(delta) >= indicator.minimumChange && z >= 2.5
        if significant { status = .watch }

        if significant, z >= 3.0 {
            let recent = prior.suffix(2)
            let sameDirection = recent.allSatisfy { previous in
                let previousDelta = previous - center
                return previousDelta * delta > 0 && abs(previousDelta) / scale >= 2.5
            }
            if sameDirection { status = .alert }
        }

        return HealthEvaluation(
            indicator: indicator,
            current: value,
            median: center,
            mad: spread,
            baselineCount: prior.count,
            status: status,
            delta: delta,
            observedAt: observedAt)
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count % 2 == 0
            ? (sorted[middle - 1] + sorted[middle]) / 2
            : sorted[middle]
    }
}

public struct HealthEvaluation: Equatable, Identifiable, Sendable {
    public let indicator: HealthIndicator
    public let current: Double
    public let median: Double?
    public let mad: Double?
    public let baselineCount: Int
    public let status: HealthStatus
    public let delta: Double?
    /// When the underlying value was recorded, for freshness.
    public let observedAt: String?

    public var id: String { indicator.id }
}
