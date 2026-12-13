import Foundation
#if os(iOS)
import UserNotifications
#endif

/// Local notifications for DPF regeneration.
///
/// The app records in the background, so a burn can start while the phone is in
/// a pocket. A local notification is the only way to tell the driver to keep
/// driving until it finishes. These are advisories: the ECU decides and performs
/// the regeneration, and the app is read-only.
#if os(iOS)
final class RegenNotifier: NSObject, UNUserNotificationCenterDelegate {

    static let shared = RegenNotifier()

    private var requested = false

    private override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    func requestAuthorization() {
        guard !requested else { return }
        requested = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func regenStarted(tempC: Double, sootBefore: Double?, remainingSeconds: Double?) {
        var body = "Keep driving — the ECU is burning soot at \(Int(tempC.rounded())) °C."
        if let remainingSeconds, remainingSeconds > 0, remainingSeconds < 600 {
            body += " About \(Int(remainingSeconds.rounded())) s remaining."
        }
        if let sootBefore {
            body += String(format: " Soot before: %.2f g/L.", sootBefore)
        }
        post(title: "DPF regeneration started", body: body)
    }

    func regenComplete(duration: TimeInterval, peakC: Double, burned: Double?) {
        var parts = ["Peak \(Int(peakC.rounded())) °C", "\(Int((duration / 60).rounded())) min"]
        if let burned {
            parts.insert(String(format: "Burned %.2f g/L", burned), at: 0)
        }
        post(title: "DPF regeneration complete", body: parts.joined(separator: " · ") + ".")
    }

    func regenInterrupted() {
        post(title: "DPF regeneration interrupted",
             body: "The burn was cut short. A longer drive is advisable so the filter can finish.")
    }

    func dpfDueSoon(distanceKm: Double?, thresholdKm: Double?, soot: Double?, sootThreshold: Double?) {
        let body: String
        if let distanceKm, let thresholdKm {
            body = "\(Int(distanceKm.rounded())) of \(Int(thresholdKm.rounded())) km since the last regen. A 20–30 min highway run will let it complete."
        } else if let soot, let sootThreshold {
            body = String(format: "Soot is %.1f of %.1f g/L. A 20–30 min highway run will let it complete.",
                          soot, sootThreshold)
        } else {
            return
        }
        post(title: "DPF regeneration due soon", body: body)
    }

    /// A sustained change from the car's own baseline, not a live threshold.
    func healthAlert(title: String, body: String) {
        post(title: title, body: body)
    }

    private func post(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(
            identifier: UUID().uuidString,
            content: content,
            trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    /// The user may be looking at the dashboard when a regeneration starts.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }
}
#else
/// macOS has no battery/DPF notification path in this app; the recording UI is
/// in front of the driver.
final class RegenNotifier {
    static let shared = RegenNotifier()
    func requestAuthorization() {}
    func regenStarted(tempC: Double, sootBefore: Double?, remainingSeconds: Double?) {}
    func regenComplete(duration: TimeInterval, peakC: Double, burned: Double?) {}
    func regenInterrupted() {}
    func dpfDueSoon(distanceKm: Double?, thresholdKm: Double?, soot: Double?, sootThreshold: Double?) {}
    func healthAlert(title: String, body: String) {}
}
#endif
