import XCTest
@testable import OBDCore

final class DPFReminderTests: XCTestCase {

    func testNinetyPercentOfTheDistanceThresholdIsDue() {
        XCTAssertTrue(DPFReminder.isDue(value: 675, threshold: 750))
        XCTAssertTrue(DPFReminder.isDue(value: 700, threshold: 750))
        XCTAssertFalse(DPFReminder.isDue(value: 674, threshold: 750))
    }

    func testSootThresholdUsesTheSameFraction() {
        XCTAssertTrue(DPFReminder.isDue(value: 8.4, threshold: 9.3))
        XCTAssertFalse(DPFReminder.isDue(value: 8.3, threshold: 9.3))
    }

    func testMissingOrInvalidValuesNeverNotify() {
        XCTAssertFalse(DPFReminder.isDue(value: nil, threshold: 750))
        XCTAssertFalse(DPFReminder.isDue(value: 700, threshold: nil))
        XCTAssertFalse(DPFReminder.isDue(value: 700, threshold: 0))
        XCTAssertFalse(DPFReminder.isDue(value: .nan, threshold: 750))
    }

    /// A profile without the roles produces no advisory at all; the policy must
    /// not invent a threshold.
    func testProfileWithoutRolesHasNoThresholds() throws {
        let json = """
        {"schemaVersion":1,"id":"generic","manufacturer":"Generic","model":"Car",
         "year":2020,"engine":"any","service":{"readByLocalIdentifier":"21"},
         "blocks":[]}
        """
        let profile = try JSONDecoder().decode(VehicleProfile.self, from: Data(json.utf8))
        XCTAssertNil(profile.roles?.distanceSinceRegeneration)
        XCTAssertNil(profile.roles?.regenerationDistanceThreshold)
        XCTAssertNil(profile.roles?.sootThreshold)
    }
}
