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
    private var hasReading: Bool { model.spend.scannedAt != nil && !model.spend.pricingUnavailable && model.spend.hasLogs }

    /// Dominant provider color for the Tidegauge-style top-left ambient wash.
    private var accentColor: Color {
        if let leader = shownProviders
            .map({ ($0, model.spend.total(provider: $0, period: period).dollars) })
            .filter({ $0.1 > 0 })
            .max(by: { $0.1 < $1.1 })?.0 {
            return Self.tileAccent(leader, colorScheme: colorScheme)
        }
        return colorScheme == .dark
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

    private var spendCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(SpendCopy.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accentColor)
                Spacer(minLength: 4)
                if model.spendScanning { ProgressView().controlSize(.mini) }
                Text(SpendCopy.thisMac)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                if let onOpenHistory {
                    Button(action: onOpenHistory) {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10, weight: .semibold))
                            .modifier(InlineIconHover())
                    }
                    .buttonStyle(.plain)
                    .help(L("Open History", "Åpne historikk"))
                    .accessibilityLabel(L("Open History", "Åpne historikk"))
                }
            }

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(hasReading && (total.pricedEvents > 0 || (total.unpricedEvents == 0 && !model.spend.isPartial)) ? money(total.dollars) : "—")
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
                splitBar
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 116), alignment: .leading)],
                          alignment: .leading, spacing: 4) {
                    ForEach(shownProviders, id: \.self) { provider($0) }
                }
                .font(.system(size: 11.5))
                if total.recordedUSD > 0 {
                    Text("\(SpendCopy.recorded): \(money(total.recordedUSD)) · \(SpendCopy.estimated): \(money(total.estimatedUSD))")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                }
            }

            if let warning {
                NoticeCallout(icon: "info.circle", text: warning, tint: .secondary)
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
                    .foregroundStyle(accentColor)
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
        .card(tint: accentColor)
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

    /// Claude and Codex always; other tools once they have usage in the period.
    private var shownProviders: [SpendProvider] {
        SpendProvider.allCases.filter {
            $0 == .claude || $0 == .codex || model.spend.total(provider: $0, period: period).events > 0
        }
    }

    /// Each tool's share of the total, in the same colors as the legend.
    @ViewBuilder private var splitBar: some View {
        let shares = shownProviders
            .map { ($0, model.spend.total(provider: $0, period: period).dollars) }
            .filter { $0.1 > 0 }
        let sum = shares.reduce(0) { $0 + $1.1 }
        if sum > 0 {
            GeometryReader { proxy in
                let width = proxy.size.width - CGFloat(shares.count - 1) * 3
                ZStack(alignment: .leading) {
                    Capsule().fill(.primary.opacity(0.08))
                    HStack(spacing: 3) {
                        ForEach(shares, id: \.0) { provider, dollars in
                            Capsule().fill(Self.tileAccent(provider, colorScheme: colorScheme))
                                .frame(width: max(width * dollars / sum, 4))
                        }
                    }
                }
            }
            .frame(height: 5)
            .accessibilityHidden(true)
        }
    }

    private func provider(_ provider: SpendProvider) -> some View {
        let value = model.spend.total(provider: provider, period: period)
        return HStack(spacing: 5) {
            Circle()
                .fill(Self.tileAccent(provider, colorScheme: colorScheme))
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(HistoryPane.name(provider))
                .foregroundStyle(.secondary)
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
        }
    }

    private var warning: String? {
        if model.spend.pricingUnavailable { return SpendCopy.noPricing }
        if model.spend.pendingFiles > 0 { return SpendCopy.catchingUp(model.spend.pendingFiles) }
        if model.spend.isPartial { return SpendCopy.partial }
        if total.unpricedEvents > 0 { return "\(total.unpricedEvents) \(SpendCopy.unpriced)" }
        if model.spend.scannedAt == nil { return SpendCopy.scanning }
        if !model.spend.hasLogs { return SpendCopy.noLogs }
        return nil
    }

    private func money(_ value: Double) -> String {
        value.formatted(.currency(code: "USD"))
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
        text("Opt in to read token counts, model names, timestamps and recorded costs from local session data of Claude, Codex, OpenCode, Mistral Vibe, Copilot CLI and Antigravity (experimental). Nothing is uploaded. Prompts are not retained. Turning this off clears the in-memory usage cache.",
             "Aktiver for å lese tokenantall, modellnavn, tidspunkt og registrerte kostnader fra lokale øktdata for Claude, Codex, OpenCode, Mistral Vibe, Copilot CLI og Antigravity (eksperimentell). Ingenting lastes opp. Ledetekster lagres ikke. Deaktivering tømmer bruksmellomlageret.")
    }
    static var scope: String {
        text("Includes default CLI homes and connected configurations, not other devices. Shared histories cannot be attributed to a subscription. Prices are bundled snapshots, updated with the app—not your invoice.",
             "Inkluderer standard CLI-mapper og tilkoblede konfigurasjoner, ikke andre enheter. Delt historikk kan ikke knyttes til et abonnement. Prisene følger appoppdateringer – dette er ikke fakturaen din.")
    }
    static var settingsToggle: String { text("Read local AI tool usage logs", "Les lokale brukslogger for AI-verktøy") }
    static var settingsFooter: String {
        text("Estimates API-rate value from token counts on this Mac. Nothing is uploaded, and it isn't your bill.",
             "Anslår API-verdi fra tokenantall på denne Macen. Ingenting lastes opp, og det er ikke fakturaen din.")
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
    static var partial: String { text("Partial total: some logs could not be read, or a scan limit was reached. Unpriced usage is excluded.", "Delvis sum: noen logger kunne ikke leses, eller en skannegrense ble nådd. Bruk uten pris er utelatt.") }
    static func catchingUp(_ files: Int) -> String {
        text("Reading older logs, \(files) files left. Totals grow as it goes; each log is read once.",
             "Leser eldre logger, \(files) filer igjen. Tallene øker underveis; hver logg leses bare én gang.")
    }
    static var unpriced: String { text("unpriced requests excluded", "forespørsler uten pris er utelatt") }
    static var scanning: String { text("Scanning local logs…", "Skanner lokale logger…") }
    static var noLogs: String { text("No recent local usage logs found.", "Fant ingen nylige lokale brukslogger.") }
}
#endif
