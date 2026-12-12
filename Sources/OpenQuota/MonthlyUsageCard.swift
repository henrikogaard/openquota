#if os(macOS)
import AppKit
import SwiftUI
import OpenQuotaCore
import UserNotifications

private func monthlyUSD(_ amount: Double) -> String {
    amount.formatted(.currency(code: "USD").locale(Localized.appLocale))
}

struct MonthlyUsageCard: View {
    let model: AppModel
    let history: SpendHistory
    let partial: Bool
    @AppStorage("monthlySubscriptionCents") private var subscriptions: Int?
    @AppStorage(MonthlySpendAlert.thresholdKey) private var threshold = 0
    @State private var editing = false
    @State private var fee = ""
    @State private var alerts = false
    @State private var limit = ""
    private let notifications = NotificationController.shared

    var body: some View {
        let usage = MonthlyUsage(history: history, partial: partial, now: model.spend.scannedAt ?? Date())
        let cost = model.isDemo ? nil : subscriptions
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Text(L("This month", "Denne måneden")).font(.headline)
                Spacer()
                Text(alertStatus).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                Button(action: edit) {
                    Label(L("Cost & alerts…", "Kostnad og varsler…"), systemImage: "slider.horizontal.3")
                }
                .buttonStyle(TidegaugePillButtonStyle(compact: true))
                .disabled(model.isDemo)
            }
            HStack(alignment: .top, spacing: 12) {
                metric(usage.incomplete ? L("API subtotal", "Delsum for API")
                       : L("Estimated API value", "Anslått API-verdi"), usage.valueUSD)
                metric(L("Subscriptions", "Abonnementer"), cost.map { Double($0) / 100 })
                metric(L("API − subscriptions", "API − abonnementer"),
                       usage.differenceUSD(subscriptionCents: cost))
                metric(L("Month-end forecast", "Prognose for måneden"), usage.forecastUSD)
            }
            Text(SpendCopy.notBill + " · " + detail(usage))
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .card(horizontal: 16, vertical: 12)
        .sheet(isPresented: $editing) { settings }
        .onAppear { if !model.isDemo { notifications.refreshStatus() } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !model.isDemo { notifications.refreshStatus() }
        }
    }

    private func metric(_ label: String, _ value: Double?) -> some View {
        let text = value.map(monthlyUSD) ?? "—"
        return VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 11.5)).foregroundStyle(.secondary)
            Text(text).font(.system(size: 20, weight: .semibold, design: .rounded))
                .monospacedDigit().lineLimit(1).minimumScaleFactor(0.6).help(text)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func detail(_ usage: MonthlyUsage) -> String {
        if usage.hasUnpriced {
            return L("Missing prices. Only priced usage counts.", "Priser mangler. Bare bruk med pris er med.")
        }
        if usage.incomplete { return L("History is incomplete.", "Historikken er ufullstendig.") }
        if usage.valueUSD == nil { return L("No usage recorded this month.", "Ingen registrert bruk denne måneden.") }
        if usage.forecastUSD == nil {
            return L("Forecast needs a full day with usage.", "Prognosen krever en hel dag med bruk.")
        }
        return L("Forecast based on the daily average through yesterday.",
                 "Prognosen bygger på dagssnittet til og med i går.")
    }

    private var alertStatus: String {
        guard !model.isDemo, threshold > 0 else { return L("Alerts off", "Varsler av") }
        guard model.spendEnabled else { return L("Alerts paused", "Varsler satt på pause") }
        guard notifications.permissionState == .authorized else {
            return L("Alerts on · \(permission)", "Varsler på · \(permission)")
        }
        let amount = monthlyUSD(Double(threshold) / 100)
        let scope = model.usageSyncFolder == nil ? SpendCopy.thisMac : L("All Macs", "Alle Macer")
        return scope + " · " + L("Alert at \(amount)", "Varsel ved \(amount)")
    }

    private var permission: String {
        switch notifications.permissionState {
        case .authorized: L("Notifications allowed", "Varslinger tillatt")
        case .denied: L("Blocked by macOS", "Blokkert av macOS")
        case .notDetermined: L("Permission needed", "Krever tillatelse")
        case .unbundled: L("Requires OpenQuota.app", "Krever OpenQuota.app")
        case .unknown: L("Checking permission…", "Sjekker tillatelse…")
        }
    }

    private func edit() {
        func amount(_ cents: Int) -> String {
            let separator = Localized.norwegian ? "," : "."
            return String(cents / 100) + separator + String(format: "%02ld", cents % 100)
        }
        fee = subscriptions.map(amount) ?? ""
        alerts = threshold > 0
        limit = alerts ? amount(threshold) : ""
        editing = true
    }

    private var settings: some View {
        let cost = MonthlyUsage.cents(fee)
        let cents = MonthlyUsage.cents(limit) ?? 0
        let invalid = (!fee.isEmpty && cost == nil) || (alerts && cents == 0)
        return VStack(spacing: 0) {
            Form {
                Section {
                    TextField(L("Monthly subscriptions (USD)", "Abonnementer per måned (USD)"), text: $fee)
                } footer: {
                    Text(L("Enter the total for all plans or leave blank. The comparison uses the selected usage.",
                           "Oppgi samlet pris eller la feltet stå tomt. Sammenligningen bruker valgt forbruk."))
                }
                Section {
                    Toggle(L("Monthly spending alert", "Månedlig forbruksvarsel"), isOn: $alerts)
                    TextField(L("Alert at (USD)", "Varsle ved (USD)"), text: $limit).disabled(!alerts)
                    HStack {
                        Text(permission).foregroundStyle(.secondary)
                        Spacer()
                        if notifications.permissionState == .notDetermined {
                            Button(L("Allow Notifications…", "Tillat varslinger…")) {
                                notifications.requestAuthorizationIfNeeded()
                            }.disabled(!alerts)
                        } else if notifications.permissionState == .denied {
                            Button(L("System Settings…", "Systeminnstillinger…")) { notifications.openSystemSettings() }
                        }
                    }
                } footer: {
                    Text(L("This Mac alerts once per threshold each month. Only complete scans with all prices count. Alerts use estimated API value across all available Macs, regardless of filters.",
                           "Denne Macen varsler én gang per grense hver måned. Bare fullstendige skanninger med alle priser teller. Varsler bruker anslått API-verdi på alle tilgjengelige Macer, uansett filter."))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped).monospacedDigit()
            if invalid {
                Text(L("Use up to two decimals. Costs start at zero and alerts need a positive amount.",
                       "Bruk inntil to desimaler. Kostnad kan være null, og varselgrensen må være positiv."))
                    .font(.caption).foregroundStyle(.red).padding(.horizontal).padding(.bottom, 8)
            }
            FormActions(primary: L("Save", "Lagre"), disabled: invalid, action: {
                subscriptions = cost
                threshold = alerts ? cents : 0
                editing = false
            }, cancel: { editing = false })
        }
        .frame(width: 470, height: 370)
    }
}

/// Called by AppModel after a scan, always with the unfiltered, combined history.
@MainActor enum UsageSpendingAlerts {
    static func evaluate(history: SpendHistory, partial: Bool) {
        guard !partial, !ProcessInfo.processInfo.arguments.contains("--demo"),
              UserDefaults.standard.integer(forKey: MonthlySpendAlert.thresholdKey) > 0,
              NotificationController.isSupportedBundle else { return }
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            let status = await center.notificationSettings().authorizationStatus
            guard status == .authorized || status == .provisional else { return }
            let usage = MonthlyUsage(history: history, partial: partial)
            guard let value = usage.valueUSD, let id = MonthlySpendAlert.reserve(usage) else { return }
            let content = UNMutableNotificationContent()
            content.title = L("Monthly spending alert", "Månedlig forbruksvarsel")
            content.body = L("Estimated API value has reached \(monthlyUSD(value)) this month.",
                             "Anslått API-verdi har nådd \(monthlyUSD(value)) denne måneden.")
            do {
                try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            } catch {
                MonthlySpendAlert.release(id)
            }
        }
    }
}
#endif
