#if os(macOS)
import AppKit
import Foundation
import Observation
import OpenQuotaCore
import UserNotifications

enum NotificationPreferences {
    static let notifyLowKey = "notifyLowQuota"
    static let lowThresholdKey = "notifyLowQuotaThreshold"
    static let notifyResetKey = "notifyQuotaReset"
    static let thresholdOptions = [10, 15, 20, 25]
}

/// Manages opt-in local macOS notifications for low quota and reset recovery.
/// Safely no-ops when running as an unbundled CLI executable (`swift run`).
@MainActor @Observable
final class NotificationController {
    enum PermissionState: Equatable {
        case unknown
        case notDetermined
        case authorized
        case denied
        case unbundled
    }

    static let shared = NotificationController()

    private(set) var permissionState: PermissionState = .unknown
    private var evaluator = QuotaAlertEvaluator()

    private init() {
        refreshStatus()
    }

    static var isSupportedBundle: Bool {
        Bundle.main.bundleURL.pathExtension == "app"
            && !(Bundle.main.bundleIdentifier ?? "").isEmpty
    }

    private var config: QuotaAlertConfig {
        let defaults = UserDefaults.standard
        let storedThreshold = defaults.integer(forKey: NotificationPreferences.lowThresholdKey)
        return QuotaAlertConfig(
            notifyOnLow: defaults.bool(forKey: NotificationPreferences.notifyLowKey),
            lowThresholdPercent: storedThreshold > 0 ? storedThreshold : 15,
            notifyOnReset: defaults.bool(forKey: NotificationPreferences.notifyResetKey)
        )
    }

    func refreshStatus() {
        guard Self.isSupportedBundle else {
            permissionState = .unbundled
            return
        }
        Task { @MainActor [weak self] in
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            guard let self else { return }
            switch status {
            case .authorized, .provisional, .ephemeral:
                self.permissionState = .authorized
            case .denied:
                self.permissionState = .denied
            case .notDetermined:
                self.permissionState = .notDetermined
            @unknown default:
                self.permissionState = .unknown
            }
        }
    }

    func requestAuthorizationIfNeeded() {
        guard Self.isSupportedBundle else {
            permissionState = .unbundled
            return
        }
        Task { @MainActor [weak self] in
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined {
                let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
                self?.permissionState = granted ? .authorized : .denied
            } else {
                self?.refreshStatus()
            }
        }
    }

    func openSystemSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    func evaluate(snapshots: [UsageSnapshot], providerName: (String) -> String) {
        let currentConfig = config
        let events = evaluator.evaluate(snapshots: snapshots, config: currentConfig)
        guard !events.isEmpty, Self.isSupportedBundle else { return }

        let center = UNUserNotificationCenter.current()
        for event in events {
            let content = UNMutableNotificationContent()
            let provider = providerName(event.providerID)
            let source: String
            if let label = event.accountLabel, !label.isEmpty, label != provider {
                source = "\(provider) · \(label)"
            } else {
                source = provider
            }
            let window = Localized.windowLabel(event.windowLabel)

            switch event.kind {
            case .lowQuota(let remaining, _):
                content.title = L("Low quota: \(source)", "Lav kvote: \(source)")
                content.body = L("\(window) has \(remaining)% left.",
                                 "\(window) har \(remaining)% igjen.")
            case .windowReset(let remaining):
                content.title = L("Quota reset: \(source)", "Kvote nullstilt: \(source)")
                content.body = L("\(window) is back at \(remaining)% remaining.",
                                 "\(window) er tilbake på \(remaining)% igjen.")
            }
            content.sound = .default

            let id = "openquota.\(event.accountID).\(event.windowID).\(Date().timeIntervalSince1970)"
            let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
            center.add(request)
        }
    }
}
#endif
