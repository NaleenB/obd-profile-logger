import XCTest
@testable import OBDCore

final class HealthExtractorTests: XCTestCase {

    private func shippedProfile() throws -> VehicleProfile {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("profiles/mitsubishi/outlander-2016-4n14.json")
        return try VehicleProfileLoader.load(from: url)
    }

    private func makeSession() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("health-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        try #"{"startedAt":"2026-12-11T00:56:36.500Z"}"#
            .write(to: directory.appendingPathComponent("manifest.json"), atomically: true, encoding: .utf8)

        let samples = """
        {"elapsedMs":1000,"wallTime":"2026-12-11T00:56:37Z","pid":"05","name":"Coolant","value":90,"unit":"degC"}
        {"elapsedMs":1000,"wallTime":"2026-12-11T00:56:37Z","pid":"0C","name":"RPM","value":2000,"unit":"rpm"}
        {"elapsedMs":1000,"wallTime":"2026-12-11T00:56:37Z","pid":"10","name":"MAF","value":60,"unit":"g/s"}
        {"elapsedMs":1000,"wallTime":"2026-12-11T00:56:37Z","pid":"0B","name":"MAP","value":160,"unit":"kPa"}
        {"elapsedMs":1000,"wallTime":"2026-12-11T00:56:37Z","pid":"04","name":"Load","value":50,"unit":"%"}
        {"elapsedMs":1000,"wallTime":"2026-12-11T00:56:37Z","pid":"0D","name":"Speed","value":80,"unit":"km/h"}
        {"elapsedMs":1000,"service":"21","lid":"4C","itemNumber":63,"name":"Rail","value":100.0}
        {"elapsedMs":1001,"service":"21","lid":"4C","itemNumber":64,"name":"Rail target","value":102.0}
        {"elapsedMs":1000,"service":"21","lid":"47","itemNumber":16,"name":"EGR","value":30.0}
        {"elapsedMs":1001,"service":"21","lid":"47","itemNumber":17,"name":"EGR target","value":30.5}
        {"elapsedMs":1000,"service":"21","lid":"4F","itemNumber":217,"name":"Boost target","value":190}
        {"elapsedMs":1001,"service":"21","lid":"4F","itemNumber":142,"name":"VGT duty","value":50}
        {"elapsedMs":1000,"service":"21","lid":"10","itemNumber":119,"name":"DPF temp","value":300}
        {"elapsedMs":1001,"service":"21","lid":"10","itemNumber":120,"name":"DPF dp","value":6.0}
        {"elapsedMs":500000,"service":"21","lid":"11","itemNumber":154,"name":"Distance","value":750}
        {"elapsedMs":500000,"service":"21","lid":"B0","itemNumber":78,"name":"Injector","value":-0.012}
        """
        try samples.write(to: directory.appendingPathComponent("samples.ndjson"), atomically: true, encoding: .utf8)

        let events = """
        {"elapsedMs":500000,"wallTime":"2026-12-11T02:30:00Z","type":"regen_started","details":{"odometerKm":"80823"}}
        {"elapsedMs":600000,"wallTime":"2026-12-11T02:40:00Z","type":"regen_ended","details":{"sootAfterGL":"1.50"}}
        """
        try events.write(to: directory.appendingPathComponent("events.ndjson"), atomically: true, encoding: .utf8)
        return directory
    }

    func testExtractorPairsValuesFromTheSameFrameAndGatesByCondition() throws {
        let directory = try makeSession()
        defer { try? FileManager.default.removeItem(at: directory) }
        let health = try SessionHealthExtractor.extract(directory: directory, profile: try shippedProfile())

        XCTAssertEqual(health.values[HealthIndicators.rail.id] ?? 0, 2.0, accuracy: 0.001)
        XCTAssertEqual(health.values[HealthIndicators.egr.id] ?? 0, 0.5, accuracy: 0.001)
        XCTAssertEqual(health.values[HealthIndicators.dpfReference.id] ?? 0, 6.0, accuracy: 0.001)
        XCTAssertEqual(health.values[HealthIndicators.boost.id] ?? 0, 30, accuracy: 0.001)
        XCTAssertEqual(health.values[HealthIndicators.injector(item: 78).id] ?? 0, -0.012, accuracy: 0.0001)
        XCTAssertEqual(health.values[HealthIndicators.postRegenSoot.id] ?? 0, 1.5, accuracy: 0.001)
        XCTAssertEqual(health.values[HealthIndicators.regenInterval.id] ?? 0, 750, accuracy: 0.001)
    }

    func testExtractorOmitsIndicatorsWhoseConditionNeverHeld() throws {
        let directory = try makeSession()
        defer { try? FileManager.default.removeItem(at: directory) }
        // Remove the coolant samples, so the rail and EGR gates have nothing to
        // prove warm operation and must produce no value rather than a guess.
        let samplesURL = directory.appendingPathComponent("samples.ndjson")
        var text = try String(contentsOf: samplesURL, encoding: .utf8)
        text = text.split(separator: "\n")
            .filter { !$0.contains("\"pid\":\"05\"") }
            .joined(separator: "\n")
        try text.write(to: samplesURL, atomically: true, encoding: .utf8)

        let health = try SessionHealthExtractor.extract(directory: directory, profile: try shippedProfile())
        XCTAssertNil(health.values[HealthIndicators.rail.id])
        XCTAssertNil(health.values[HealthIndicators.egr.id])
    }
}

final class HealthBaselineTests: XCTestCase {

    private func session(_ index: Int, rail: Double) -> SessionHealth {
        SessionHealth(
            sessionID: "202612\(String(format: "%02d", index))-120000-AAAA",
            startedAt: String(format: "2026-12-%02dT02:00:00Z", index),
            values: [HealthIndicators.rail.id: rail],
            counts: [HealthIndicators.rail.id: 20])
    }

    private func baseline(_ values: [Double]) -> HealthBaseline {
        var baseline = HealthBaseline()
        for (index, value) in values.enumerated() {
            baseline.add(session(index + 1, rail: value))
        }
        return baseline
    }

    func testLearningUntilFiveSessions() {
        let baseline = baseline([2.0, 2.1, 1.9])
        let evaluation = try! XCTUnwrap(
            baseline.evaluation(for: HealthIndicators.rail, current: session(4, rail: 2.0)))
        XCTAssertEqual(evaluation.status, .learning)
        XCTAssertEqual(evaluation.baselineCount, 3)
    }

    func testSmallChangeIsNotASignal() {
        let baseline = baseline([2.0, 2.0, 2.0, 2.0, 2.0])
        let evaluation = try! XCTUnwrap(
            baseline.evaluation(for: HealthIndicators.rail, current: session(6, rail: 2.5)))
        XCTAssertEqual(evaluation.status, .ok, "below the indicator's 1 MPa floor")
    }

    func testOneShiftedSessionIsWatchNotAlert() {
        let baseline = baseline([2.0, 2.0, 2.0, 2.0, 2.0])
        let evaluation = try! XCTUnwrap(
            baseline.evaluation(for: HealthIndicators.rail, current: session(6, rail: 4.0)))
        XCTAssertEqual(evaluation.status, .watch)
    }

    func testThreeConsecutiveShiftedSessionsAlert() {
        var baseline = baseline([2.0, 2.0, 2.0, 2.0, 2.0])
        baseline.add(session(6, rail: 4.0))
        baseline.add(session(7, rail: 4.0))
        let evaluation = try! XCTUnwrap(
            baseline.evaluation(for: HealthIndicators.rail, current: session(8, rail: 4.0)))
        XCTAssertEqual(evaluation.status, .alert)
        XCTAssertEqual(evaluation.median ?? 0, 2.0, accuracy: 0.001)
    }

    func testTheCurrentSessionIsNotPartOfItsOwnBaseline() {
        var baseline = baseline([2.0, 2.0, 2.0, 2.0, 2.0])
        baseline.add(session(6, rail: 4.0))
        let evaluation = try! XCTUnwrap(
            baseline.evaluation(for: HealthIndicators.rail, current: session(6, rail: 4.0)))
        XCTAssertEqual(evaluation.baselineCount, 5)
        XCTAssertEqual(evaluation.status, .watch)
    }

    func testMissingIndicatorProducesNoEvaluation() {
        let baseline = baseline([2.0, 2.0, 2.0, 2.0, 2.0])
        let evaluation = baseline.evaluation(
            for: HealthIndicators.rail,
            current: SessionHealth(sessionID: "x", startedAt: nil, values: [:]))
        XCTAssertNil(evaluation)
    }

    func testShippedProfileOffersOnlyTheIndicatorsItCanSupply() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("profiles/mitsubishi/outlander-2016-4n14.json")
        let profile = try VehicleProfileLoader.load(from: url)
        let indicators = HealthIndicators.forProfile(profile)
        let ids = Set(indicators.map(\.id))
        XCTAssertTrue(ids.contains(HealthIndicators.rail.id))
        XCTAssertTrue(ids.contains(HealthIndicators.egr.id))
        XCTAssertTrue(ids.contains(HealthIndicators.boost.id))
        XCTAssertTrue(ids.contains(HealthIndicators.warmup.id))
        XCTAssertTrue(ids.contains(HealthIndicators.crank.id))
        XCTAssertTrue(ids.contains(HealthIndicators.dpfReference.id))
        XCTAssertTrue(ids.contains(HealthIndicators.postRegenSoot.id))
        XCTAssertTrue(ids.contains(HealthIndicators.regenInterval.id))
        XCTAssertEqual(indicators.filter { $0.kind == .injectorCell }.count, 20)
    }
}
