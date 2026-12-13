import XCTest
@testable import OBDCore

final class BoostLeakDetectorTests: XCTestCase {

    private func feed(
        _ detector: inout BoostLeakDetector,
        seconds: TimeInterval,
        actual: Double,
        target: Double,
        from start: Date
    ) -> BoostLeakDetector.Alert? {
        var last: BoostLeakDetector.Alert?
        var time = start
        while time.timeIntervalSince(start) <= seconds {
            if let alert = detector.ingest(
                actualKPa: actual,
                targetKPa: target,
                rpm: 2_000,
                load: 60,
                speed: 90,
                coolant: 90,
                at: time) {
                last = alert
            }
            time = time.addingTimeInterval(1)
        }
        return last
    }

    func testNormalTrackingDoesNotAlert() {
        var detector = BoostLeakDetector()
        XCTAssertNil(feed(&detector, seconds: 20, actual: 176, target: 180, from: Date()))
    }

    func testSustainedShortfallAlertsWithTheDeficit() {
        var detector = BoostLeakDetector()
        let alert = feed(&detector, seconds: 15, actual: 130, target: 180, from: Date())
        XCTAssertNotNil(alert)
        XCTAssertEqual(alert?.errorKPa ?? 0, 50, accuracy: 1)
    }

    /// A gear change or a tip-in can lose boost for a second or two; the median
    /// over the window must not turn that into a diagnosis.
    func testBriefDipDoesNotAlert() {
        var detector = BoostLeakDetector()
        var time = Date()
        for _ in 0..<3 {
            _ = detector.ingest(actualKPa: 120, targetKPa: 180, rpm: 2_000,
                                load: 60, speed: 90, coolant: 90, at: time)
            time = time.addingTimeInterval(1)
        }
        var alert: BoostLeakDetector.Alert?
        for _ in 0..<15 {
            if let result = detector.ingest(actualKPa: 176, targetKPa: 180, rpm: 2_000,
                                            load: 60, speed: 90, coolant: 90, at: time) {
                alert = result
            }
            time = time.addingTimeInterval(1)
        }
        XCTAssertNil(alert)
    }

    func testColdOrUnloadedEngineIsIgnored() {
        var unloaded = BoostLeakDetector()
        var time = Date()
        for _ in 0..<15 {
            XCTAssertNil(unloaded.ingest(actualKPa: 120, targetKPa: 180, rpm: 2_000,
                                         load: 20, speed: 90, coolant: 90, at: time))
            time = time.addingTimeInterval(1)
        }

        var cold = BoostLeakDetector()
        time = Date()
        for _ in 0..<15 {
            XCTAssertNil(cold.ingest(actualKPa: 120, targetKPa: 180, rpm: 2_000,
                                     load: 60, speed: 90, coolant: 50, at: time))
            time = time.addingTimeInterval(1)
        }
    }

    func testCooldownSuppressesRepeatAlerts() {
        var detector = BoostLeakDetector()
        let start = Date()
        XCTAssertNotNil(feed(&detector, seconds: 15, actual: 130, target: 180, from: start))
        XCTAssertNil(feed(&detector, seconds: 15, actual: 130, target: 180,
                          from: start.addingTimeInterval(60)),
                     "the second window is inside the ten-minute cooldown")
    }
}
