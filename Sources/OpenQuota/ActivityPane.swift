#if os(macOS)
import SwiftUI
import OpenQuotaCore

struct ActivityPane: View {
    let model: AppModel
    @State private var showingClaude = false

    private var historyButton: some View {
        Button(L("Claude history…", "Claude-historikk…")) { showingClaude = true }.buttonStyle(.link)
    }

    var body: some View {
        let report = UsageActivity(history: model.spendHistory, now: model.spend.scannedAt ?? Date())
        Group {
            if let first = report.days.keys.min() {
                ScrollView {
                    VStack(spacing: 12) {
                        summary(report, since: first)
                        ActivityCalendar(report: report)
                        HStack(alignment: .top, spacing: 12) {
                            records(report)
                            hours(report)
                        }
                        HStack(alignment: .top, spacing: 12) {
                            favorites(report)
                            devices(report)
                        }
                    }.padding(20)
                }.scrollBounceBehavior(.basedOnSize)
            } else {
                ContentUnavailableView {
                    Label(L("No saved activity", "Ingen lagret aktivitet"), systemImage: "calendar")
                } description: {
                    Text(model.spendEnabled
                         ? L("Activity appears as OpenQuota reads your logs.", "Aktivitet vises når OpenQuota leser loggene dine.")
                         : L("Enable local usage logs in General to save activity.",
                             "Slå på lesing av lokale brukslogger under Generelt for å lagre aktivitet."))
                } actions: { historyButton }
            }
        }.environment(\.locale, Localized.appLocale)
        .sheet(isPresented: $showingClaude) { ClaudeHistoryView(model: model) }
    }

    private func summary(_ report: UsageActivity, since first: Date) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text(L("Saved history", "Lagret historikk")).font(.headline)
                Text(L("Since ", "Siden ") + activityDate(first)).foregroundStyle(.secondary)
                Spacer()
                historyButton
                Text(apiValue(report.total)).monospacedDigit()
            }
            HStack(spacing: 8) {
                stat(L("Lifetime tokens", "Tokens totalt"), report.total.tokens)
                stat(L("Requests", "Forespørsler"), report.total.events)
                stat(L("Active days", "Aktive dager"), report.days.count, days: true)
                stat(L("Current streak", "Nåværende rekke"), report.currentStreak, days: true)
                stat(L("Longest streak", "Lengste rekke"), report.longestStreak, days: true)
            }
            if model.usageIncomplete {
                Text(L("Usage may be incomplete. See Usage for details.", "Tallene kan være ufullstendige. Se Bruk for detaljer."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.card(tint: .green, padding: 16)
    }

    private func stat(_ label: String, _ count: Int, days: Bool = false) -> some View {
        let unit = count == 1 ? L(" day", " dag") : L(" days", " dager")
        let value = days ? count.formatted(.number.locale(Localized.appLocale)) + unit : compact(count)
        return VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.callout).foregroundStyle(.secondary)
            Text(value).font(.system(size: 23, weight: .bold, design: .rounded)).monospacedDigit()
                .lineLimit(1).minimumScaleFactor(0.7).help(count.formatted(.number.locale(Localized.appLocale)))
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func panel<Content: View>(_ title: String, _ subtitle: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            content()
        }.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .card(horizontal: 16, vertical: 14)
    }

    private func records(_ report: UsageActivity) -> some View {
        panel(L("Daily records", "Dagsrekorder"), L("All time", "Hele perioden")) {
            if let date = report.tokenRecord, let total = report.days[date] {
                row(L("Most tokens", "Flest tokens"), total.tokens, detail: activityDate(date))
            }
            if let date = report.requestRecord, let total = report.days[date] {
                row(L("Most requests", "Flest forespørsler"), total.events, detail: activityDate(date))
            }
        }
    }

    private func hours(_ report: UsageActivity) -> some View {
        panel(L("Busiest hours", "Travleste timer"), L("Past 24h · Tokens", "Siste 24 t · Tokens")) {
            if report.hours.isEmpty {
                Text(L("No hourly data", "Ingen timedata")).foregroundStyle(.secondary)
            }
            ForEach(report.hours.prefix(3), id: \.key) { time, tokens in
                let style = Date.FormatStyle().weekday().hour().minute().timeZone(.specificName(.short))
                row(time.formatted(style.locale(Localized.appLocale)), tokens)
            }
        }
    }

    private func favorites(_ report: UsageActivity) -> some View {
        panel(L("Favorite models", "Favorittmodeller"), L("Tokens", "Tokens")) {
            if report.models.isEmpty {
                Text(L("No model data", "Ingen modelldata")).foregroundStyle(.secondary)
            }
            ForEach(report.models.prefix(3)) { item in
                row(item.model, item.total.tokens, detail: HistoryPane.name(item.provider))
            }
        }
    }

    private func devices(_ report: UsageActivity) -> some View {
        panel(L("Devices", "Enheter"), L("Tokens", "Tokens")) {
            ForEach(report.devices, id: \.key) { id, tokens in
                let local = model.usageSyncFolder == nil || model.usageDevices.isEmpty
                let fallback = local ? L("Local history", "Lokal historikk") : L("Unknown Mac", "Ukjent Mac")
                row(id.map { model.usageDeviceLabel($0) } ?? fallback, tokens)
            }
            if !model.syncHistory && model.usageSyncFolder != nil && !model.usageDevices.isEmpty {
                Text(L("Sync covers up to 90 days. Older history is local.",
                       "Synkronisering dekker opptil 90 dager. Eldre historikk er lokal."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if report.devices.contains(where: { $0.key == UsageSync.shared }) {
                Text(L("Requests found on multiple Macs count once. Their origin is unknown.",
                       "Forespørsler på flere Macer telles én gang. Opprinnelsen er ukjent."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func row(_ title: String, _ count: Int, detail: String? = nil) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1).truncationMode(.middle).help(title)
                if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            Text(compact(count)).fontWeight(.semibold).monospacedDigit().fixedSize()
                .help(count.formatted(.number.locale(Localized.appLocale)))
        }
    }

    private func compact(_ count: Int) -> String {
        count.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)).locale(Localized.appLocale))
    }
}

private struct ActivityCalendar: View {
    let report: UsageActivity
    @State private var selection: Date?
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let dates = report.weeks.flatMap { $0 }.compactMap { $0 }
        let peak = dates.compactMap { report.days[$0]?.tokens }.max() ?? 0
        let selected = selection.flatMap { dates.contains($0) ? $0 : nil } ?? report.today
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L("Daily activity", "Daglig aktivitet")).font(.headline)
                Text(L("Last 365 days", "Siste 365 dager")).foregroundStyle(.secondary)
                Spacer()
                Text(L("Fewer tokens", "Færre tokens"))
                HStack(spacing: 3) {
                    ForEach(0...4, id: \.self) { level in
                        RoundedRectangle(cornerRadius: 2).fill(color(level)).frame(width: 10, height: 10)
                    }
                }
                Text(L("More", "Flere"))
            }.font(.caption)
            grid(peak: peak, selected: selected)
            CardDivider()
            HStack {
                Text(activityDate(selected)).fontWeight(.medium)
                Spacer()
                if let total = report.days[selected] {
                    Text(amounts(total) + "  ·  " + apiValue(total)).monospacedDigit()
                } else {
                    Text(L("No saved usage", "Ingen lagret bruk")).foregroundStyle(.secondary)
                }
            }.font(.callout)
        }.card(horizontal: 16, vertical: 14)
    }

    private func grid(peak: Int, selected: Date) -> some View {
        HStack(spacing: 2) {
            ForEach(report.weeks.indices, id: \.self) { index in
                let week = report.weeks[index]
                VStack(spacing: 2) {
                    ForEach(week.indices, id: \.self) { i in
                        if let date = week[i] {
                            cell(date, peak: peak, selected: date == selected)
                        } else { Color.clear }
                    }
                }.overlay(alignment: .topLeading) {
                    if index < 51, let date = week[0], Calendar.current.component(.day, from: date) <= 7 {
                        Text(date, format: .dateTime.month(.abbreviated)).fixedSize().offset(y: -18)
                    }
                }
            }
        }.aspectRatio(53.0 / 7, contentMode: .fit)
            .overlay(alignment: .leading) { weekdays.offset(x: -34) }
            .font(.caption).foregroundStyle(.secondary).padding(.leading, 34).padding(.top, 18)
    }

    private var weekdays: some View {
        VStack(spacing: 2) {
            ForEach(0..<7, id: \.self) { i in
                Color.clear.overlay(alignment: .trailing) {
                    if i.isMultiple(of: 2), let date = report.weeks[1][i] {
                        Text(date, format: .dateTime.weekday(.abbreviated)).fixedSize()
                    }
                }
            }
        }.frame(width: 28)
    }

    private func cell(_ date: Date, peak: Int, selected: Bool) -> some View {
        let total = report.days[date]
        let fraction = Double(total?.tokens ?? 0) / Double(max(1, peak))
        let level = total == nil ? 0 : max(1, Int(ceil(4 * sqrt(fraction))))
        let shape = RoundedRectangle(cornerRadius: 2.5, style: .continuous)
        let label = activityDate(date) + " · " + (total.map(amounts) ?? L("No saved usage", "Ingen lagret bruk"))
        return Button { selection = date } label: {
            shape.fill(color(level)).overlay { if selected { shape.strokeBorder(Color.primary, lineWidth: 1.5) } }
                .contentShape(Rectangle())
        }.buttonStyle(.plain).help(label).accessibilityLabel(label)
            .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func color(_ level: Int) -> Color {
        if level == 0 { return .primary.opacity(0.08) }
        return Tokens.healthColor(fractionUsed: 0, colorScheme: scheme).opacity(Double(level) / 4)
    }

    private func amounts(_ total: SpendTotal) -> String {
        let tokens = total.tokens.formatted(.number.locale(Localized.appLocale))
        let requests = total.events == 1 ? L("1 request", "1 forespørsel")
            : total.events.formatted(.number.locale(Localized.appLocale)) + L(" requests", " forespørsler")
        return tokens + " tokens  ·  " + requests
    }
}

private func activityDate(_ date: Date) -> String {
    date.formatted(.dateTime.day().month(.abbreviated).year().locale(Localized.appLocale))
}

private func apiValue(_ total: SpendTotal) -> String {
    if total.pricedEvents == 0 && total.unpricedEvents > 0 { return L("Unpriced", "Uten pris") }
    let price = total.dollars.formatted(.currency(code: "USD").locale(Localized.appLocale))
    let partial = total.unpricedEvents > 0 ? L(" (partial)", " (delvis)") : ""
    return L("API value ", "API-verdi ") + price + partial
}
#endif
