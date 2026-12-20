#if os(macOS)
import SwiftUI
import OpenQuotaCore

struct SpendPanel: View {
    @Environment(\.colorScheme) private var colorScheme
    var model: AppModel
    var onOpenHistory: (() -> Void)?
    @State private var period = SpendPeriod.today
    @State private var showingConsent = false

    private var total: SpendTotal { model.spend.total(period: period) }
    private var hasReading: Bool { model.spend.hasReading }

    private var defaultAccent: Color {
        colorScheme == .dark
            ? Color(red: 0.95, green: 0.72, blue: 0.28)
            : Color(red: 0.78, green: 0.50, blue: 0.06)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if model.spendEnabled {
                periodPills
                spendCard
            } else {
                enableCard
            }
        }
        .alert(SpendCopy.enable, isPresented: $showingConsent) {
            Button(SpendCopy.enableShort) { model.setSpendEnabled(true) }
            Button(SpendCopy.cancel, role: .cancel) {}
        } message: {
            Text(SpendCopy.privacy + "\n\n" + SpendCopy.scope)
        }
    }

    /// Tidegauge-style capsule selector row above the hero spend card.
    private var periodPills: some View {
        HStack(spacing: 6) {
            ForEach(SpendPeriod.allCases, id: \.self) { value in
                Button {
                    withAnimation(.snappy(duration: 0.2)) { period = value }
                } label: {
                    Text(SpendCopy.period(value))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(TidegaugePillButtonStyle(active: period == value, compact: true))
                .accessibilityAddTraits(period == value ? .isSelected : [])
            }
        }
    }

    private func openHistory() {
        model.usageDevice = model.usageDevices.isEmpty ? nil : model.localDevice
        model.requestedCost = switch period {
        case .today: .today
        case .yesterday: .yesterday
        case .sevenDays: .days7
        case .thirtyDays: .days30
        }
        onOpenHistory?()
    }

    private var spendCard: some View {
        let totals = model.spend.providerTotals(period: period)
        let providers = SpendProvider.allCases.filter {
            $0 == .claude || $0 == .codex || (totals[$0]?.events ?? 0) > 0
        }
        let shares = providers.map { ($0, totals[$0]?.dollars ?? 0) }.filter { $0.1 > 0 }
        let accentColor = shares.max(by: { $0.1 < $1.1 }).map {
            Self.tileAccent($0.0, colorScheme: colorScheme)
        } ?? defaultAccent
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(SpendCopy.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accentColor)
                Spacer(minLength: 4)
                if model.spendScanning { ProgressView().controlSize(.mini) }
                Text(SpendCopy.thisMac)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if onOpenHistory != nil {
                    Button(action: openHistory) {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10, weight: .semibold))
                            .modifier(InlineIconHover())
                    }
                    .buttonStyle(.plain)
                    .help(L("Open Usage", "Åpne Bruk"))
                    .accessibilityLabel(L("Open Usage", "Åpne Bruk"))
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(model.spend.showsDollarTotal(for: total) ? money(total.dollars) : "—")
                    .font(.system(size: 27, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 4)
                Text(SpendCopy.notBill)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            if hasReading {
                if let series = dailySeries, series.count > 1 {
                    SpendSparkline(values: series, tint: accentColor)
                        .frame(height: 30)
                        .padding(.top, 1)
                }
                SpendSplitBar(shares: shares)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), alignment: .leading)],
                          alignment: .leading, spacing: 4) {
                    ForEach(providers, id: \.self) { provider($0, value: totals[$0] ?? SpendTotal()) }
                }
                .font(.system(size: 11.5))
                if total.recordedUSD > 0 {
                    Text("\(SpendCopy.recorded): \(money(total.recordedUSD)) · \(SpendCopy.estimated): \(money(total.estimatedUSD))")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }

            if let warning {
                if model.spend.warning(for: total) == .partial, onOpenHistory != nil {
                    Button(action: openHistory) {
                        HStack(spacing: 6) {
                            NoticeCallout(icon: "info.circle", text: warning)
                            Text(L("Review", "Se mer")).font(.caption).foregroundStyle(.tint)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } else {
                    NoticeCallout(icon: "info.circle", text: warning)
                }
            }

            if let updated = model.spend.scannedAt {
                Text(SpendCopy.checked + " " + updated.formatted(.relative(presentation: .named).locale(Localized.appLocale)))
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
        .card(tint: accentColor)
    }

    private var enableCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(SpendCopy.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(defaultAccent)
                Spacer()
                Text(SpendCopy.thisMac)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            HStack(alignment: .center, spacing: 12) {
                Text(SpendCopy.intro)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button(SpendCopy.enableShort) { showingConsent = true }
                    .buttonStyle(TidegaugePillButtonStyle(active: true, compact: true))
            }
        }
        .card(tint: defaultAccent)
    }

    /// Daily USD totals across the active multi-day range for the Tidegauge sparkline.
    private var dailySeries: [Double]? {
        let dayCount: Int
        switch period {
        case .today, .yesterday: return nil
        case .sevenDays: dayCount = 7
        case .thirtyDays: dayCount = 30
        }
        return Self.dailySeries(from: model.spend.days, dayCount: dayCount)
    }

    static func dailySeries(from days: [SpendDay], dayCount: Int) -> [Double]? {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        guard let start = calendar.date(byAdding: .day, value: -(dayCount - 1), to: today) else { return nil }
        var byDay: [Date: Double] = [:]
        for entry in days {
            let day = calendar.startOfDay(for: entry.date)
            guard day >= start && day <= today else { continue }
            byDay[day, default: 0] += entry.total.dollars
        }
        var series: [Double] = []
        series.reserveCapacity(dayCount)
        for offset in 0..<dayCount {
            if let day = calendar.date(byAdding: .day, value: offset, to: start) {
                series.append(byDay[day, default: 0])
            }
        }
        return series.contains(where: { $0 > 0 }) ? series : nil
    }

    private func provider(_ provider: SpendProvider, value: SpendTotal) -> some View {
        HStack(spacing: 5) {
            Circle()
                .fill(Self.tileAccent(provider, colorScheme: colorScheme))
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(HistoryPane.name(provider))
                .foregroundStyle(.secondary)
                .help(HistoryPane.name(provider))
            Text(value.unpricedEvents > 0 && value.pricedEvents == 0 ? "—" : money(value.dollars))
                .fontWeight(.medium)
                .monospacedDigit()
        }
        .lineLimit(1)
    }

    static func tileAccent(_ provider: SpendProvider, colorScheme: ColorScheme) -> Color {
        let dark = colorScheme == .dark
        switch provider {
        case .claude: return dark ? Color(red: 0.96, green: 0.68, blue: 0.25) : Color(red: 0.82, green: 0.44, blue: 0.04)
        case .codex: return dark ? Color(red: 0.34, green: 0.84, blue: 0.50) : Color(red: 0.12, green: 0.60, blue: 0.28)
        case .opencode: return dark ? Color(red: 0.42, green: 0.67, blue: 0.98) : Color(red: 0.14, green: 0.44, blue: 0.86)
        case .vibe: return dark ? Color(red: 0.72, green: 0.54, blue: 0.98) : Color(red: 0.49, green: 0.28, blue: 0.82)
        case .copilot: return dark ? Color(red: 0.66, green: 0.70, blue: 0.76) : Color(red: 0.42, green: 0.46, blue: 0.52)
        case .antigravity: return dark ? Color(red: 0.56, green: 0.60, blue: 0.98) : Color(red: 0.32, green: 0.36, blue: 0.82)
        default:
            let palette: [Color] = [.pink, .teal, .brown, .mint, .cyan, .purple, .orange, .indigo]
            return palette[(SpendProvider.allCases.firstIndex(of: provider) ?? 0) % palette.count]
        }
    }

    private var warning: String? {
        model.spend.warning(for: total).map { SpendCopy.diagnostic($0, summary: model.spend, total: total) }
    }

    private func money(_ value: Double) -> String {
        value.formatted(.currency(code: "USD"))
    }
}

/// Scale the gaps as well as the bars so a long tail of imports fits the tile.
struct SpendSplitBar: View {
    @Environment(\.colorScheme) private var colorScheme
    let shares: [(SpendProvider, Double)]

    var body: some View {
        let sum = shares.reduce(0) { $0 + $1.1 }
        if sum > 0 {
            GeometryReader { proxy in
                let spacing = min(3, proxy.size.width / CGFloat(shares.count * 4))
                let width = proxy.size.width - CGFloat(shares.count - 1) * spacing
                HStack(spacing: spacing) {
                    ForEach(shares, id: \.0) { provider, dollars in
                        Capsule().fill(SpendPanel.tileAccent(provider, colorScheme: colorScheme))
                            .frame(width: width * dollars / sum)
                    }
                }
                .background(.primary.opacity(0.08), in: Capsule())
            }
            .frame(height: 5)
            .accessibilityHidden(true)
        }
    }
}

/// Tidegauge-style sparkline: dashed guide, subtle area fill, crisp stroke, glowing end-dot.
struct SpendSparkline: View {
    var values: [Double]
    var tint: Color

    var body: some View {
        Canvas { context, size in
            guard values.count > 1, size.width > 8, size.height > 8 else { return }
            let topPad: CGFloat = 4
            let bottomPad: CGFloat = 4
            let rightPad: CGFloat = 4
            let plotWidth = size.width - rightPad
            let plotHeight = size.height - topPad - bottomPad
            let maxVal = max(values.max() ?? 1, 0.01)

            // Subtle dashed ceiling/mid guide like Tidegauge metric tiles.
            var guide = Path()
            guide.move(to: CGPoint(x: 0, y: topPad))
            guide.addLine(to: CGPoint(x: plotWidth, y: topPad))
            context.stroke(
                guide,
                with: .color(.primary.opacity(0.14)),
                style: StrokeStyle(lineWidth: 0.75, dash: [3, 3])
            )

            let stepX = plotWidth / CGFloat(values.count - 1)
            let points: [CGPoint] = values.enumerated().map { idx, value in
                let x = CGFloat(idx) * stepX
                let normalized = CGFloat(max(0, value) / maxVal)
                let y = topPad + plotHeight * (1 - normalized)
                return CGPoint(x: x, y: y)
            }

            var line = Path()
            line.move(to: points[0])
            for pt in points.dropFirst() {
                line.addLine(to: pt)
            }

            var area = line
            area.addLine(to: CGPoint(x: points.last!.x, y: size.height))
            area.addLine(to: CGPoint(x: points.first!.x, y: size.height))
            area.closeSubpath()

            context.fill(
                area,
                with: .linearGradient(
                    Gradient(colors: [tint.opacity(0.26), tint.opacity(0.02)]),
                    startPoint: CGPoint(x: 0, y: topPad),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            context.stroke(
                line,
                with: .color(tint),
                style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round)
            )

            if let last = points.last {
                let halo = CGRect(x: last.x - 4.5, y: last.y - 4.5, width: 9, height: 9)
                context.fill(Path(ellipseIn: halo), with: .color(tint.opacity(0.28)))
                let dot = CGRect(x: last.x - 2.5, y: last.y - 2.5, width: 5, height: 5)
                context.fill(Path(ellipseIn: dot), with: .color(tint))
            }
        }
        .accessibilityHidden(true)
    }
}

enum SpendCopy {
    private static func text(_ en: String, _ nb: String) -> String { Localized.text(en, nb) }
    static var title: String { text("Estimated Spend", "Estimert forbruk") }
    static var thisMac: String { text("This Mac", "Denne Macen") }
    static var enable: String { text("Read Local AI Tool Usage Logs", "Les lokale brukslogger for AI-verktøy") }
    static var enableShort: String { text("Enable…", "Aktiver…") }
    static var cancel: String { text("Cancel", "Avbryt") }
    static var intro: String { text("See the API-rate value of your local Claude, Codex and other AI tool activity.", "Se API-verdien av lokal aktivitet i Claude, Codex og andre AI-verktøy.") }
    static var privacy: String {
        text("OpenQuota reads local AI tool logs for token counts, model names, times and costs. Prompts are never saved. Usage stays on this Mac unless you enable folder sync.",
             "OpenQuota leser lokale AI-logger for tokenantall, modellnavn, tidspunkt og kostnader. Ledetekster lagres aldri. Bruken forblir på denne Macen med mindre du aktiverer mappesynkronisering.")
    }
    static var scope: String {
        text("Includes default, connected and T3 profiles. A source may cover multiple accounts. Turning this off pauses imports and sync and keeps saved history.",
             "Omfatter standardprofiler, tilkoblede profiler og T3-profiler. En kilde kan dekke flere kontoer. Deaktivering setter import og synkronisering på pause og beholder lagret historikk.")
    }
    static var settingsToggle: String { text("Read local AI tool usage logs", "Les lokale brukslogger for AI-verktøy") }
    static var settingsFooter: String {
        text("Estimates API value on this Mac. Manage optional imports and folder sync in Usage.",
             "Anslår API-verdi på denne Macen. Administrer valgfri import og mappesynkronisering under Bruk.")
    }
    static var period: String { text("Period", "Periode") }
    static func period(_ value: SpendPeriod) -> String {
        switch value {
        case .today: text("Today", "I dag")
        case .yesterday: text("Yesterday", "I går")
        case .sevenDays: text("7 Days", "7 dager")
        case .thirtyDays: text("30 Days", "30 dager")
        }
    }
    static var notBill: String { text("API value · not a bill", "API-verdi · ikke faktura") }
    static var recorded: String { text("Log-reported", "Registrert i logg") }
    static var estimated: String { text("Estimated", "Estimert") }
    static var checked: String { text("Scanned", "Skannet") }
    static var noPricing: String { text("Pricing data unavailable. Reinstall or update OpenQuota.", "Prisdata mangler. Installer OpenQuota på nytt eller oppdater appen.") }
    static var partial: String { text("Some logs could not be read in full.", "Noen logger kunne ikke leses i sin helhet.") }

    @MainActor static func diagnostic(_ warning: SpendReadingWarning, summary: SpendSummary, total: SpendTotal) -> String {
        guard warning == .partial else { return message(for: warning) }
        let names = summary.fileProblems.keys.map { HistoryPane.name($0) }.sorted()
        var parts = [names.isEmpty ? partial : text("Incomplete logs", "Ufullstendige logger") + " · " + names.joined(separator: ", ")]
        if total.unpricedEvents > 0 { parts.append("\(total.unpricedEvents) " + unpriced) }
        return parts.joined(separator: "\n")
    }

    static func catchingUp(_ files: Int) -> String {
        text("Reading older logs, \(files) files left. Totals grow as it goes; each log is read once.",
             "Leser eldre logger, \(files) filer igjen. Tallene øker underveis; hver logg leses bare én gang.")
    }
    static var unpriced: String { text("unpriced requests excluded", "forespørsler uten pris er utelatt") }
    static var scanning: String { text("Scanning local logs…", "Skanner lokale logger…") }
    static var noLogs: String { text("No recent local usage logs found.", "Fant ingen nylige lokale brukslogger.") }
    static var partialBadge: String { text("Partial", "Delvis") }
    static func message(for warning: SpendReadingWarning) -> String {
        switch warning {
        case .pricingUnavailable: return noPricing
        case .catchingUp(let files): return catchingUp(files)
        case .partial: return partial
        case .unpricedEvents(let count): return "\(count) \(unpriced)"
        case .scanning: return scanning
        case .noLogs: return noLogs
        }
    }
}
#endif
