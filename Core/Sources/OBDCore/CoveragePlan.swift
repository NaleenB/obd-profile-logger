import Foundation

/// What a session has not otherwise asked the car for.
///
/// A vehicle profile and its standard signal list are a *selection*, not a
/// census: the engine ECU advertises PIDs the profile does not poll, and it
/// answers service-`0x21` local identifiers the profile does not decode. Both
/// are data the car is willing to send. A coverage pass reads them at a low rate
/// and records the raw reply, so a session can show what the vehicle offered
/// rather than only what the app consumed.
///
/// Coverage is a relative idea: a profile with no manufacturer blocks gets no
/// manufacturer coverage, because until the car is identified there is no
/// meaningful "outside the profile" to ask about. Standard coverage follows the
/// ECU's own bitmap, so it is empty until capability discovery has answered.
public struct CoveragePlan: Equatable, Sendable {

    public struct Item: Hashable, Sendable {
        public enum Kind: String, Sendable {
            case standard
            case manufacturer
        }

        public let kind: Kind
        /// PID for `.standard`, local identifier for `.manufacturer`.
        public let id: UInt8

        public init(kind: Kind, id: UInt8) {
            self.kind = kind
            self.id = id
        }

        /// The request the adapter would send for this item.
        public var command: String {
            switch kind {
            case .standard: return String(format: "01%02X", id)
            case .manufacturer: return String(format: "21%02X", id)
            }
        }

        /// Stable identity for logging and set membership.
        public var key: String {
            String(format: "%@:%02X", kind.rawValue, id)
        }
    }

    public let items: [Item]

    /// `advertisedPIDs` comes from the mode-`01` bitmaps; `polledPIDs` is what the
    /// profile already reads every cycle. Bitmap PIDs (`20`, `40`, …) are answers
    /// *about* the car rather than data, so they are not coverage candidates.
    public init(
        advertisedPIDs: Set<UInt8>,
        polledPIDs: Set<UInt8>,
        profileLIDs: Set<UInt8>
    ) {
        let bitmapPIDs: Set<UInt8> = [0x00, 0x20, 0x40, 0x60, 0x80, 0xA0, 0xC0, 0xE0]
        let standard = advertisedPIDs
            .subtracting(polledPIDs)
            .subtracting(bitmapPIDs)
            .sorted()
            .map { Item(kind: .standard, id: $0) }

        // A profile is the only thing that defines "decoded" manufacturer data.
        // With no blocks there is nothing to extend, and `0x21` has not been
        // proven to answer, so coverage would be noise rather than evidence.
        let manufacturer: [Item]
        if profileLIDs.isEmpty {
            manufacturer = []
        } else {
            manufacturer = (0...255)
                .map { UInt8($0) }
                .filter { !profileLIDs.contains($0) }
                .map { Item(kind: .manufacturer, id: $0) }
        }

        items = standard + manufacturer
    }

    public var isEmpty: Bool { items.isEmpty }
    public var standardItems: [Item] { items.filter { $0.kind == .standard } }
    public var manufacturerItems: [Item] { items.filter { $0.kind == .manufacturer } }
}

/// Walks a coverage plan once, then revisits only what answered.
///
/// The first pass is the discovery: it asks everything the app does not already
/// read, including identifiers that may be silent when the engine is off. After
/// that, only answers are re-read, so a rejected or silent identifier is asked
/// once and not turned into a permanent cost on every pass.
public struct CoverageCursor: Equatable, Sendable {

    public enum Outcome: String, Equatable, Sendable {
        case answered
        /// The ECU answered with a negative response (`7F`).
        case rejected
        /// Nothing came back before the timeout.
        case noReply = "no_reply"
    }

    public let plan: CoveragePlan
    private var pending: [CoveragePlan.Item]
    public private(set) var answered: Set<CoveragePlan.Item> = []
    public private(set) var rejected: Set<CoveragePlan.Item> = []
    public private(set) var noReply: Set<CoveragePlan.Item> = []
    public private(set) var firstPassComplete: Bool
    /// How many times the post-discovery rotation has wrapped.
    public private(set) var revisitPasses = 0

    public init(plan: CoveragePlan) {
        self.plan = plan
        self.pending = plan.items
        self.firstPassComplete = plan.items.isEmpty
    }

    /// The next item to ask, or nil when nothing is left (no coverage plan, or
    /// the first pass found nothing that answers).
    public mutating func next() -> CoveragePlan.Item? {
        if pending.isEmpty {
            firstPassComplete = true
            // Only a real answer is worth re-reading. A rejection is a property
            // of the ECU's service table, not a transient failure.
            pending = plan.items.filter { answered.contains($0) }
            guard !pending.isEmpty else { return nil }
            revisitPasses += 1
        }
        return pending.removeFirst()
    }

    public mutating func record(_ item: CoveragePlan.Item, outcome: Outcome) {
        switch outcome {
        case .answered:
            answered.insert(item)
        case .rejected:
            rejected.insert(item)
        case .noReply:
            noReply.insert(item)
        }
    }

    public var answeredIDs: [String] {
        plan.items.filter { answered.contains($0) }.map(\.key)
    }

    public var rejectedIDs: [String] {
        plan.items.filter { rejected.contains($0) }.map(\.key)
    }
}
