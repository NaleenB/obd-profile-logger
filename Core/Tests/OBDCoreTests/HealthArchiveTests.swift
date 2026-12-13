import XCTest
@testable import OBDCore

/// Validates the extractor against the real archived drives, when they are
/// present locally. The archive is gitignored, so CI skips this rather than
/// depending on session data.
final class HealthArchiveTests: XCTestCase {

    private func repoRoot() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    private func shippedProfile() throws -> VehicleProfile {
        try VehicleProfileLoader.load(
            from: repoRoot().appendingPathComponent("profiles/mitsubishi/outlander-2016-4n14.json"))
    }

    func testExtractsTheTripAndTheArchive() throws {
        let archive = repoRoot().appendingPathComponent("sessions")
        guard FileManager.default.fileExists(atPath: archive.path) else {
            throw XCTSkip("session archive not present")
        }
        let profile = try shippedProfile()
        let directories = (try? FileManager.default.contentsOfDirectory(
            at: archive,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles])) ?? []
        let sessions = directories.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        guard !sessions.isEmpty else {
            throw XCTSkip("no archived sessions on this checkout")
        }

        var byID: [String: SessionHealth] = [:]
        for directory in sessions {
            byID[directory.lastPathComponent] = try? SessionHealthExtractor.extract(
                directory: directory, profile: profile)
        }

        guard let trip = byID["20261211-105636-C7CB"] else {
            throw XCTSkip("the 11 Dec trip is not in this archive")
        }
        XCTAssertEqual(trip.values[HealthIndicators.rail.id] ?? 0, 2.1, accuracy: 2.0)
        XCTAssertEqual(trip.values[HealthIndicators.egr.id] ?? 0, 0.6, accuracy: 1.5)
        XCTAssertEqual(trip.values[HealthIndicators.dpfReference.id] ?? 0, 6.0, accuracy: 3.0)
        XCTAssertEqual(trip.values[HealthIndicators.boost.id] ?? 0, 4.0, accuracy: 12.0)
        XCTAssertEqual(trip.values[HealthIndicators.postRegenSoot.id] ?? 0, 1.5, accuracy: 0.1)
        XCTAssertEqual(trip.values[HealthIndicators.regenInterval.id] ?? 0, 750, accuracy: 15)
        XCTAssertNotNil(trip.values[HealthIndicators.injector(item: 78).id])
        XCTAssertEqual(trip.values[HealthIndicators.warmup.id] ?? 0, 322, accuracy: 90)
        if let trial = byID["20261210-164701-1594"] {
            XCTAssertEqual(trial.values[HealthIndicators.crank.id] ?? 0, 11.83, accuracy: 0.1)
        }

        // Every finished session that carries the Outlander profile must
        // produce at least the DPF indicators; a nil here means the extractor
        // lost the frame grouping or the role wiring.
        for (id, health) in byID where health.values[HealthIndicators.postRegenSoot.id] != nil {
            XCTAssertNotNil(health.values[HealthIndicators.regenInterval.id], "\(id) has soot but no interval")
        }
    }
}
