import Foundation
import Observation
import OBDCore

/// Builds the engine-health view from the session archive.
///
/// Everything is derived from finished sessions, not from the live model: a
/// health claim must survive a reconnect and be reproducible from the file, and
/// the archive is the only place with enough history to know what normal is.
@MainActor
@Observable
final class HealthStore {

    private(set) var evaluations: [HealthEvaluation] = []
    private(set) var sessionCount = 0
    private(set) var lastSessionAt: String?
    private(set) var isScanning = false
    var message: String?

    func refresh() async {
        guard !isScanning else { return }
        isScanning = true
        message = nil
        let result = await Task.detached(priority: .utility) {
            HealthScan.run()
        }.value
        evaluations = result.evaluations
        sessionCount = result.sessionCount
        lastSessionAt = result.lastSessionAt
        isScanning = false
        if let failure = result.message { message = failure }
        notifyIfNeeded(result)
    }

    private func notifyIfNeeded(_ result: HealthScan.Result) {
        guard let sessionID = result.lastSessionID else { return }
        // Only a change observed in the latest drive is worth a notification;
        // an older DPF value re-evaluated against a newer baseline is not news.
        let alerts = result.evaluations.filter {
            $0.status == .alert && $0.observedAt == result.lastSessionAt
        }
        guard !alerts.isEmpty else { return }
        let key = "healthAlertSession"
        guard UserDefaults.standard.string(forKey: key) != sessionID else { return }
        UserDefaults.standard.set(sessionID, forKey: key)

        let injectors = alerts.filter { $0.indicator.kind == .injectorCell }
        var parts: [String] = []
        if let worst = injectors.max(by: { abs($0.delta ?? 0) < abs($1.delta ?? 0) }) {
            parts.append("injector learning \(Self.describe(worst))")
        }
        for evaluation in alerts where evaluation.indicator.kind != .injectorCell {
            if parts.count >= 3 { break }
            parts.append("\(evaluation.indicator.name) \(Self.describe(evaluation))")
        }
        RegenNotifier.shared.healthAlert(
            title: "Engine health: \(alerts.count) indicator\(alerts.count == 1 ? "" : "s") shifted",
            body: parts.joined(separator: " · ")
                + " — open OBDLogger → Health for the baseline.")
    }

    private static func describe(_ evaluation: HealthEvaluation) -> String {
        let value = String(format: evaluation.indicator.unit == "ms" ? "%.4f" : "%.1f", evaluation.current)
        let change = evaluation.delta.map { String(format: $0 >= 0 ? "+%.2f" : "%.2f", $0) } ?? "?"
        return "\(value) \(evaluation.indicator.unit) (\(change))"
    }
}

/// The detached half: reads manifests, extracts new sessions, caches the vector
/// per session, then evaluates the latest against the earlier ones.
private enum HealthScan {

    struct Result: Sendable {
        let evaluations: [HealthEvaluation]
        let sessionCount: Int
        let lastSessionAt: String?
        let lastSessionID: String?
        let message: String?
    }

    private struct Manifest: Decodable {
        let startedAt: String?
        let finishedAt: String?
        let vehicleProfileID: String?
    }

    private struct Info {
        let id: String
        let startedAt: String?
        let profileID: String?
        let directory: URL
    }

    private struct CacheFile: Codable {
        var version: Int
        var sessions: [SessionHealth]
    }

    private static let cacheVersion = 1

    static func run() -> Result {
        let cacheURL = cacheLocation()
        var cache = loadCache(cacheURL)

        let directories = SessionStore.sessions()
        var infos: [Info] = []
        for directory in directories {
            guard let manifest = readManifest(directory),
                  manifest.finishedAt != nil
            else { continue }
            infos.append(Info(
                id: directory.lastPathComponent,
                startedAt: manifest.startedAt,
                profileID: manifest.vehicleProfileID,
                directory: directory))
        }
        infos.sort { ($0.startedAt ?? $0.id) < ($1.startedAt ?? $1.id) }

        let finishedIDs = Set(infos.map(\.id))
        cache = cache.filter { finishedIDs.contains($0.key) }

        for info in infos where cache[info.id] == nil {
            guard let profile = profile(for: info),
                  !HealthIndicators.forProfile(profile).isEmpty
            else { continue }
            if let health = try? SessionHealthExtractor.extract(directory: info.directory, profile: profile) {
                cache[info.id] = health
            }
        }
        saveCache(cache, cacheURL)

        let healths = infos.compactMap { cache[$0.id] }
        guard let last = healths.last, let lastInfo = infos.last,
              let profile = profile(for: lastInfo)
        else {
            return Result(
                evaluations: [],
                sessionCount: healths.count,
                lastSessionAt: nil,
                lastSessionID: nil,
                message: "No finished sessions with a health-capable profile.")
        }

        let baseline = HealthBaseline(sessions: healths)
        let evaluations = baseline.latestEvaluations(
            for: HealthIndicators.forProfile(profile))

        return Result(
            evaluations: evaluations,
            sessionCount: healths.count,
            lastSessionAt: last.startedAt,
            lastSessionID: last.sessionID,
            message: evaluations.isEmpty
                ? "The latest session had no comparable values; drive it again with the engine warm."
                : nil)
    }

    // MARK: - Profile

    private static func profile(for info: Info) -> VehicleProfile? {
        if let id = info.profileID,
           let resource = ProfileCatalog.resourceName(for: id, bundle: .main),
           let profile = try? ProfileCatalog.load(id: resource, bundle: .main) {
            return profile
        }
        return try? VehicleProfileLoader.load(
            from: info.directory.appendingPathComponent("profile.json"))
    }

    private static func readManifest(_ directory: URL) -> Manifest? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("manifest.json"))
        else { return nil }
        return try? JSONDecoder().decode(Manifest.self, from: data)
    }

    // MARK: - Cache

    private static func cacheLocation() -> URL {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first ?? FileManager.default.temporaryDirectory
        return base
            .appendingPathComponent("OBDLogger", isDirectory: true)
            .appendingPathComponent("Health", isDirectory: true)
            .appendingPathComponent("cache.json")
    }

    private static func loadCache(_ url: URL) -> [String: SessionHealth] {
        guard let data = try? Data(contentsOf: url),
              let file = try? JSONDecoder().decode(CacheFile.self, from: data),
              file.version == cacheVersion
        else { return [:] }
        return Dictionary(uniqueKeysWithValues: file.sessions.map { ($0.sessionID, $0) })
    }

    private static func saveCache(_ cache: [String: SessionHealth], _ url: URL) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true)
            let sorted = cache.values.sorted { ($0.startedAt ?? $0.sessionID) < ($1.startedAt ?? $1.sessionID) }
            let data = try JSONEncoder().encode(CacheFile(version: cacheVersion, sessions: sorted))
            try data.write(to: url, options: .atomic)
        } catch {
            // The cache is an optimisation; the sessions are the source of truth.
        }
    }
}

