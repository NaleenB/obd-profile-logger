import Foundation

/// When a DPF regeneration is close enough to be worth mentioning.
///
/// The ECU still decides and performs the regeneration; this only decides when
/// an advisory is useful. Ninety per cent of the ECU's own threshold leaves
/// roughly 75 km on the distance model or 0.9 g/L on the soot model — enough
/// time to plan a highway run, late enough not to nag on every drive.
///
/// The fraction is a product choice, not a measurement: the profile supplies
/// the value and the threshold, and a profile without them simply produces no
/// advisory.
public enum DPFReminder {

    public static let fraction = 0.9

    public static func isDue(value: Double?, threshold: Double?) -> Bool {
        guard let value, let threshold,
              value.isFinite, threshold.isFinite, threshold > 0
        else { return false }
        return value >= threshold * fraction
    }
}
