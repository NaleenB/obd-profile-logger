import SwiftUI
import OBDCore

/// Engine health as a change from this car's own history.
///
/// A row is a session-level indicator, not a live sensor: the number is one
/// robust figure under a stated condition, and the baseline is the median of
/// previous comparable sessions. The view says "watch" or "alert" only when the
/// change persists, so a single odd drive does not look like a fault.
struct HealthView: View {
    let store: HealthStore
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if store.isScanning {
                    ProgressView("Analysing sessions…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if store.evaluations.isEmpty {
                    ContentUnavailableView(
                        "Not enough comparable data",
                        systemImage: "heart.text.square",
                        description: Text(store.message ?? "Record a few more sessions so the app can learn the car's normal."))
                } else {
                    List {
                        Section {
                            baselineHeader
                        }
                        engineSection
                        dpfSection
                        batterySection
                        injectorSection
                        Section {
                            Text("A trend is a change from this car's own baseline (median and robust spread), not a service-manual limit. A fault code or an absolute limit takes precedence.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Engine health")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await store.refresh() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(store.isScanning)
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task { await store.refresh() }
    }

    private var baselineHeader: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(store.sessionCount) finished session\(store.sessionCount == 1 ? "" : "s")")
                .font(.subheadline.weight(.medium))
            if let last = store.lastSessionAt {
                Text("Latest: \(healthDate(last))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("No alerts in the first five sessions; until then every row is learning the car.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private var engineSection: some View {
        let rows = store.evaluations.filter {
            $0.indicator.kind == .railError
                || $0.indicator.kind == .egrError
                || $0.indicator.kind == .boostError
                || $0.indicator.kind == .warmup
        }
        if !rows.isEmpty {
            Section("Engine") {
                ForEach(rows) { HealthRow(evaluation: $0) }
            }
        }
    }

    @ViewBuilder
    private var dpfSection: some View {
        let rows = store.evaluations.filter {
            $0.indicator.kind == .dpfReference
                || $0.indicator.kind == .postRegenSoot
                || $0.indicator.kind == .regenInterval
        }
        if !rows.isEmpty {
            Section("DPF") {
                ForEach(rows) { HealthRow(evaluation: $0) }
            }
        }
    }

    @ViewBuilder
    private var batterySection: some View {
        let rows = store.evaluations.filter { $0.indicator.kind == .crank }
        if !rows.isEmpty {
            Section("Battery") {
                ForEach(rows) { HealthRow(evaluation: $0) }
            }
        }
    }

    @ViewBuilder
    private var injectorSection: some View {
        let cells = store.evaluations.filter { $0.indicator.kind == .injectorCell }
        if let worst = Self.worst(cells) {
            Section("Injectors") {
                HealthRow(
                    evaluation: worst,
                    title: "Injector learning",
                    subtitle: "Worst of \(cells.count) learning cells · \(worst.indicator.name.lowercased())")
            }
        }
    }

    private static func worst(_ cells: [HealthEvaluation]) -> HealthEvaluation? {
        cells.sorted {
            let left = rank($0.status), right = rank($1.status)
            if left != right { return left < right }
            return abs($0.delta ?? 0) < abs($1.delta ?? 0)
        }.last
    }

    private static func rank(_ status: HealthStatus) -> Int {
        switch status {
        case .learning: return 0
        case .ok: return 1
        case .watch: return 2
        case .alert: return 3
        }
    }

}

private func healthDate(_ iso: String) -> String {
    let formatter = ISO8601DateFormatter()
    guard let date = formatter.date(from: iso) else { return iso }
    return date.formatted(date: .abbreviated, time: .shortened)
}

private struct HealthRow: View {
    let evaluation: HealthEvaluation
    var title: String?
    var subtitle: String?

    init(evaluation: HealthEvaluation, title: String? = nil, subtitle: String? = nil) {
        self.evaluation = evaluation
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(color)
                .frame(width: 20)
                .padding(.top, 2)

            VStack(alignment: .leading, spacing: 3) {
                Text(title ?? evaluation.indicator.name)
                    .font(.body)
                if let subtitle {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let observed = evaluation.observedAt {
                    Text("observed \(healthDate(observed))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 3) {
                Text(format(evaluation.current))
                    .font(.callout.weight(.medium))
                    .monospacedDigit()
                Text(evaluation.indicator.unit)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
    }

    private var detail: String {
        guard let median = evaluation.median else {
            return "learning — \(evaluation.baselineCount) of \(HealthBaseline.minimumBaseline) sessions"
        }
        let spread = evaluation.mad.map { format($0) } ?? "?"
        let delta = evaluation.delta.map {
            String(format: $0 >= 0 ? "+%@ " : "%@ ", format($0))
        } ?? ""
        return "\(delta)vs \(format(median)) ± \(spread) · \(evaluation.baselineCount) sessions"
    }

    private var icon: String {
        switch evaluation.status {
        case .learning: return "hourglass"
        case .ok: return "checkmark.circle.fill"
        case .watch: return "exclamationmark.triangle.fill"
        case .alert: return "exclamationmark.octagon.fill"
        }
    }

    private var color: Color {
        switch evaluation.status {
        case .learning: return .secondary
        case .ok: return .green
        case .watch: return .orange
        case .alert: return .red
        }
    }

    private func format(_ value: Double) -> String {
        switch evaluation.indicator.unit {
        case "ms": return String(format: "%.4f", value)
        case "km": return String(format: "%.0f", value)
        default: return String(format: "%.2f", value)
        }
    }
}
