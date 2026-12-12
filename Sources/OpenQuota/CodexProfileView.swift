#if os(macOS)
import SwiftUI
import Charts
import OpenQuotaCore

struct CodexProfileView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var selection: UUID?
    @State private var activity: CodexActivity?
    @State private var importing = false
    @State private var failed = false

    private var accounts: [SubscriptionConnection] {
        model.subscriptionConnections.filter { $0.kind == .codexAppServer }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(L("Codex profile", "Codex-profil")).font(.title2.bold())
                Spacer()
                if !accounts.isEmpty {
                    Picker(L("Account", "Konto"), selection: $selection) {
                        ForEach(accounts) { Text($0.label).tag(Optional($0.id)) }
                    }.frame(maxWidth: 280).disabled(importing)
                }
            }
            Text(L("Import lifetime statistics and all daily totals available from Codex. These cover the whole account across devices and stay separate from local usage to avoid counting it twice.",
                   "Importer livstidsstatistikk og alle tilgjengelige dagstall fra Codex. Tallene gjelder hele kontoen på tvers av enheter og holdes adskilt fra lokal bruk for å unngå dobbelttelling."))
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if accounts.isEmpty {
                Text(L("Connect a Codex account in Accounts to import its profile.",
                       "Koble til en Codex-konto under Kontoer for å importere profilen."))
                    .font(.callout)
            }
            if let activity {
                let stats = activity.summary
                HStack(alignment: .top, spacing: 14) {
                    stat(L("Lifetime tokens", "Totalt antall tokener"), stats?.lifetimeTokens)
                    stat(L("Peak day", "Høyeste dag"), stats?.peakDailyTokens)
                    stat(L("Current streak", "Dager på rad"), stats?.currentStreakDays)
                    stat(L("Longest streak", "Lengste rekke"), stats?.longestStreakDays)
                }
                if let seconds = stats?.longestRunningTurnSec {
                    Text(L("Longest task", "Lengste oppgave") + " · " + Duration.seconds(seconds).formatted(.units(allowed: [.hours,.minutes,.seconds], width: .abbreviated).locale(Localized.appLocale)))
                }
                let days = activity.days.keys.sorted()
                if let first = days.first, let last = days.last {
                    Text("\(first) – \(last) · " + L("\(days.count) days", "\(days.count) dager")).font(.headline)
                    Chart(days, id: \.self) { day in
                        BarMark(x: .value(L("Day", "Dag"), day), y: .value("Tokens", activity.days[day] ?? 0))
                    }.chartXAxis(.hidden).frame(height: 130)
                    ScrollView {
                        LazyVStack {
                            ForEach(days.reversed(), id: \.self) { day in
                                HStack { Text(day); Spacer(); Text((activity.days[day] ?? 0).formatted(.number.locale(Localized.appLocale))) }
                            }
                        }.monospacedDigit()
                    }.frame(height: 110)
                } else {
                    Text(L("Codex returned no daily history.", "Codex returnerte ingen dagstall."))
                }
                Text(activity.updated.formatted(.dateTime.locale(Localized.appLocale))).font(.caption).foregroundStyle(.secondary)
            }
            if failed {
                Text(L("Import failed. Check the connection and that your Codex CLI supports profile history. Saved data is unchanged.",
                       "Import mislyktes. Sjekk tilkoblingen og at Codex CLI støtter profilhistorikk. Lagrede data er uendret."))
                    .foregroundStyle(.orange)
            }
            HStack {
                if importing { ProgressView().controlSize(.small) }
                Spacer()
                Button(L("Done", "Ferdig")) { dismiss() }.keyboardShortcut(.cancelAction)
                Button(L("Import from Codex", "Importer fra Codex")) { importing = true }
                    .disabled(importing || selection == nil).keyboardShortcut(.defaultAction)
            }
        }
        .padding(24).frame(width: 600)
        .onAppear { selection = accounts.first?.id }
        .task(id: selection) {
            failed = false
            activity = nil
            guard let selection else { return }
            let saved = try? await model.spendScanner.codexProfile(selection)
            if !Task.isCancelled { activity = saved }
        }
        .task(id: importing) {
            guard importing, let account = accounts.first(where: { $0.id == selection }) else { return }
            defer { importing = false }
            do {
                let store = model.subscriptionStore
                let path = try store.codexExecutable(for: account)?.path
                guard let tool = CodexExecutableResolver.resolve(preferredPath: path) else { throw CocoaError(.fileNoSuchFile) }
                let result = try await CodexAppServerClient.readActivity(executable: tool, codexHome: store.codexHome(for: account))
                guard accounts.contains(account) else { return }
                activity = try await model.spendScanner.saveProfile(result, id: account.id)
                failed = false
            } catch { failed = !Task.isCancelled }
        }
    }

    private func stat(_ label: String, _ value: Int?) -> some View {
        VStack(alignment: .leading) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            Text(value?.formatted(.number.notation(.compactName).precision(.significantDigits(1...4)).locale(Localized.appLocale)) ?? "—").font(.title2.bold())
                .help(value?.formatted(.number.locale(Localized.appLocale)) ?? "—")
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
#endif
