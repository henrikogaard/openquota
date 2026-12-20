#if os(macOS)
import SwiftUI
import Charts
import CryptoKit
import OpenQuotaCore

/// Saved daily token and cost totals over time, by provider and model.
struct HistoryPane: View {
    enum Metric: String, Codable { case cost, tokens, limits, footprint }

    @Environment(\.colorScheme) private var colorScheme
    var model: AppModel
    @State private var range = SpendHistoryRange.hours24
    @State private var metric = Metric.tokens
    @State private var confirmingDelete = false
    @State private var showingConsent = false
    @State private var showingProfile = false
    @State private var showingClaude = false

    @State private var showingOptions = false
    @State private var focus: Date?
    @State private var showingBookmarks = false
    @State private var bookmarkName = ""
    @AppStorage("usageBookmarks") private var bookmarkData = Data()

    @State private var provider: SpendProvider?
    @State private var source: String?
    @State private var price: PriceSelection?
    @State private var byTime = false
    @State private var sort = SortColumn.tokens
    @State private var descending = true

    private enum SortColumn { case name, cost, tokens, share }
    private struct PriceSelection: Identifiable { let id: String }

    private var history: SpendHistory {
        model.usageHistory.filtered(provider: provider, source: source)
    }

    var body: some View {
        Group {
            if model.spendHistory.isEmpty && metric != .limits {
                emptyState
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        controls
                        if metric == .limits {
                            UsageCoverageView(model: model)
                        } else {
                            filters
                            if metric == .footprint {
                                FootprintView(history: history, range: range)
                            } else {
                                let now = model.spend.scannedAt ?? Date()
                                let scoped = history
                                let report = scoped.breakdown(range, now: now)
                                if report.providers.isEmpty {
                                    Text(L("No recorded usage for these filters.", "Ingen registrert bruk med disse filtrene."))
                                        .foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 160)
                                } else {
                                    overview(report, previous: scoped.previousTotal(range, now: now))
                                    if let focus, let value = report.times[focus] {
                                        HStack {
                                            Text(periodLabel(focus)).fontWeight(.semibold)
                                            Text(compact(value.tokens) + " tokens · " + cost(value)).foregroundStyle(.secondary)
                                            Spacer()
                                            Button(L("Clear selection", "Fjern markering")) { self.focus = nil }
                                        }
                                        let detail = scoped.breakdown(range, now: now, focus: focus)
                                        tokenMix(detail.total)
                                        breakdown(detail)
                                    } else {
                                        tokenMix(report.total)
                                        breakdown(report)
                                    }
                                }
                            }
                            footer
                        }
                    }.padding(.horizontal, 20).padding(.vertical, 12)
                }
            }
        }
        .safeAreaInset(edge: .top) {
            VStack(alignment: .leading, spacing: 5) {
                header
                if model.usageSyncFolder != nil && model.spendEnabled && model.usageDevices.isEmpty && model.syncProblems == 0 {
                    Text(L("Showing this Mac while preparing sync.", "Viser denne Macen mens synkronisering klargjøres."))
                        .foregroundStyle(.secondary)
                }
                if !model.spend.fileProblems.isEmpty || model.spend.recoveredFiles != nil {
                    logRecovery
                }
                if model.spend.pricingUnavailable {
                    Text(SpendCopy.noPricing).foregroundStyle(.orange)
                }
                if model.syncProblems > 0 {
                    Button(L("Sync incomplete. Review files and retry…", "Ufullstendig synkronisering. Sjekk filer og prøv igjen…")) {
                        showingOptions = true
                    }.buttonStyle(.link)
                }
                if model.spend.importUnavailable {
                    Text(L("Cannot read the import folder.", "Kan ikke lese importmappen."))
                }
                if model.overlappingDays > 0 {
                    Text(L("Some older totals may overlap. Each affected day uses the largest subtotal per provider.",
                           "Noen eldre tall kan overlappe. For disse dagene brukes den største summen per leverandør."))
                        .foregroundStyle(.orange)
                }
                if model.localOnlyDays > 0 {
                    Text(L("Some older totals are available only on this Mac.",
                           "Noen eldre totaler er bare tilgjengelige på denne Macen."))
                }
            }.font(.callout).padding(.horizontal, 20).padding(.top, 12)
        }
        .onAppear(perform: openRequestedCost)
        .onChange(of: model.requestedCost) { openRequestedCost() }
        .onChange(of: range) { focus = nil }
        .onChange(of: provider) { focus = nil }
        .onChange(of: model.usageDevice) { focus = nil }
        .onChange(of: source) { focus = nil }
        .onChange(of: metric) {
            focus = nil
            sort = metric == .cost ? .cost : .tokens
            descending = true
        }
        .onChange(of: byTime) {
            if byTime { focus = nil }
            sort = byTime ? .name : (metric == .cost ? .cost : .tokens)
            descending = true
        }
        .sheet(item: $price) { item in
            UsagePriceEditor(model: item.id, onSave: model.refreshUsage)
        }
        .sheet(isPresented: $showingOptions) { UsageOptionsView(model: model) }
        .sheet(isPresented: $showingClaude) { ClaudeHistoryView(model: model) }
        .sheet(isPresented: $showingProfile) { CodexProfileView(model: model) }
        .environment(\.locale, Localized.appLocale)
        .alert(L("Delete usage history?", "Slette brukshistorikken?"), isPresented: $confirmingDelete) {
            Button(L("Cancel", "Avbryt"), role: .cancel) {}
            Button(L("Delete", "Slett"), role: .destructive) { model.deleteSpendHistory() }
        } message: {
            Text(L("This deletes local usage and imported profile statistics. A new scan rebuilds available logs and imports. Files in shared folders stay in place.",
                   "Dette sletter lokal bruk og importert profilstatistikk. Ved neste skanning leses tilgjengelige logger og importer på nytt. Filer i delte mapper blir liggende."))
        }
        .alert(SpendCopy.enable, isPresented: $showingConsent) {
            Button(SpendCopy.enableShort) { model.setSpendEnabled(true) }
            Button(SpendCopy.cancel, role: .cancel) {}
        } message: {
            Text(SpendCopy.privacy + "\n\n" + SpendCopy.scope)
        }
    }

    private var header: some View {
        HStack {
            if let date = model.spend.scannedAt, model.spendEnabled {
                Text(SpendCopy.checked + " " + date.formatted(.dateTime.hour().minute().locale(Localized.appLocale)))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if model.spendScanning { ProgressView().controlSize(.small) }
            if !model.spendEnabled && !model.spendHistory.isEmpty {
                Button(SpendCopy.enableShort) { showingConsent = true }
            }
            if model.spendHistory.isEmpty && metric != .limits {
                Button(L("Limits", "Grenser")) { metric = .limits }
            }
            Spacer()
            ViewThatFits(in: .horizontal) {
                HStack {
                    Button(L("Claude history…", "Claude-historikk…")) { showingClaude = true }
                    Button(L("Codex profile…", "Codex-profil…")) { showingProfile = true }
                }.fixedSize()
                Menu(L("History", "Historikk")) {
                    Button(L("Claude history…", "Claude-historikk…")) { showingClaude = true }
                    Button(L("Codex profile…", "Codex-profil…")) { showingProfile = true }
                }.fixedSize()
            }
            Button(L("Sources & sync…", "Kilder og synkronisering…")) { showingOptions = true }
            Button { price = PriceSelection(id: "") } label: { Image(systemName: "dollarsign.circle") }
                .help(L("Model pricing", "Modellpriser")).accessibilityLabel(L("Model pricing", "Modellpriser"))
                .disabled(model.isDemo)
            Button { model.refreshUsage() } label: { Image(systemName: "arrow.clockwise") }
                .disabled(model.spendScanning || !model.spendEnabled || model.isDemo)
                .accessibilityLabel(L("Refresh usage", "Oppdater bruk"))
        }.foregroundStyle(.primary)
    }

    private var emptyState: some View {
        let hasStats = !model.claudeCoverage.days.isEmpty || !model.claudeCoverage.cacheTotals.isEmpty
        return ContentUnavailableView {
            Label(hasStats ? L("Claude statistics available", "Claude-statistikk er tilgjengelig")
                  : L("No History Yet", "Ingen historikk ennå"), systemImage: "chart.bar.xaxis")
        } description: {
            if model.spend.isPartial {
                Text(SpendCopy.diagnostic(.partial, summary: model.spend, total: SpendTotal()))
            } else if model.spend.pendingFiles > 0 {
                Text(SpendCopy.catchingUp(model.spend.pendingFiles))
            }
            if hasStats {
                Text(L("View cache estimates in Claude history. Charts and costs require individual request logs.",
                       "Se anslag fra mellomlageret i Claude-historikk. Diagrammer og kostnader krever logger for hver forespørsel."))
            } else {
                Text(model.spendEnabled
                     ? L("History builds as OpenQuota reads your local AI tool logs.",
                         "Historikken bygges når OpenQuota leser de lokale loggene til AI-verktøyene dine.")
                     : L("Turn on reading local AI tool logs to start saving daily token and cost totals.",
                         "Slå på lesing av lokale brukslogger for AI-verktøy for å begynne å lagre daglige token- og kostnadstall."))
            }
        } actions: {
            if !model.isDemo, hasStats {
                Button(L("Claude history…", "Claude-historikk…")) { showingClaude = true }
                Button(L("Delete History…", "Slett historikk…")) { confirmingDelete = true }
            }
            if !model.spendEnabled && !model.isDemo {
                Button(SpendCopy.enableShort) { showingConsent = true }
                    .buttonStyle(TidegaugePillButtonStyle(active: true))
            }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func openRequestedCost() {
        guard let target = model.requestedCost else { return }
        model.requestedCost = nil
        metric = .cost
        range = target
        provider = nil
        source = nil
        focus = nil
        byTime = false
    }

    private var filters: some View {
        let rows = model.usageHistory.rows
        let providers = Set(rows.map(\.provider)).sorted { Self.name($0) < Self.name($1) }
        let sources = Set(rows.lazy.filter { provider == nil || $0.provider == provider }.map(\.source)).sorted()
        return HStack {
            if !model.usageDevices.isEmpty { UsageDevicePicker(model: model) }
            Picker(L("Provider", "Leverandør"), selection: $provider) {
                Text(L("All providers", "Alle leverandører")).tag(SpendProvider?.none)
                ForEach(providers, id: \.self) { item in Text(Self.name(item)).tag(Optional(item)) }
            }.frame(maxWidth: 185)
            Picker(L("Source", "Kilde"), selection: $source) {
                Text(L("All sources", "Alle kilder")).tag(String?.none)
                ForEach(sources, id: \.self) { key in
                    let label = model.spendSourceName(key)
                    Text([label.name, label.email].compactMap { $0 }.joined(separator: " · ")).tag(Optional(key))
                }
            }.frame(maxWidth: 280)
            Spacer(minLength: 0)
            Button { showingBookmarks = true } label: {
                Label(L("Saved filters", "Lagrede filtre"), systemImage: "bookmark")
            }
            .labelStyle(.iconOnly).help(L("Saved filters", "Lagrede filtre"))
            .popover(isPresented: $showingBookmarks) { bookmarks }
            if source != nil || provider != nil || model.usageDevice != nil {
                Button {
                    source = nil
                    provider = nil
                    model.usageDevice = nil
                } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).accessibilityLabel(L("Reset filters", "Nullstill filtre"))
            }
        }.labelsHidden().lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: sources) {
            if let source, !sources.contains(source) { self.source = nil }
        }
        .onChange(of: providers) {
            if let provider, !providers.contains(provider) { self.provider = nil }
        }
    }

    private struct Bookmark: Codable {
        let name: String
        let metric: Metric
        let range: SpendHistoryRange
        let device: UUID?
        let local: Bool
        let provider: SpendProvider?
        let sourceHash: Data?
    }

    private func hash(_ key: String) -> Data { Data(SHA256.hash(data: Data(key.utf8))) }

    private var bookmarks: some View {
        let saved = (try? JSONDecoder().decode([Bookmark].self, from: bookmarkData)) ?? []
        let name = bookmarkName.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: 12) {
            Text(L("Saved filters", "Lagrede filtre")).font(.headline)
            if !saved.isEmpty {
                ScrollView {
                    ForEach(saved, id: \.name) { savedFilter($0, in: saved) }
                }.frame(height: min(CGFloat(saved.count) * 34, 220))
            }
            HStack {
                TextField(L("Name this view", "Gi visningen et navn"), text: $bookmarkName)
                    .textFieldStyle(.roundedBorder)
                Button(L("Save", "Lagre")) {
                    let item = Bookmark(name: name, metric: metric, range: range, device: model.usageDevice,
                        local: model.usageDevices.isEmpty, provider: provider, sourceHash: source.map(hash))
                    if let encoded = try? JSONEncoder().encode(saved + [item]) { bookmarkData = encoded }
                    bookmarkName = ""
                    showingBookmarks = false
                }.disabled(name.isEmpty || saved.contains { $0.name == name }).keyboardShortcut(.defaultAction)
            }
        }.frame(width: 285).padding()
    }

    private func savedFilter(_ item: Bookmark, in saved: [Bookmark]) -> some View {
        let device = item.local ? (model.usageDevices.isEmpty ? nil : model.localDevice) : item.device
        let rows = model.history(for: device).rows.filter { item.provider == nil || item.provider == $0.provider }
        let key = item.sourceHash.flatMap { digest in rows.first { hash($0.source) == digest }?.source }
        let available = (item.local || !model.usageDevices.isEmpty) && !rows.isEmpty && (item.sourceHash == nil || key != nil)
        return HStack {
            Button(item.name) {
                model.usageDevice = device
                provider = item.provider
                source = key
                metric = item.metric
                range = item.range
                focus = nil
                showingBookmarks = false
            }.disabled(!available).buttonStyle(.link).lineLimit(1)
            Spacer()
            if !available { Text(L("Unavailable", "Utilgjengelig")).font(.caption).foregroundStyle(.secondary) }
            Button {
                if let data = try? JSONEncoder().encode(saved.filter { $0.name != item.name }) { bookmarkData = data }
            } label: {
                Label(L("Remove filter", "Fjern filter"), systemImage: "trash")
            }.labelStyle(.iconOnly)
        }.frame(height: 27)
    }

    private var controls: some View {
        HStack {
            if metric != .limits {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        rangePill(L("Past 24h", "Siste 24 t"), value: .hours24)
                        rangePill(L("7 days", "7 dager"), value: .days7)
                        rangePill(L("30 days", "30 dager"), value: .days30)
                        rangePill(L("90 days", "90 dager"), value: .days90)
                        Menu {
                            rangeSelection
                        } label: {
                            Text(otherRange)
                        }.fixedSize()
                    }.fixedSize()
                    rangeSelection.labelsHidden().frame(maxWidth: 160)
                }
            }
            Spacer()
            metricPills
        }
    }

    private var otherRange: String {
        switch range {
        case .today: L("Today", "I dag")
        case .yesterday: L("Yesterday", "I går")
        case .year: L("1 year", "1 år")
        case .all: L("All", "Alt")
        default: L("More", "Mer")
        }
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
            Text(L("Past 24h", "Siste 24 t")).tag(SpendHistoryRange.hours24)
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
            metricPill(L("Limits", "Grenser"), value: .limits)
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

    private func overview(_ report: UsageBreakdown, previous: SpendTotal?) -> some View {
        let total = report.total
        let providers = report.providers.keys.sorted {
            value(report.providers[$0]!) > value(report.providers[$1]!)
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 22) {
                VStack(alignment: .leading, spacing: 9) {
                    Text(metric == .tokens ? L("Processed tokens", "Behandlede tokens") : SpendCopy.title)
                        .font(.callout.weight(.medium)).foregroundStyle(.secondary)
                    Text(metric == .tokens ? compact(total.tokens) : cost(total))
                        .font(.system(size: 30, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.6)
                        .help(total.tokens.formatted() + " · " + cost(total))
                    Text(sessions(total) + " · " + L("\(total.events) requests", "\(total.events) forespørsler"))
                        .font(.caption).foregroundStyle(.secondary)
                    if let previous, value(previous) > 0, !model.usageIncomplete,
                       (metric == .tokens || (previous.unpricedEvents == 0 && total.unpricedEvents == 0)),
                       model.usageDevices.isEmpty || model.usageDevice == model.localDevice || model.syncHistory || ![.year, .days90].contains(range) {
                        let change = (value(total) - value(previous)) / value(previous)
                        let label = change.formatted(.percent.sign(strategy: .always()).precision(.fractionLength(1)).locale(Localized.appLocale))
                        Text(label + (range == .today ? L(" vs all of yesterday", " fra hele gårsdagen")
                                                      : L(" vs previous period", " fra forrige periode")))
                            .font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            .help(metric == .tokens ? previous.tokens.formatted() + " tokens" : cost(previous))
                    }
                    if let coverage = total.pricingCoverage {
                        let amount = coverage.formatted(.percent.precision(.fractionLength(0...2)).rounded(rule: .down).locale(Localized.appLocale))
                        Text(L("\(amount) of tokens priced", "\(amount) av tokens har pris"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(providers, id: \.self) { tool in
                        if let row = report.providers[tool] {
                            Button { provider = provider == tool ? nil : tool } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Circle().fill(color(tool)).frame(width: 8, height: 8)
                                        Text(Self.name(tool)).lineLimit(1).fontWeight(.medium)
                                        Spacer()
                                        Text(metric == .tokens ? compact(row.tokens) : cost(row))
                                            .monospacedDigit().fontWeight(.semibold)
                                    }
                                    Text([share(row, of: total), sessions(row), metric == .tokens ? cost(row) : compact(row.tokens) + " tokens"].joined(separator: " · "))
                                        .font(.caption).foregroundStyle(.secondary)
                                }.contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(width: 235, alignment: .leading)
                VStack(alignment: .leading, spacing: 12) {
                    Text(range == .hours24 ? L("Hourly usage", "Bruk per time") : L("Usage over time", "Bruk over tid"))
                        .font(.callout.weight(.medium))
                    chart(report, providers: providers)
                }
            }
            if metric == .cost {
                let recorded = "\(SpendCopy.recorded) \(money(total.recordedUSD))"
                let estimated = "\(SpendCopy.estimated) \(money(total.estimatedUSD))"
                Text([SpendCopy.notBill, recorded, estimated].joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if total.unpricedEvents > 0 {
                Text("\(total.unpricedEvents) " + SpendCopy.unpriced + " · " +
                     L("Select a model below to set prices.", "Velg en modell nedenfor for å angi priser."))
                    .font(.callout).foregroundStyle(.orange)
            }
        }.card(horizontal: 16, vertical: 14)
    }

    private func sessions(_ total: SpendTotal) -> String {
        let n = total.sessions.count
        if n == 0 { return L("Sessions unknown", "Ukjent antall økter") }
        return n == 1 ? L("1 session", "1 økt") : L("\(n) sessions", "\(n) økter")
    }

    private func chart(_ report: UsageBreakdown, providers: [SpendProvider]) -> some View {
        Chart(report.series) { point in
            if report.times.count == 1 {
                BarMark(x: .value(L("Provider", "Leverandør"), Self.name(point.provider)),
                        y: .value(metric == .cost ? "USD" : "Tokens", value(point.total)))
                    .foregroundStyle(color(point.provider)).cornerRadius(4)
            } else {
                LineMark(x: .value(L("Time", "Tid"), point.start),
                         y: .value(metric == .cost ? "USD" : "Tokens", value(point.total)))
                    .foregroundStyle(by: .value(L("Provider", "Leverandør"), point.provider.rawValue))
                    .interpolationMethod(.monotone)
                    .lineStyle(.init(lineWidth: 1.8))
            }
        }
        .chartForegroundStyleScale(domain: providers.map(\.rawValue), range: providers.map(color))
        .chartLegend(.hidden)
        .chartXAxis { AxisMarks(values: .automatic(desiredCount: 5)) }
        .chartYAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) { mark in
                AxisGridLine().foregroundStyle(.secondary.opacity(0.15))
                AxisValueLabel {
                    if let n = mark.as(Double.self) {
                        Text(n.formatted(.number.notation(.compactName).locale(Localized.appLocale)))
                    }
                }
            }
        }
        .chartOverlay { proxy in
            if report.times.count > 1 {
                UsageChartCursor(proxy: proxy, times: report.times, focus: $focus, select: { byTime = false }) { date, total in
                    periodLabel(date) + " · " + compact(total.tokens) + " tokens · " + cost(total)
                }
            }
        }
        .frame(height: 174).padding(.bottom, report.times.count > 1 ? 18 : 0)
    }

    private func tokenMix(_ total: SpendTotal) -> some View {
        let items: [(String, Int, Color)] = [
            (L("Uncached input", "Ubufret inndata"), total.inputTokens, .blue),
            (L("Cache read", "Lest fra buffer"), total.cacheReadTokens, .indigo),
            (L("Cache write", "Skrevet til buffer"), total.cacheWriteTokens, .teal),
            (L("Output", "Utdata"), total.outputTokens, .orange)
        ]
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                ForEach(items.indices, id: \.self) { i in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 5) {
                            Circle().fill(items[i].2).frame(width: 7, height: 7)
                            Text(items[i].0).font(.caption).foregroundStyle(.secondary)
                        }
                        Text(compact(items[i].1)).fontWeight(.semibold).help(items[i].1.formatted())
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                VStack(alignment: .trailing, spacing: 4) {
                    Text(L("Cache savings", "Spart med buffer")).font(.caption).foregroundStyle(.secondary)
                    Text(total.pricedEvents == 0 ? "—" : money(total.savingsUSD)).fontWeight(.semibold)
                }.help(L("Estimated savings on cache reads with known rates.",
                         "Anslått besparelse ved bufferlesing med kjente priser."))
            }
            GeometryReader { frame in
                HStack(spacing: 0) {
                    ForEach(items.indices, id: \.self) { i in
                        items[i].2.frame(width: frame.size.width * CGFloat(items[i].1) / CGFloat(max(1, total.tokens)))
                    }
                }.clipShape(Capsule())
            }.frame(height: 7)
        }.card(horizontal: 16, vertical: 13)
    }

    private struct Detail: Identifiable {
        let id: String
        let name: String
        let provider: SpendProvider?
        let total: SpendTotal
    }

    private var periodTitle: String {
        switch range.granularity {
        case .hour: L("Hour", "Time")
        case .weekOfYear: L("Week", "Uke")
        case .month: L("Month", "Måned")
        default: L("Day", "Dag")
        }
    }

    private func periodLabel(_ date: Date) -> String {
        let style = Date.FormatStyle().locale(Localized.appLocale).month(.abbreviated)
        return switch range.granularity {
        case .hour: date.formatted(style.day().hour().minute().timeZone(.specificName(.short)))
        case .month: date.formatted(style.year())
        default: date.formatted(style.day().year())
        }
    }

    private func details(_ report: UsageBreakdown) -> [Detail] {
        var items: [Detail]
        if byTime {
            items = report.times.map { date, total in
                let name = periodLabel(date)
                return Detail(id: date.ISO8601Format(), name: name, provider: nil, total: total)
            }
        } else {
            items = report.models.map { Detail(id: $0.id, name: $0.model, provider: $0.provider, total: $0.total) }
        }
        func key(_ row: Detail) -> Double {
            switch sort {
            case .tokens: Double(row.total.tokens)
            case .cost: row.total.dollars
            case .share: value(row.total)
            case .name: 0
            }
        }
        return items.sorted { left, right in
            let (a, b) = descending ? (right, left) : (left, right)
            if sort == .name, !byTime, a.name != b.name { return a.name < b.name }
            return (key(a), a.id) < (key(b), b.id)
        }
    }

    private func column(_ title: String, _ key: SortColumn) -> some View {
        Button {
            descending = sort == key ? !descending : key != .name
            sort = key
        } label: {
            HStack(spacing: 4) {
                Text(title)
                if key == sort { Image(systemName: descending ? "chevron.down" : "chevron.up").font(.caption2) }
            }
        }.buttonStyle(.plain).foregroundStyle(.secondary)
    }

    private func breakdown(_ report: UsageBreakdown) -> some View {
        let title = L("Model", "Modell")
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionHeader(title: L("Breakdown", "Fordeling"))
                Spacer()
                Picker(L("Group by", "Grupper etter"), selection: $byTime) {
                    Text(title).tag(false)
                    Text(periodTitle).tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 165)
            }
            HStack {
                column(byTime ? periodTitle : title, .name)
                Spacer()
                column(L("Cost", "Kostnad"), .cost).frame(width: 126, alignment: .trailing)
                column(L("Share", "Andel"), .share).frame(width: 68, alignment: .trailing)
                column("Tokens", .tokens).frame(width: 86, alignment: .trailing)
            }.font(.caption)
            LazyVStack(spacing: 9) {
                ForEach(details(report)) { row in
                    CardDivider()
                    HStack {
                        if let tool = row.provider {
                            Circle().fill(color(tool)).frame(width: 7, height: 7)
                            Button { price = PriceSelection(id: row.name) } label: {
                                Text(row.name.isEmpty ? L("Unknown", "Ukjent") : row.name)
                                    .lineLimit(1).truncationMode(.middle)
                                Image(systemName: "pencil").foregroundStyle(.secondary)
                            }
                            .disabled(model.isDemo || row.name.isEmpty).buttonStyle(.plain)
                            .help(Self.name(tool) + " · " + row.name + " · " + L("Edit prices", "Rediger priser"))
                        } else { Text(row.name) }
                        Spacer()
                        Text(cost(row.total)).frame(width: 126, alignment: .trailing)
                            .foregroundStyle(row.total.unpricedEvents > 0 ? Color.orange : Color.primary)
                            .help("\(row.total.unpricedEvents) " + SpendCopy.unpriced)
                        Text(share(row.total, of: report.total)).foregroundStyle(.secondary)
                            .frame(width: 68, alignment: .trailing)
                        Text(compact(row.total.tokens)).frame(width: 86, alignment: .trailing)
                            .help(row.total.tokens.formatted())
                    }.monospacedDigit().font(.callout)
                }
            }
        }.card(horizontal: 16, vertical: 14)
    }

    private var logRecovery: some View {
        let summary = model.spend
        let problems = summary.fileProblems.keys.sorted { $0.rawValue < $1.rawValue }
            .map { "\(Self.name($0)) · \(summary.fileProblems[$0] ?? 0)" }.joined(separator: "   ")
        let counts = [
            summary.recoveredFiles.map { L("\($0) recovered", "\($0) gjenopprettet") },
            L("\(summary.retryableFiles) unreadable", "\(summary.retryableFiles) uleselige"),
            L("\(summary.skippedFiles) too large", "\(summary.skippedFiles) for store")
        ].compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                if problems.isEmpty {
                    Label(L("Log recheck complete", "Loggsjekk fullført"), systemImage: "checkmark.circle")
                        .foregroundStyle(.secondary)
                } else {
                    Label(L("Incomplete files on this Mac", "Ufullstendige filer på denne Macen") + "   " + problems,
                          systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                }
                Text(L("All dates", "Alle datoer") + " · " + counts)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if !problems.isEmpty {
                Button(L("Recheck logs", "Sjekk logger igjen"), action: model.recheckLogs)
                    .disabled(model.isDemo || !model.spendEnabled || model.spendScanning ||
                              summary.pendingFiles > 0 || summary.retryableFiles == 0)
                    .help(L("Recheck unreadable logs after repairs. Oversized files stay excluded.",
                            "Sjekk uleselige logger på nytt etter reparasjon. For store filer utelates."))
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.spend.pendingFiles > 0 {
                NoticeCallout(icon: "arrow.triangle.2.circlepath", text: SpendCopy.catchingUp(model.spend.pendingFiles), tint: .secondary)
            }
            if model.spend.fileProblems.isEmpty && model.spend.isPartial {
                Text(SpendCopy.partial).font(.caption).foregroundStyle(.orange)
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
        if !model.usageDevices.isEmpty {
            if model.syncHistory {
                return L("Sync includes older days. All Macs counts shared requests once. Each Mac includes its own copies.",
                         "Synkronisering inkluderer eldre dager. Alle Macer teller delte forespørsler én gang. Hver Mac inkluderer egne kopier.")
            }
            return L("All Macs counts shared requests once. Each Mac includes its own copies. Sync covers 90 days. Older history is local.",
                     "Alle Macer teller delte forespørsler én gang. Hver Mac inkluderer egne kopier. Synkronisering dekker 90 dager. Eldre historikk er lokal.")
        }
        let since = model.spendHistory.firstDay ?? ""
        return L("Daily totals saved on this Mac since \(since). Claude Code deletes its own logs after 30 days by default; OpenQuota keeps these totals. Costs are API-rate estimates, not your bill.",
                 "Dagstotaler lagret på denne Macen siden \(since). Claude Code sletter sine egne logger etter 30 dager som standard; OpenQuota beholder disse tallene. Kostnadene er anslag etter API-pris, ikke fakturaen din.")
    }

    private func value(_ total: SpendTotal) -> Double {
        metric == .cost ? total.dollars : Double(total.tokens)
    }

    private func compact(_ number: Int) -> String {
        number.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)).locale(Localized.appLocale))
    }

    private func money(_ amount: Double) -> String {
        amount.formatted(.currency(code: "USD").locale(Localized.appLocale))
    }

    private func cost(_ total: SpendTotal) -> String {
        total.pricedEvents == 0 && total.unpricedEvents > 0 ? L("Unpriced", "Uten pris") : money(total.dollars)
    }

    private func share(_ row: SpendTotal, of total: SpendTotal) -> String {
        guard value(total) > 0 else { return "—" }
        let fraction = value(row) / value(total)
        if fraction > 0 && fraction < 0.001 { return "<0.1%" }
        return fraction.formatted(.percent.precision(.fractionLength(1)).locale(Localized.appLocale))
    }

    static func name(_ provider: SpendProvider) -> String {
        switch provider {
        case .claude: "Claude"
        case .codex: "Codex"
        case .opencode: "OpenCode"
        case .opencodeConsole: "OpenCode Console"
        case .vibe: "Vibe"
        case .mistralVibeCLI: "Mistral Vibe CLI"
        case .copilot: "Copilot"
        case .antigravity: "Antigravity"
        case .custom: L("Custom", "Egendefinert")
        default: SpecLibrary.all.first { $0.id == provider.rawValue }?.displayName ?? provider.rawValue.capitalized
        }
    }

    private func color(_ provider: SpendProvider) -> Color {
        SpendPanel.tileAccent(provider, colorScheme: colorScheme)
    }
}

private struct UsageChartCursor: View {
    let proxy: ChartProxy
    let times: [Date: SpendTotal]
    @Binding var focus: Date?
    let select: () -> Void
    let label: (Date, SpendTotal) -> String
    @State private var hover: Date?

    var body: some View {
        GeometryReader { geometry in
            if let frame = proxy.plotFrame {
                let plot = geometry[frame]
                let selected = hover ?? focus
                if let selected, let x = proxy.position(forX: selected), times[selected] != nil {
                    Rectangle().fill(Color.secondary.opacity(0.7)).frame(width: 1, height: plot.height)
                        .offset(x: plot.minX + x, y: plot.minY)
                }
                let caption = selected.flatMap { date in times[date].map { label(date, $0) } }
                Text(caption ?? L("Click a point to see its models", "Klikk på et punkt for å se modellene"))
                    .font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
                    .offset(y: geometry.size.height + 4)
                Color.clear.contentShape(Rectangle())
                    .onContinuousHover { phase in
                        if case .active(let point) = phase { hover = nearest(point, plot) } else { hover = nil }
                    }
                    .onTapGesture { point in
                        guard let date = nearest(point, plot) else { return }
                        focus = focus == date ? nil : date
                        select()
                    }
            }
        }
    }

    private func nearest(_ point: CGPoint, _ plot: CGRect) -> Date? {
        guard plot.contains(point), let date: Date = proxy.value(atX: point.x - plot.minX) else { return nil }
        return times.keys.min { abs($0.timeIntervalSince(date)) < abs($1.timeIntervalSince(date)) }
    }
}
#endif
