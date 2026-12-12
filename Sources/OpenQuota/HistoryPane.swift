#if os(macOS)
import SwiftUI
import Charts
import OpenQuotaCore

/// Saved daily token and cost totals over time, by provider and model.
struct HistoryPane: View {
    enum Metric: Hashable { case cost, tokens, footprint }

    @Environment(\.colorScheme) private var colorScheme
    var model: AppModel
    @State private var range = SpendHistoryRange.days30
    @State private var metric = Metric.cost
    @State private var confirmingDelete = false
    @State private var showingConsent = false
    @State private var showingProfile = false

    private var history: SpendHistory { model.spendHistory }

    private var summaryTint: Color {
        if metric == .tokens {
            return colorScheme == .dark
                ? Color(red: 0.42, green: 0.67, blue: 0.98)
                : Color(red: 0.14, green: 0.44, blue: 0.86)
        }
        return colorScheme == .dark
            ? Color(red: 0.96, green: 0.68, blue: 0.25)
            : Color(red: 0.82, green: 0.44, blue: 0.04)
    }

    var body: some View {
        Group {
            if history.isEmpty {
                emptyState
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        controls
                        if metric == .footprint {
                            FootprintView(history: history, range: range)
                        } else {
                            summary
                            chart
                            models
                        }
                        footer
                    }
                    .padding(20)
                }
            }
        }
        .safeAreaInset(edge: .top) {
            if model.subscriptionConnections.contains(where: { $0.kind == .codexAppServer }) {
                Button(L("Codex profile…", "Codex-profil…")) { showingProfile = true }
                    .frame(maxWidth: .infinity, alignment: .trailing).padding(.horizontal, 20)
            }
        }
        .sheet(isPresented: $showingProfile) { CodexProfileView(model: model) }
        .environment(\.locale, Localized.appLocale)
        .alert(L("Delete usage history?", "Slette brukshistorikken?"), isPresented: $confirmingDelete) {
            Button(L("Cancel", "Avbryt"), role: .cancel) {}
            Button(L("Delete", "Slett"), role: .destructive) { model.deleteSpendHistory() }
        } message: {
            Text(L("Saved daily totals are deleted. OpenQuota rebuilds what your local AI tool logs still hold; older days are gone for good.",
                   "Lagrede dagstotaler slettes. OpenQuota bygger opp igjen det loggene til AI-verktøyene dine fortsatt har; eldre dager er borte for godt."))
        }
        .alert(SpendCopy.enable, isPresented: $showingConsent) {
            Button(SpendCopy.enableShort) { model.setSpendEnabled(true) }
            Button(SpendCopy.cancel, role: .cancel) {}
        } message: {
            Text(SpendCopy.privacy + "\n\n" + SpendCopy.scope)
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label(L("No History Yet", "Ingen historikk ennå"), systemImage: "chart.bar.xaxis")
        } description: {
            Text(model.spendEnabled
                 ? L("History builds as OpenQuota reads your local AI tool logs.",
                     "Historikken bygges når OpenQuota leser de lokale loggene til AI-verktøyene dine.")
                 : L("Turn on reading local AI tool logs to start saving daily token and cost totals.",
                     "Slå på lesing av lokale brukslogger for AI-verktøy for å begynne å lagre daglige token- og kostnadstall."))
        } actions: {
            if !model.spendEnabled && !model.isDemo {
                Button(SpendCopy.enableShort) { showingConsent = true }
                    .buttonStyle(TidegaugePillButtonStyle(active: true))
            }
        }
    }

    private var controls: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { rangePills; Spacer(); metricPills }
            VStack(alignment: .leading, spacing: 10) { rangePills; metricPills }
            HStack {
                rangeSelection.pickerStyle(.menu).labelsHidden()
                Spacer()
                metricPills
            }
        }
    }

    private var rangePills: some View {
        HStack(spacing: 5) {
            rangePill(L("Today", "I dag"), value: .today)
            rangePill(L("Yesterday", "I går"), value: .yesterday)
            rangePill(L("7 Days", "7 dager"), value: .days7)
            rangePill(L("30 Days", "30 dager"), value: .days30)
            rangePill(L("90 Days", "90 dager"), value: .days90)
            rangePill(L("1 Year", "1 år"), value: .year)
            rangePill(L("All", "Alt"), value: .all)
        }
        .fixedSize()
    }

    private func rangePill(_ title: String, value: SpendHistoryRange) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { range = value }
        } label: {
            Text(title).lineLimit(1)
        }
        .buttonStyle(TidegaugePillButtonStyle(active: range == value, compact: true))
        .accessibilityAddTraits(range == value ? .isSelected : [])
    }

    private var rangeSelection: some View {
        Picker(L("Range", "Periode"), selection: $range) {
            Text(L("Today", "I dag")).tag(SpendHistoryRange.today)
            Text(L("Yesterday", "I går")).tag(SpendHistoryRange.yesterday)
            Text(L("Last 7 Days", "Siste 7 dager")).tag(SpendHistoryRange.days7)
            Text(L("30 Days", "30 dager")).tag(SpendHistoryRange.days30)
            Text(L("90 Days", "90 dager")).tag(SpendHistoryRange.days90)
            Text(L("1 Year", "1 år")).tag(SpendHistoryRange.year)
            Text(L("All", "Alt")).tag(SpendHistoryRange.all)
        }
    }

    private var metricPills: some View {
        HStack(spacing: 5) {
            metricPill(L("Cost", "Kostnad"), value: .cost)
            metricPill(L("Tokens", "Tokens"), value: .tokens)
            metricPill(L("Footprint", "Fotavtrykk"), value: .footprint)
        }
        .fixedSize()
    }

    private func metricPill(_ title: String, value: Metric) -> some View {
        Button {
            withAnimation(.snappy(duration: 0.2)) { metric = value }
        } label: {
            Text(title).lineLimit(1)
        }
        .buttonStyle(TidegaugePillButtonStyle(active: metric == value, compact: true))
        .accessibilityAddTraits(metric == value ? .isSelected : [])
    }

    private var summary: some View {
        let total = history.total(range)
        let rows = history.sources(range)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(metric == .cost ? SpendCopy.title : L("Token Volume", "Tokenvolum"))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(summaryTint)
                Spacer()
                Text(metric == .cost ? SpendCopy.notBill : L("Input, output and cache", "Inndata, utdata og hurtigbuffer"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            Text(format(total))
                .font(.system(size: 32, weight: .bold, design: .rounded))
                .monospacedDigit()
            if metric == .cost, total.unpricedEvents > 0 {
                NoticeCallout(
                    icon: "exclamationmark.triangle",
                    text: L("\(total.unpricedEvents) usage records are excluded from API value because model pricing is missing.",
                            "\(total.unpricedEvents) bruksposter er utelatt fra API-verdien fordi modellpriser mangler."),
                    tint: .orange
                )
            }
            if !rows.isEmpty {
                CardDivider()
                let colors = sourceColors
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
                    ForEach(rows) { row in
                        let name = model.spendSourceName(row.source)
                        GridRow {
                            HStack(spacing: 7) {
                                Circle().fill(colors[row.source] ?? .gray).frame(width: 6.5, height: 6.5)
                                Text(name.name).fontWeight(.medium)
                                if let email = name.email {
                                    Text(email).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            Text(format(row.total))
                                .fontWeight(.semibold)
                                .monospacedDigit()
                                .gridColumnAlignment(.trailing)
                        }
                        .font(.system(size: 12.5))
                    }
                }
            }
        }
        .card(tint: summaryTint, horizontal: 16, vertical: 14)
    }

    /// Oranges for Claude sources, greens for Codex, in order of size; the
    /// other tools have one source each and keep their own color.
    private var sourceColors: [String: Color] {
        let claude: [Color] = [.orange, .red, .yellow, .brown, .pink]
        let codex: [Color] = [.green, .teal, .mint, .cyan, .indigo]
        var colors: [String: Color] = [:]
        var used: [SpendProvider: Int] = [:]
        for row in history.sources(.all) {
            let palette = switch row.provider {
            case .claude: claude
            case .codex: codex
            case .opencode, .vibe, .copilot, .antigravity: [Self.color(row.provider)]
            }
            let index = used[row.provider, default: 0]
            colors[row.source] = palette[index % palette.count]
            used[row.provider] = index + 1
        }
        return colors
    }

    private var chart: some View {
        let buckets = history.buckets(range)
        let colors = sourceColors
        let keys = colors.keys.sorted()
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: L("Usage Over Time", "Bruk over tid"))
            Chart(buckets) { bucket in
                BarMark(
                    x: .value(L("Date", "Dato"), bucket.start, unit: range.granularity),
                    y: .value(metric == .cost ? L("Cost", "Kostnad") : L("Tokens", "Tokens"), value(bucket.total)))
                .foregroundStyle(by: .value(L("Source", "Kilde"), bucket.source))
                .cornerRadius(4)
            }
            .chartForegroundStyleScale(domain: keys, range: keys.map { colors[$0] ?? .gray })
            .chartLegend(.hidden)
            .chartXAxis {
                if range == .today || range == .yesterday {
                    AxisMarks(values: .stride(by: .day)) {
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                            .foregroundStyle(.primary.opacity(0.12))
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    }
                } else {
                    AxisMarks(values: .automatic(desiredCount: 7))
                }
            }
            .chartYAxis {
                AxisMarks { mark in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                        .foregroundStyle(.primary.opacity(0.12))
                    AxisValueLabel {
                        if let number = mark.as(Double.self) { Text(axisLabel(number)) }
                    }
                }
            }
            .frame(height: 185)
        }
        .card(horizontal: 16, vertical: 14)
    }

    private var models: some View {
        let top = history.topModels(range)
        return VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: L("Top models", "Mest brukte modeller"))
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                ForEach(top) { row in
                    GridRow {
                        HStack(spacing: 7) {
                            Circle().fill(Self.color(row.provider)).frame(width: 6.5, height: 6.5)
                            Text(row.model.isEmpty ? L("Unknown", "Ukjent") : row.model)
                                .fontWeight(.medium)
                                .lineLimit(1).truncationMode(.middle)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Text(row.total.tokens.formatted(.number.notation(.compactName)))
                            .monospacedDigit().foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                        Text(row.total.pricedEvents == 0 && row.total.unpricedEvents > 0
                             ? "—" : row.total.dollars.formatted(.currency(code: "USD")))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                            .gridColumnAlignment(.trailing)
                            .help(row.total.unpricedEvents > 0
                                  ? L("\(row.total.unpricedEvents) requests have no known price and are excluded from cost.",
                                      "\(row.total.unpricedEvents) forespørsler har ingen kjent pris og er utelatt fra kostnaden.")
                                  : "")
                    }
                    .font(.system(size: 12.5))
                }
            }
        }
        .card(horizontal: 16, vertical: 14)
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.spend.pendingFiles > 0 {
                NoticeCallout(icon: "arrow.triangle.2.circlepath", text: SpendCopy.catchingUp(model.spend.pendingFiles), tint: .secondary)
            }
            if model.spend.unreadableFiles > 0 {
                NoticeCallout(
                    icon: "exclamationmark.circle",
                    text: L("\(model.spend.unreadableFiles) log files contain unreadable records; saved totals may be incomplete.",
                            "\(model.spend.unreadableFiles) loggfiler inneholder uleselige poster; lagrede totaler kan være ufullstendige."),
                    tint: .secondary
                )
            }
            if model.spend.skippedFiles > 0 {
                NoticeCallout(
                    icon: "exclamationmark.circle",
                    text: L("\(model.spend.skippedFiles) log files are too large to read and are left out.",
                            "\(model.spend.skippedFiles) loggfiler er for store til å leses og er utelatt."),
                    tint: .secondary
                )
            }
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(savedNote)
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !model.spendEnabled {
                        Text(L("Reading local logs is off, so no new days are saved.",
                               "Lesing av lokale logger er av, så nye dager lagres ikke."))
                            .font(.caption).foregroundStyle(.orange)
                    }
                }
                Spacer(minLength: 8)
                Button(L("Delete History…", "Slett historikk…")) { confirmingDelete = true }
                    .buttonStyle(TidegaugePillButtonStyle(compact: true))
                    .disabled(model.isDemo)
            }
        }
    }

    private var savedNote: String {
        let since = history.firstDay ?? ""
        return L("Daily totals saved on this Mac since \(since). Claude Code deletes its own logs after 30 days by default; OpenQuota keeps these totals. Costs are API-rate estimates, not your bill.",
                 "Dagstotaler lagret på denne Macen siden \(since). Claude Code sletter sine egne logger etter 30 dager som standard; OpenQuota beholder disse tallene. Kostnadene er anslag etter API-pris, ikke fakturaen din.")
    }

    private func value(_ total: SpendTotal) -> Double {
        metric == .cost ? total.dollars : Double(total.tokens)
    }

    private func format(_ total: SpendTotal) -> String {
        metric == .cost
            ? total.dollars.formatted(.currency(code: "USD"))
            : total.tokens.formatted(.number.notation(.compactName))
    }

    private func axisLabel(_ value: Double) -> String {
        metric == .cost
            ? value.formatted(.currency(code: "USD").precision(.fractionLength(0)))
            : value.formatted(.number.notation(.compactName))
    }

    static func name(_ provider: SpendProvider) -> String {
        switch provider {
        case .claude: "Claude"
        case .codex: "Codex"
        case .opencode: "OpenCode"
        case .vibe: "Vibe"
        case .copilot: "Copilot"
        case .antigravity: "Antigravity"
        }
    }

    static func color(_ provider: SpendProvider) -> Color {
        switch provider {
        case .claude: .orange
        case .codex: .green
        case .opencode: .blue
        case .vibe: .purple
        case .copilot: .gray
        case .antigravity: .indigo
        }
    }
}
#endif
