#if os(macOS)
import SwiftUI
import OpenQuotaCore

/// Monochrome provider glyph: an SF Symbol where one fits, else a monogram.
/// Deliberately not provider logos — keeps the UI monochrome and trademark-free.
struct ProviderGlyph: View {
    @Environment(\.colorScheme) private var colorScheme
    var providerID: String
    var name: String
    var size: CGFloat = 22

    static let symbols: [String: String] = [
        "claude": "sparkle", "anthropic": "sparkle",
        "codex": "chevron.left.forwardslash.chevron.right",
        "cursor": "cursorarrow.rays", "openrouter": "arrow.triangle.branch",
        "requesty": "arrow.left.arrow.right", "grok": "bolt", "gemini": "sparkles",
        "devin": "person.crop.square",
        "opencode": "terminal", "opencode-go": "terminal", "opencode-console": "terminal",
        "copilot": "airplane", "antigravity": "arrow.up.circle",
        "mistral": "wind", "mistral-vibe-cli": "wind",
        "deepseek": "water.waves", "elevenlabs": "waveform",
        "perplexity": "magnifyingglass", "warp": "chevron.right.2",
        "openai": "building.2", "openai-admin": "building.2",
        "v0": "square.on.square", "vercel-ai-gateway": "triangle",
    ]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
        ZStack {
            shape.fill(colorScheme == .dark ? Color.white.opacity(0.08) : Color.black.opacity(0.06))
            shape.strokeBorder(colorScheme == .dark ? Color.white.opacity(0.11) : Color.black.opacity(0.08), lineWidth: 0.75)
            if let symbol = Self.symbols[providerID] {
                Image(systemName: symbol)
                    .font(.system(size: size * 0.46, weight: .medium))
            } else {
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: size * 0.48, weight: .semibold, design: .rounded))
            }
        }
        .foregroundStyle(.secondary)
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Label and value on one line; optional trailing detail in tertiary.
struct MetricLine: View {
    var label: String
    var value: String
    var detail: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 8)
            if let detail { Text(detail).foregroundStyle(.tertiary) }
            Text(value)
                .fontWeight(.medium)
                .monospacedDigit()
        }
        .font(.system(size: 11.5))
        .lineLimit(1)
    }
}

/// One quota window: metric line + capsule meter.
struct WindowRow: View {
    var window: UsageWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            MetricLine(label: Localized.windowLabel(window.label), value: Format.value(window), detail: Format.reset(window).map { $0 == Format.resetting ? L("Resetting now", "Nullstilles nå") : $0 })
            if let fraction = window.fractionUsed { Meter(fractionUsed: fraction) }
        }
    }
}

/// One usage window: label and reset time, then a bar with what's left.
struct QuotaRow: View {
    @Environment(\.colorScheme) private var colorScheme
    var window: UsageWindow

    private var resetText: String? {
        guard let reset = Format.reset(window) else { return nil }
        if reset == Format.resetting { return L("Resetting now", "Nullstilles nå") }
        let text = L("Resets in \(reset)", "Nullstilles om \(reset)")
        return Format.resetDay(window).map { "\(text) · \($0)" } ?? text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(Localized.windowLabel(window.label)).font(.system(size: 12.5, weight: .medium))
                        .fixedSize()
                    Spacer(minLength: 8)
                    if let resetText {
                        Text(resetText).font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize()
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(Localized.windowLabel(window.label)).font(.system(size: 12.5, weight: .medium))
                    if let resetText {
                        Text(resetText).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            if let fraction = window.fractionUsed {
                HStack(spacing: 8) {
                    Meter(fractionUsed: fraction)
                    Text(L("\(Format.value(window)) left", "\(Format.value(window)) igjen"))
                        .font(.system(size: 11.5, weight: .semibold))
                        .monospacedDigit()
                        .foregroundStyle(Tokens.healthColor(fractionUsed: fraction, colorScheme: colorScheme))
                        .frame(width: 74, alignment: .trailing)
                        .lineLimit(1)
                }
            } else {
                Text(Format.value(window))
                    .font(.system(size: 11.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

enum PopoverPreferences {
    static let compactModeKey = "popoverCompactMode"
    static let showPacingKey = "showQuotaPacing"
}

/// One meter window's burn-rate pace and the short status, help and
/// accessibility text derived from it.
struct QuotaWindowStatus {
    var window: UsageWindow
    var pace: QuotaPace?

    init(window: UsageWindow, showPacing: Bool) {
        self.window = window
        self.pace = showPacing ? QuotaPace.evaluate(window: window) : nil
    }

    var fractionUsed: Double { window.fractionUsed ?? 0 }

    func health(_ colorScheme: ColorScheme) -> Color {
        Tokens.healthColor(fractionUsed: fractionUsed, pace: pace, colorScheme: colorScheme)
    }

    private var resetShort: String? {
        guard let reset = Format.reset(window) else { return nil }
        if reset == Format.resetting { return L("now", "nå") }
        return Format.resetDay(window).map { "\(reset) · \($0)" } ?? reset
    }

    var resetHelp: String? {
        guard let reset = Format.reset(window) else { return nil }
        return reset == Format.resetting ? L("Resetting now", "Nullstilles nå") : L("Resets in \(reset)", "Nullstilles om \(reset)")
    }

    var statusText: (text: String, emphasized: Bool)? {
        if case .runsOutBeforeReset(let eta) = pace {
            let short = Format.countdown(seconds: eta)
            return (L("empty in \(short)", "tom om \(short)"), true)
        }
        if let resetShort {
            return (resetShort, fractionUsed >= Tokens.warnThreshold)
        }
        return nil
    }

    var help: String {
        var parts = [Localized.windowLabel(window.label)]
        if let resetHelp { parts.append(resetHelp) }
        switch pace {
        case .runsOutBeforeReset(let eta):
            let short = Format.countdown(seconds: eta)
            parts.append(L("At current pace, empty in \(short)", "Med dagens tempo, tom om \(short)"))
        case .onTrack:
            parts.append(L("On track for this window", "I rute for denne perioden"))
        case .depleted:
            parts.append(L("Depleted", "Oppbrukt"))
        case nil:
            break
        }
        return parts.joined(separator: " · ")
    }

    var accessibilityLabel: String {
        [Localized.windowLabel(window.label),
         L("\(Format.value(window)) left", "\(Format.value(window)) igjen"),
         statusText?.text,
         resetHelp].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Leading account column for a provider with several accounts. Every row of
/// an account carries the name (for alignment and VoiceOver); only the first
/// shows it.
struct AccountColumn {
    static let font = Font.system(size: 12.5, weight: .medium)
    /// Fits "Desktop"; a row with "empty in 1d 11h" at popover width has about 86pt.
    static let maxWidth: CGFloat = 80

    var name: String
    var showsName: Bool
    /// Shared width of the column across the card; nil until measured.
    var width: CGFloat?
    /// Plan and email, shown in help text instead of their own line.
    var detail: String?
}

/// The account name cell of a multi-account row. It takes the shared column
/// width, and only a row too full for it (long name, long pace text) truncates
/// the name; the window label and status never give way.
struct AccountNameCell: View {
    var column: AccountColumn

    var body: some View {
        Text(column.name)
            .font(AccountColumn.font)
            .lineLimit(1)
            .truncationMode(column.name.contains("@") ? .middle : .tail)
            .opacity(column.showsName ? 1 : 0)
            .frame(minWidth: 0, maxWidth: column.width.map { min($0, AccountColumn.maxWidth) },
                   alignment: .leading)
            // Ahead of the row's Spacer, so the name keeps its width when it fits.
            .layoutPriority(1)
    }
}

/// One line per window with a meter: semantic health ring, label, reset or burn-rate pace, percent left.
/// With an account column, the account name leads and the window label turns secondary.
/// Windows without a meter keep QuotaRow.
struct CompactQuotaRow: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(PopoverPreferences.showPacingKey) private var showPacing = true
    var window: UsageWindow
    var account: AccountColumn? = nil
    var isStale = false

    static func fits(_ window: UsageWindow) -> Bool {
        window.fractionUsed != nil
    }

    var body: some View {
        let status = QuotaWindowStatus(window: window, showPacing: showPacing && !isStale)
        let health = status.health(colorScheme)
        HStack(spacing: 9) {
            Ring(fractionUsed: status.fractionUsed, pace: status.pace, lineWidth: 2.5)
                .frame(width: 15, height: 15)
            if let account {
                AccountNameCell(column: account)
                Text(Localized.windowLabel(window.label))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
            } else {
                Text(Localized.windowLabel(window.label))
                    .font(.system(size: 12.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            // A multi-account row is tighter; the stack spacing still separates.
            Spacer(minLength: account == nil ? 8 : 0)
            if let statusText = status.statusText {
                Text(statusText.text)
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(statusText.emphasized ? AnyShapeStyle(health.opacity(0.95)) : AnyShapeStyle(.secondary))
                    .lineLimit(1)
                    .fixedSize()
            }
            Text(Format.value(window))
                .font(.system(size: 12.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(health)
                .frame(width: Tokens.quotaValueWidth, alignment: .trailing)
        }
        .padding(.vertical, 1)
        .contentShape(Rectangle())
        .help([account?.detail, status.help].compactMap { $0 }.joined(separator: "\n"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel([account?.name, status.accessibilityLabel].compactMap { $0 }.joined(separator: ", "))
    }
}

/// Capsule meter showing what's left in Tidegauge's semantic health palette.
struct Meter: View {
    @Environment(\.colorScheme) private var colorScheme
    var fractionUsed: Double
    var height: CGFloat = Tokens.meterHeight

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.1))
                Capsule().fill(Tokens.healthColor(fractionUsed: fractionUsed, colorScheme: colorScheme))
                    .frame(width: max(proxy.size.width * (1 - fractionUsed), fractionUsed < 1 ? height : 0))
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityValue(L("\(Int(((1 - fractionUsed) * 100).rounded())) percent left",
                              "\(Int(((1 - fractionUsed) * 100).rounded())) prosent igjen"))
    }
}

/// Crisp ring showing what's left in Tidegauge's semantic health palette.
struct Ring: View {
    @Environment(\.colorScheme) private var colorScheme
    var fractionUsed: Double
    var pace: QuotaPace? = nil
    var lineWidth: CGFloat = 2.5

    var body: some View {
        ZStack {
            Circle().stroke(.primary.opacity(colorScheme == .dark ? 0.12 : 0.11), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: max(1 - fractionUsed, 0.001))
                .stroke(Tokens.healthColor(fractionUsed: fractionUsed, pace: pace, colorScheme: colorScheme),
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.snappy(duration: 0.28), value: fractionUsed)
        }
        .accessibilityHidden(true)
    }
}

enum Tokens {
    static let popoverWidth: CGFloat = 360
    static let popoverMaxContentHeight: CGFloat = 620
    static let inset: CGFloat = 14
    static let moduleSpacing: CGFloat = 10
    static let moduleRadius: CGFloat = 14
    static let modulePadding: CGFloat = 12
    static let meterHeight: CGFloat = 6
    static let quotaValueWidth: CGFloat = 44
    static let moderateThreshold = 0.5
    static let warnThreshold = 0.8
    static let criticalThreshold = 0.9

    /// Tidegauge-aligned semantic health color for remaining quota.
    /// Emerald green when plenty remains and on pace; warm amber below 50% or burning ahead of pace;
    /// orange at 80% used; red at 90% used.
    static func healthColor(fractionUsed: Double, pace: QuotaPace? = nil, colorScheme: ColorScheme) -> Color {
        if fractionUsed >= criticalThreshold {
            return colorScheme == .dark
                ? Color(red: 0.98, green: 0.37, blue: 0.35)
                : Color(red: 0.80, green: 0.16, blue: 0.16)
        }
        if fractionUsed >= warnThreshold {
            return colorScheme == .dark
                ? Color(red: 0.98, green: 0.58, blue: 0.22)
                : Color(red: 0.82, green: 0.38, blue: 0.04)
        }
        if fractionUsed >= moderateThreshold || isAheadOfPace(pace) {
            return colorScheme == .dark
                ? Color(red: 0.95, green: 0.74, blue: 0.28)
                : Color(red: 0.74, green: 0.49, blue: 0.03)
        }
        return colorScheme == .dark
            ? Color(red: 0.34, green: 0.84, blue: 0.48)
            : Color(red: 0.11, green: 0.60, blue: 0.26)
    }

    private static func isAheadOfPace(_ pace: QuotaPace?) -> Bool {
        if case .runsOutBeforeReset = pace { return true }
        return false
    }

    static func tint(fractionUsed: Double) -> Color {
        if fractionUsed >= criticalThreshold { return .red }
        if fractionUsed >= warnThreshold { return .orange }
        if fractionUsed >= moderateThreshold { return .yellow }
        return .green
    }
}

private struct CardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    var tint: Color?
    var horizontalPadding: CGFloat
    var verticalPadding: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: Tokens.moduleRadius, style: .continuous)
        let isDark = colorScheme == .dark
        content
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    shape.fill(isDark ? Color.white.opacity(0.055) : Color.black.opacity(0.038))
                    if let tint {
                        RadialGradient(
                            colors: [tint.opacity(isDark ? 0.16 : 0.10), tint.opacity(0)],
                            center: .topLeading,
                            startRadius: 4,
                            endRadius: 210
                        )
                        .clipShape(shape)
                    }
                }
            }
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: isDark
                            ? [Color.white.opacity(0.13), Color.white.opacity(0.055)]
                            : [Color.black.opacity(0.09), Color.black.opacity(0.045)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
            }
    }
}

extension View {
    /// Tidegauge-style flat elevated card: continuous squircle, quiet fill,
    /// subtle top-sheen hairline border, and optional top-left ambient tint.
    func card(tint: Color? = nil, padding: CGFloat = Tokens.modulePadding) -> some View {
        modifier(CardModifier(tint: tint, horizontalPadding: padding, verticalPadding: padding))
    }

    func card(tint: Color? = nil, horizontal: CGFloat, vertical: CGFloat) -> some View {
        modifier(CardModifier(tint: tint, horizontalPadding: horizontal, verticalPadding: vertical))
    }
}

/// Subtle inset hairline separator inside a card.
struct CardDivider: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Rectangle()
            .fill(colorScheme == .dark ? Color.white.opacity(0.075) : Color.black.opacity(0.07))
            .frame(height: 1)
    }
}

/// Subtle tinted notice strip for warnings or errors inside a card.
struct NoticeCallout: View {
    @Environment(\.colorScheme) private var colorScheme
    var icon: String
    var text: String
    var tint: Color = .secondary
    var selectable = false

    var body: some View {
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: icon)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(tint)
                .padding(.top, 1.5)
            Group {
                if selectable {
                    Text(text).textSelection(.enabled)
                } else {
                    Text(text)
                }
            }
            .font(.system(size: 10.5))
            .foregroundStyle(tint == .secondary ? AnyShapeStyle(.secondary) : AnyShapeStyle(tint))
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            (tint == .secondary
                ? (isDark ? Color.white.opacity(0.04) : Color.black.opacity(0.035))
                : tint.opacity(isDark ? 0.11 : 0.08)),
            in: shape
        )
        .overlay {
            shape.strokeBorder(
                tint == .secondary
                    ? (isDark ? Color.white.opacity(0.07) : Color.black.opacity(0.06))
                    : tint.opacity(isDark ? 0.22 : 0.18),
                lineWidth: 0.75
            )
        }
    }
}

/// Tidegauge-style capsule button (used for footer primary action & top pill controls).
struct TidegaugePillButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    var active = false
    var compact = false
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let isDark = colorScheme == .dark
        let fillOpacity: Double = {
            if active { return isDark ? 0.15 : 0.11 }
            if configuration.isPressed { return isDark ? 0.13 : 0.10 }
            if hovered { return isDark ? 0.10 : 0.075 }
            return isDark ? 0.055 : 0.04
        }()
        let borderOpacity: Double = {
            if active { return isDark ? 0.22 : 0.18 }
            if hovered { return isDark ? 0.17 : 0.13 }
            return isDark ? 0.10 : 0.08
        }()
        let height: CGFloat = compact ? 26 : 30
        let shape = RoundedRectangle(cornerRadius: height / 2, style: .continuous)
        configuration.label
            .font(.system(size: compact ? 11.5 : 12, weight: active ? .semibold : .medium))
            .foregroundStyle(active ? AnyShapeStyle(.primary) : AnyShapeStyle(hovered ? .primary : .secondary))
            .padding(.horizontal, compact ? 10 : 12)
            .frame(height: height)
            .background(
                shape.fill((isDark ? Color.white : Color.black).opacity(fillOpacity))
            )
            .overlay {
                shape.strokeBorder((isDark ? Color.white : Color.black).opacity(borderOpacity), lineWidth: 1)
            }
            .contentShape(shape)
            .opacity(isEnabled ? (configuration.isPressed ? 0.82 : 1) : 0.42)
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: hovered)
            .animation(.easeOut(duration: 0.12), value: active)
    }
}

/// Tidegauge-style circular icon button (used in the popover footer).
struct TidegaugeCircleButtonStyle: ButtonStyle {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    var size: CGFloat = 30
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let isDark = colorScheme == .dark
        let fillOpacity: Double = configuration.isPressed
            ? (isDark ? 0.14 : 0.11)
            : hovered ? (isDark ? 0.11 : 0.08) : (isDark ? 0.055 : 0.04)
        let borderOpacity: Double = hovered ? (isDark ? 0.18 : 0.14) : (isDark ? 0.10 : 0.08)
        configuration.label
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(hovered ? .primary : .secondary)
            .frame(width: size, height: size)
            .background(
                Circle().fill((isDark ? Color.white : Color.black).opacity(fillOpacity))
            )
            .overlay {
                Circle().strokeBorder((isDark ? Color.white : Color.black).opacity(borderOpacity), lineWidth: 1)
            }
            .contentShape(Circle())
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.38)
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: hovered)
    }
}

/// Quiet 22x22 hoverable icon frame for inline card header actions.
struct InlineIconHover: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false

    func body(content: Content) -> some View {
        content
            .frame(width: 22, height: 22)
            .foregroundStyle(hovered ? .primary : .tertiary)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill((colorScheme == .dark ? Color.white : Color.black).opacity(hovered ? 0.09 : 0))
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .onHover { hovered = $0 }
            .animation(.easeOut(duration: 0.12), value: hovered)
    }
}

/// Small caps heading above a group of cards, matching Tidegauge's section titles.
struct SectionHeader: View {
    var title: String

    var body: some View {
        Text(title.uppercased(with: Localized.appLocale))
            .font(.system(size: 10.5, weight: .semibold))
            .kerning(0.75)
            .foregroundStyle(.secondary.opacity(0.82))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
            .padding(.top, 4)
            .padding(.bottom, 1)
            .accessibilityAddTraits(.isHeader)
    }
}

enum Format {
    /// Capitalize all-lowercase plan names ("plus" → "Plus") without mangling
    /// already-cased titles ("Google AI Ultra" stays "Google AI Ultra").
    static func planName(_ plan: String) -> String {
        plan == plan.lowercased() ? plan.capitalized : plan
    }

    static func amount(_ value: Double, unit: String?) -> String {
        switch unit {
        case "$", "USD", "usd":
            return value.formatted(.currency(code: "USD").precision(.fractionLength(value >= 100 ? 0 : 2)))
        case "€", "EUR", "eur":
            return value.formatted(.currency(code: "EUR").precision(.fractionLength(value >= 100 ? 0 : 2)))
        case nil, "":
            return compact(value)
        default:
            return "\(compact(value)) \(unit!)"
        }
    }

    static func compact(_ value: Double) -> String {
        value.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)))
    }

    static func value(_ window: UsageWindow) -> String {
        if let remaining = window.percentRemaining,
           window.unit == "%" || window.limit != nil {
            return "\(Int(remaining.rounded()))%"
        }
        if let remaining = window.remaining {
            if let limit = window.limit {
                return L("\(amount(remaining, unit: window.unit)) of \(amount(limit, unit: window.unit))",
                         "\(amount(remaining, unit: window.unit)) av \(amount(limit, unit: window.unit))")
            }
            return L("\(amount(remaining, unit: window.unit)) left", "\(amount(remaining, unit: window.unit)) igjen")
        }
        if let used = window.used { return L("\(amount(used, unit: window.unit)) used", "\(amount(used, unit: window.unit)) brukt") }
        return "—"
    }

    static let resetting = "resetting"

    static func reset(_ window: UsageWindow) -> String? {
        guard let resetsAt = window.resetsAt else { return nil }
        guard resetsAt > Date() else { return resetting }
        return countdown(to: resetsAt)
    }

    /// The weekday of a reset two or more days away, as extra context next to
    /// the countdown ("4d 3h · Sun").
    static func resetDay(_ window: UsageWindow, now: Date = Date()) -> String? {
        guard let resetsAt = window.resetsAt, resetsAt.timeIntervalSince(now) >= 2 * 86_400 else { return nil }
        return resetsAt.formatted(.dateTime.weekday(.abbreviated).locale(Localized.appLocale))
    }

    /// Time left until a reset: "4d 3h", "5h 12m" or "8m".
    static func countdown(to date: Date, now: Date = Date()) -> String {
        countdown(seconds: date.timeIntervalSince(now))
    }

    /// Formats a positive duration in seconds as "4d 3h", "5h 12m" or "8m".
    static func countdown(seconds rawSeconds: TimeInterval) -> String {
        let seconds = max(Int(rawSeconds), 0)
        let days = seconds / 86_400, hours = (seconds % 86_400) / 3_600, minutes = (seconds % 3_600) / 60
        let h = L("h", "t")
        if days >= 1 { return "\(days)d \(hours)\(h)" }
        if hours >= 1 { return "\(hours)\(h) \(minutes)m" }
        return "\(max(minutes, 1))m"
    }
}
#endif
