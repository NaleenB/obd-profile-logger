import XCTest
@testable import OBDCore

final class CoveragePlanTests: XCTestCase {

    func testStandardCoverageIsAdvertisedMinusPolledAndBitmapIDs() {
        let plan = CoveragePlan(
            advertisedPIDs: [0x04, 0x01, 0x20, 0x1F, 0x40, 0x31],
            polledPIDs: [0x04],
            profileLIDs: [])
        XCTAssertEqual(
            plan.standardItems.map(\.id),
            [0x01, 0x1F, 0x31],
            "bitmap identifiers are answers about the car, not data"
        )
        XCTAssertTrue(plan.manufacturerItems.isEmpty,
                      "with no decoded blocks there is no outside-the-profile to ask about")
    }

    func testManufacturerCoverageExcludesEveryProfileBlock() {
        let plan = CoveragePlan(
            advertisedPIDs: [],
            polledPIDs: [],
            profileLIDs: [0x11, 0x12, 0xC0])
        XCTAssertEqual(plan.manufacturerItems.count, 256 - 3)
        XCTAssertFalse(plan.manufacturerItems.contains { [0x11, 0x12, 0xC0].contains($0.id) })
        XCTAssertTrue(plan.manufacturerItems.contains { $0.id == 0x71 })
    }

    func testCommandUsesTheServiceItBelongsTo() {
        XCTAssertEqual(CoveragePlan.Item(kind: .standard, id: 0x1F).command, "011F")
        XCTAssertEqual(CoveragePlan.Item(kind: .manufacturer, id: 0x71).command, "2171")
        XCTAssertEqual(CoveragePlan.Item(kind: .manufacturer, id: 0x71).key, "manufacturer:71")
    }

    func testFirstPassAsksEveryItemExactlyOnce() {
        let plan = CoveragePlan(
            advertisedPIDs: [0x01, 0x1F],
            polledPIDs: [],
            profileLIDs: [])
        var cursor = CoverageCursor(plan: plan)
        var seen: [CoveragePlan.Item] = []
        for _ in plan.items.indices {
            guard let item = cursor.next() else {
                return XCTFail("the first pass ended early")
            }
            seen.append(item)
            cursor.record(item, outcome: .answered)
        }
        XCTAssertEqual(seen, plan.items)
        XCTAssertFalse(cursor.firstPassComplete, "completion is observable on the next request")
        // Asking again starts the revisit rotation instead of ending coverage.
        XCTAssertEqual(cursor.next(), plan.items.first)
        XCTAssertTrue(cursor.firstPassComplete)
    }

    func testOnlyAnsweredItemsAreRevisited() {
        let plan = CoveragePlan(
            advertisedPIDs: [0x01, 0x1F, 0x31],
            polledPIDs: [],
            profileLIDs: [])
        var cursor = CoverageCursor(plan: plan)

        // First pass: answer only 0x1F, reject 0x01, leave 0x31 silent.
        for _ in plan.items.indices {
            guard let item = cursor.next() else { return XCTFail("first pass ended early") }
            switch item.id {
            case 0x01: cursor.record(item, outcome: .rejected)
            case 0x1F: cursor.record(item, outcome: .answered)
            default: cursor.record(item, outcome: .noReply)
            }
        }
        XCTAssertEqual(cursor.answeredIDs, ["standard:1F"])
        XCTAssertEqual(cursor.rejectedIDs, ["standard:01"])

        // The rotation must contain the answer and nothing that refused or
        // stayed silent.
        XCTAssertEqual(cursor.next()?.id, 0x1F)
        XCTAssertEqual(cursor.next()?.id, 0x1F)
    }

    func testEmptyPlanTerminatesImmediately() {
        var cursor = CoverageCursor(plan: CoveragePlan(
            advertisedPIDs: [], polledPIDs: [], profileLIDs: []))
        XCTAssertNil(cursor.next())
        XCTAssertTrue(cursor.firstPassComplete)
    }

    /// The 2016 Outlander's real numbers, so a profile or discovery regression
    /// shows up as a changed plan rather than silently asking the wrong set.
    func testOutlanderCoverageMatchesTheProbeCapture() {
        let advertised: Set<UInt8> = [
            0x01, 0x04, 0x05, 0x0B, 0x0C, 0x0D, 0x0F, 0x10, 0x11, 0x1C,
            0x1F, 0x20, 0x21, 0x23, 0x2C, 0x2D, 0x30, 0x31, 0x33, 0x3C,
            0x40, 0x42, 0x45, 0x49, 0x4A, 0x4C, 0x4D, 0x4E
        ]
        let polled: Set<UInt8> = [0x01, 0x04, 0x05, 0x0B, 0x0C, 0x0D, 0x0F, 0x10, 0x23, 0x33, 0x42]
        let plan = CoveragePlan(
            advertisedPIDs: advertised,
            polledPIDs: polled,
            profileLIDs: [0x11, 0x12])

        XCTAssertEqual(
            plan.standardItems.map(\.id),
            [0x11, 0x1C, 0x1F, 0x21, 0x2C, 0x2D, 0x30, 0x31, 0x3C, 0x45, 0x49, 0x4A, 0x4C, 0x4D, 0x4E],
            "15 advertised data PIDs are neither polled nor read by the DTC scan; the two bitmap IDs are not data")
        XCTAssertFalse(plan.manufacturerItems.contains { [0x11, 0x12].contains($0.id) })
    }
}
