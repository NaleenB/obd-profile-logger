import XCTest
@testable import OBDCore

final class SustainedThresholdTests: XCTestCase {

    func testSustainedAboveAlertsOnlyAfterTheDuration() {
        var detector = SustainedThreshold(threshold: 105, above: true, duration: 5, cooldown: 600)
        let start = Date()
        XCTAssertFalse(detector.ingest(110, at: start))
        XCTAssertFalse(detector.ingest(110, at: start.addingTimeInterval(4.9)))
        XCTAssertTrue(detector.ingest(110, at: start.addingTimeInterval(5.1)))
    }

    func testADipResetsTheClock() {
        var detector = SustainedThreshold(threshold: 105, above: true, duration: 5, cooldown: 600)
        let start = Date()
        XCTAssertFalse(detector.ingest(110, at: start))
        XCTAssertFalse(detector.ingest(110, at: start.addingTimeInterval(3)))
        _ = detector.ingest(95, at: start.addingTimeInterval(4))
        XCTAssertFalse(detector.ingest(110, at: start.addingTimeInterval(5)))
        XCTAssertFalse(detector.ingest(110, at: start.addingTimeInterval(9)))
        XCTAssertTrue(detector.ingest(110, at: start.addingTimeInterval(10)))
    }

    func testLowSideWorksAndCooldownSuppresses() {
        var detector = SustainedThreshold(threshold: 12.0, above: false, duration: 2, cooldown: 600)
        let start = Date()
        XCTAssertFalse(detector.ingest(11.9, at: start))
        XCTAssertFalse(detector.ingest(11.9, at: start.addingTimeInterval(1)))
        XCTAssertTrue(detector.ingest(11.9, at: start.addingTimeInterval(2)))
        XCTAssertFalse(detector.ingest(11.9, at: start.addingTimeInterval(3)),
                       "inside the cooldown")
    }
}

final class TrackingDeviationDetectorTests: XCTestCase {

    private func sample(_ detector: inout TrackingDeviationDetector,
                        _ values: [(actual: Double, target: Double)],
                        from start: Date) -> TrackingDeviationDetector.Alert? {
        var alert: TrackingDeviationDetector.Alert?
        for (index, value) in values.enumerated() {
            if let result = detector.ingest(
                actual: value.actual,
                target: value.target,
                at: start.addingTimeInterval(Double(index) * 120)) {
                alert = result
            }
        }
        return alert
    }

    func testThreeConsecutiveLowFramesAlert() {
        var detector = TrackingDeviationDetector(direction: .low, minimumError: 15)
        let alert = sample(&detector, [(80, 120), (78, 122), (75, 125)], from: Date())
        XCTAssertNotNil(alert)
        XCTAssertEqual(alert?.error ?? 0, 50, accuracy: 1)
    }

    func testANormalFrameResetsThePersistence() {
        var detector = TrackingDeviationDetector(direction: .low, minimumError: 15)
        let start = Date()
        XCTAssertNil(detector.ingest(actual: 80, target: 120, at: start))
        XCTAssertNil(detector.ingest(actual: 80, target: 120, at: start.addingTimeInterval(120)))
        XCTAssertNil(detector.ingest(actual: 118, target: 120, at: start.addingTimeInterval(240)))
        XCTAssertNil(detector.ingest(actual: 80, target: 120, at: start.addingTimeInterval(360)))
        XCTAssertNil(detector.ingest(actual: 80, target: 120, at: start.addingTimeInterval(480)))
    }

    func testEitherDirectionCatchesAnOverTargetValue() {
        var detector = TrackingDeviationDetector(direction: .either, minimumError: 10)
        let alert = sample(&detector, [(60, 40), (62, 40), (63, 40)], from: Date())
        XCTAssertNotNil(alert)
        XCTAssertLessThan(alert?.error ?? 0, 0, "measured above target")
    }

    func testCooldownSuppressesRepeatAlerts() {
        var detector = TrackingDeviationDetector(direction: .low, minimumError: 15)
        let start = Date()
        XCTAssertNotNil(sample(&detector, [(80, 120), (80, 120), (80, 120)], from: start))
        XCTAssertNil(sample(&detector, [(80, 120), (80, 120), (80, 120)],
                            from: start.addingTimeInterval(300)),
                     "inside the 30-minute cooldown")
    }
}
