#if os(macOS)
import SwiftUI
import OpenQuotaCore

/// One row per quota source. A shared label is never a navigation key.
struct AccountHealthView: View {
    let model: AppModel
    let items: [AccountItem]
    let select: (String, String) -> Void

    var body: some View {
        let issues = model.snapshots.filter { $0.healthIssue != nil }
        let other = model.snapshots.filter { $0.healthIssue == nil }
        let saved = other.filter { $0.isStale || $0.lastSuccessfulAt == nil }
        let current = other.filter { !$0.isStale && $0.lastSuccessfulAt != nil }
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "heart.text.square")
                    .font(.system(size: 24))
                    .foregroundStyle(issues.isEmpty ? Color.secondary : Color.orange)
                VStack(alignment: .leading, spacing: 3) {
                    Text(L("Account health", "Kontostatus")).font(.headline)
                    Text(L("Current \(current.count) · Saved or waiting \(saved.count) · Needs attention \(issues.count)",
                           "Oppdatert \(current.count) · Lagret eller venter \(saved.count) · Trenger tilsyn \(issues.count)"))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .card(tint: issues.isEmpty ? nil : .orange, horizontal: 14, vertical: 12)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    group(L("Needs attention", "Trenger tilsyn"), snapshots: issues)
                    group(L("Saved or waiting", "Lagret eller venter"), snapshots: saved)
                    group(L("Current", "Oppdatert"), snapshots: current)
                }
            }
        }
        .environment(\.locale, Localized.appLocale)
    }

    @ViewBuilder private func group(_ title: String, snapshots: [UsageSnapshot]) -> some View {
        if !snapshots.isEmpty {
            SectionHeader(title: title)
            ForEach(snapshots, id: \.account.id) { snapshot in
                row(snapshot)
            }
        }
    }

    private func row(_ snapshot: UsageSnapshot) -> some View {
        let name = model.providerName(snapshot.providerID)
        let item = items.first { $0.matches(snapshot, in: model) }
        let label = [snapshot.account.label, snapshot.account.email].compactMap { $0 }.joined(separator: " · ")
        let issue = snapshot.healthIssue
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 9) {
                ProviderGlyph(providerID: snapshot.providerID, name: name, size: 26)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).fontWeight(.semibold)
                    if !label.isEmpty {
                        Text(label).font(.callout).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).help(label)
                    }
                }
                Spacer(minLength: 4)
                if let item, issue == nil {
                    Button(L("Details", "Detaljer")) { select(item.id, snapshot.account.id) }
                        .buttonStyle(.link)
                }
            }
            if let issue {
                Label(providerError(issue, providerID: snapshot.providerID), systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 3) {
                if let last = snapshot.lastSuccessfulAt {
                    Text(L("Last successful reading", "Siste vellykkede måling") + " · " + timestamp(last))
                } else {
                    Text(L("No successful reading yet", "Ingen vellykket måling ennå"))
                }
                if let next = model.automaticRetry(for: snapshot) {
                    Text(L("Next automatic retry around ", "Neste automatiske forsøk ca. ") + timestamp(next))
                }
            }
            .font(.callout).foregroundStyle(.secondary)
            if let item, issue != nil || snapshot.isStale || snapshot.lastSuccessfulAt == nil {
                HStack(spacing: 12) {
                    if case .subscription(let connection) = item.kind {
                        SubscriptionRetryButton(model: model, connection: connection, refresh: issue == nil)
                    }
                    if issue != nil {
                        Button(actionTitle(snapshot.recoveryAction)) { select(item.id, snapshot.account.id) }
                            .buttonStyle(.link)
                    }
                }
            } else if item == nil, snapshot.providerID == "claude", issue != nil || snapshot.isStale {
                Text(L("Use Claude Desktop for a new reading.", "Bruk Claude Desktop for å få en ny måling."))
                    .font(.callout)
            }
        }
        .card(horizontal: 14, vertical: 12)
    }

    private func actionTitle(_ action: RecoveryAction?) -> String {
        switch action {
        case .signIn: L("Review sign-in", "Sjekk pålogging")
        case .checkCLI: L("Check CLI", "Sjekk CLI")
        default: L("Recovery options", "Gjenoppretting")
        }
    }

    private func timestamp(_ date: Date) -> String {
        date.formatted(.dateTime.month(.abbreviated).day().hour().minute().locale(Localized.appLocale))
    }
}
#endif
