#if os(macOS)
import AppKit
import SwiftUI
import OpenQuotaCore

/// Renders compact multi-provider menu bar graphics as crisp drawing-handler
/// `NSImage`s (automatically matching Retina scale and menu bar appearance).
@MainActor
enum MenuBarGraphicRenderer {
    struct Entry {
        var summary: MenuBarItem
        var displayName: String
        var shortCode: String
        var disambiguator: String?
    }

    private static let barHeight: CGFloat = 22

    static func render(
        style: MenuBarDisplayStyle,
        entries: [Entry],
        spendText: String? = nil,
        fallbackSymbol: String,
        colorScheme: ColorScheme
    ) -> NSImage {
        let fallbackDark = colorScheme == .dark
        switch style {
        case .providerIconAndPercentage:
            return renderInlineIconAndPercent(entries: entries, spendText: spendText, fallbackSymbol: fallbackSymbol, fallbackDark: fallbackDark)
        case .stackedIconAndPercentage:
            return renderStacked(entries: entries, usesIcons: true, spendText: spendText, fallbackSymbol: fallbackSymbol, fallbackDark: fallbackDark)
        case .stackedCodeAndPercentage:
            return renderStacked(entries: entries, usesIcons: false, spendText: spendText, fallbackSymbol: fallbackSymbol, fallbackDark: fallbackDark)
        case .ringIcons:
            return renderRingIcons(entries: entries, spendText: spendText, fallbackSymbol: fallbackSymbol, fallbackDark: fallbackDark)
        default:
            return NSImage(size: NSSize(width: 18, height: barHeight))
        }
    }

    // MARK: - Option A: Icon + % (single row)

    private static func renderInlineIconAndPercent(
        entries: [Entry],
        spendText: String?,
        fallbackSymbol: String,
        fallbackDark: Bool
    ) -> NSImage {
        let iconSize: CGFloat = 13
        let innerGap: CGFloat = 3
        let itemGap: CGFloat = 9
        let padX: CGFloat = 2
        let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        let tagFont = NSFont.systemFont(ofSize: 9.5, weight: .semibold)
        let spendFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        let dividerBlock: CGFloat = 11 // 5pt gap + 1pt line + 5pt gap
        let spendWidth = spendText.map { ceil(measure($0, font: spendFont).width) } ?? 0
        let spendExtra: CGFloat = spendText == nil ? 0 : dividerBlock + spendWidth

        guard !entries.isEmpty else {
            let dashW = measure("—", font: pctFont).width
            let baseW = iconSize + innerGap + dashW
            let size = NSSize(width: ceil(padX * 2 + baseW + spendExtra), height: barHeight)
            return makeImage(size: size, fallbackDark: fallbackDark) { isDark in
                let ink = primaryInk(isDark: isDark, alpha: 0.65)
                drawSymbol(fallbackSymbol, fallbackText: nil, pointSize: 12, weight: .medium, color: ink,
                           in: NSRect(x: padX, y: (barHeight - iconSize) / 2, width: iconSize, height: iconSize))
                drawCenteredVertically("—", font: pctFont, color: ink, x: padX + iconSize + innerGap)
                if let spendText {
                    drawDividerAndSpend(spendText, font: spendFont, isDark: isDark, startX: padX + baseW)
                }
            }
        }

        struct Measured {
            var entry: Entry
            var tagText: String?
            var tagWidth: CGFloat
            var pctText: String
            var pctWidth: CGFloat
            var width: CGFloat
        }

        let measured: [Measured] = entries.map { entry in
            let pct = entry.summary.compactPercentage
            let pctW = ceil(measure(pct, font: pctFont).width)
            let tag = entry.disambiguator
            let tagW = tag.map { ceil(measure($0, font: tagFont).width) + 2 } ?? 0
            let w = iconSize + innerGap + tagW + pctW
            return Measured(entry: entry, tagText: tag, tagWidth: tagW, pctText: pct, pctWidth: pctW, width: w)
        }

        let entriesWidth = measured.reduce(0) { $0 + $1.width } + itemGap * CGFloat(max(measured.count - 1, 0))
        let totalWidth = ceil(padX * 2 + entriesWidth + spendExtra)

        return makeImage(size: NSSize(width: totalWidth, height: barHeight), fallbackDark: fallbackDark) { isDark in
            var x = padX
            for (idx, item) in measured.enumerated() {
                if idx > 0 { x += itemGap }
                let summary = item.entry.summary
                let staleAlpha: CGFloat = summary.isStale ? 0.58 : 1.0
                let iconColor = primaryInk(isDark: isDark, alpha: staleAlpha * 0.94)
                drawProviderGlyph(
                    providerID: summary.providerID,
                    displayName: item.entry.displayName,
                    forRing: false,
                    pointSize: 11.5,
                    weight: .semibold,
                    color: iconColor,
                    in: NSRect(x: x, y: (barHeight - iconSize) / 2, width: iconSize, height: iconSize)
                )
                var textX = x + iconSize + innerGap
                if let tag = item.tagText {
                    let tagColor = primaryInk(isDark: isDark, alpha: staleAlpha * 0.62)
                    drawCenteredVertically(tag, font: tagFont, color: tagColor, x: textX)
                    textX += item.tagWidth
                }
                let pctColor = percentageColor(for: summary.percentRemaining, isStale: summary.isStale, isDark: isDark)
                drawCenteredVertically(item.pctText, font: pctFont, color: pctColor, x: textX)
                x += item.width
            }
            if let spendText {
                drawDividerAndSpend(spendText, font: spendFont, isDark: isDark, startX: x)
            }
        }
    }

    // MARK: - Options B & C: Stacked 2-row micro (Icon or Short Code over %)

    private static func renderStacked(
        entries: [Entry],
        usesIcons: Bool,
        spendText: String?,
        fallbackSymbol: String,
        fallbackDark: Bool
    ) -> NSImage {
        let codeFont = NSFont.systemFont(ofSize: 7.5, weight: .bold)
        let pctFont = NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold)
        let colGap: CGFloat = 7
        let padX: CGFloat = 2
        let minColWidth: CGFloat = usesIcons ? 24 : 25
        let dividerBlock: CGFloat = 11
        let spendColWidth: CGFloat = spendText.map {
            max(minColWidth, max(ceil(measure($0, font: pctFont).width), ceil(measure("USD", font: codeFont, kerning: 0.35).width)))
        } ?? 0
        let spendExtra: CGFloat = spendText == nil ? 0 : dividerBlock + spendColWidth

        guard !entries.isEmpty else {
            let size = NSSize(width: ceil(minColWidth + padX * 2 + spendExtra), height: barHeight)
            return makeImage(size: size, fallbackDark: fallbackDark) { isDark in
                let topColor = primaryInk(isDark: isDark, alpha: 0.65)
                let botColor = primaryInk(isDark: isDark, alpha: 0.65)
                let colRect = NSRect(x: padX, y: 0, width: minColWidth, height: barHeight)
                if usesIcons {
                    drawSymbol(fallbackSymbol, fallbackText: nil, pointSize: 9.5, weight: .semibold, color: topColor,
                               in: NSRect(x: colRect.midX - 5.5, y: 11.5, width: 11, height: 9.5))
                } else {
                    drawCentered("OQ", font: codeFont, color: topColor, kerning: 0.35, in: NSRect(x: colRect.minX, y: 12, width: colRect.width, height: 9))
                }
                drawCentered("—", font: pctFont, color: botColor, in: NSRect(x: colRect.minX, y: 1, width: colRect.width, height: 10.5))
                if let spendText {
                    drawStackedSpend(spendText, codeFont: codeFont, valueFont: pctFont, isDark: isDark, startX: padX + minColWidth, width: spendColWidth)
                }
            }
        }

        struct Column {
            var entry: Entry
            var pctText: String
            var width: CGFloat
        }

        let columns: [Column] = entries.map { entry in
            let pct = entry.summary.compactPercentage
            let pctW = ceil(measure(pct, font: pctFont).width)
            let topW: CGFloat = usesIcons ? 14 : ceil(measure(entry.shortCode, font: codeFont, kerning: 0.35).width)
            let w = max(minColWidth, max(pctW, topW))
            return Column(entry: entry, pctText: pct, width: w)
        }

        let colsWidth = columns.reduce(0) { $0 + $1.width } + colGap * CGFloat(max(columns.count - 1, 0))
        let totalWidth = ceil(padX * 2 + colsWidth + spendExtra)

        return makeImage(size: NSSize(width: totalWidth, height: barHeight), fallbackDark: fallbackDark) { isDark in
            var x = padX
            for (idx, col) in columns.enumerated() {
                if idx > 0 { x += colGap }
                let summary = col.entry.summary
                let staleAlpha: CGFloat = summary.isStale ? 0.58 : 1.0
                if usesIcons {
                    let iconColor = primaryInk(isDark: isDark, alpha: staleAlpha * 0.84)
                    drawProviderGlyph(
                        providerID: summary.providerID,
                        displayName: col.entry.displayName,
                        forRing: false,
                        pointSize: 9.2,
                        weight: .semibold,
                        color: iconColor,
                        in: NSRect(x: x + (col.width - 11) / 2, y: 11.5, width: 11, height: 9.5)
                    )
                } else {
                    let codeColor = primaryInk(isDark: isDark, alpha: staleAlpha * 0.68)
                    drawCentered(
                        col.entry.shortCode,
                        font: codeFont,
                        color: codeColor,
                        kerning: 0.35,
                        in: NSRect(x: x, y: 12, width: col.width, height: 9)
                    )
                }

                let pctColor = percentageColor(for: summary.percentRemaining, isStale: summary.isStale, isDark: isDark)
                drawCentered(
                    col.pctText,
                    font: pctFont,
                    color: pctColor,
                    in: NSRect(x: x, y: 1, width: col.width, height: 10.5)
                )
                x += col.width
            }
            if let spendText {
                drawStackedSpend(spendText, codeFont: codeFont, valueFont: pctFont, isDark: isDark, startX: x, width: spendColWidth)
            }
        }
    }

    // MARK: - Option D: Mini Quota Rings around Icons

    private static func renderRingIcons(
        entries: [Entry],
        spendText: String?,
        fallbackSymbol: String,
        fallbackDark: Bool
    ) -> NSImage {
        let ringDiameter: CGFloat = 18
        let gap: CGFloat = 5
        let padX: CGFloat = 2
        let spendFont = NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium)
        let dividerBlock: CGFloat = 11
        let spendWidth = spendText.map { ceil(measure($0, font: spendFont).width) } ?? 0
        let spendExtra: CGFloat = spendText == nil ? 0 : dividerBlock + spendWidth
        let count = max(entries.count, 1)
        let markerFont = NSFont.systemFont(ofSize: 11, weight: .bold)
        let markerWidth = ceil(measure("*", font: markerFont).width)
        let markersWidth = CGFloat(entries.filter { $0.summary.hasMixedFreshness }.count) * markerWidth
        let ringsWidth = CGFloat(count) * ringDiameter + CGFloat(count - 1) * gap + markersWidth
        let totalWidth = ceil(padX * 2 + ringsWidth + spendExtra)

        return makeImage(size: NSSize(width: totalWidth, height: barHeight), fallbackDark: fallbackDark) { isDark in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }

            if entries.isEmpty {
                let rect = NSRect(x: padX, y: (barHeight - ringDiameter) / 2, width: ringDiameter, height: ringDiameter)
                drawRingTrack(ctx: ctx, rect: rect, lineWidth: 2, color: primaryInk(isDark: isDark, alpha: 0.22))
                drawSymbol(fallbackSymbol, fallbackText: nil, pointSize: 8.5, weight: .semibold,
                           color: primaryInk(isDark: isDark, alpha: 0.65), in: rect.insetBy(dx: 4, dy: 4))
                if let spendText {
                    drawDividerAndSpend(spendText, font: spendFont, isDark: isDark, startX: padX + ringDiameter)
                }
                return
            }

            var x = padX
            for (idx, entry) in entries.enumerated() {
                if idx > 0 { x += gap }
                let rect = NSRect(x: x, y: (barHeight - ringDiameter) / 2, width: ringDiameter, height: ringDiameter)
                let summary = entry.summary
                let staleAlpha: CGFloat = summary.isStale ? 0.5 : 1.0
                let lineWidth: CGFloat = 2.0

                drawRingTrack(ctx: ctx, rect: rect, lineWidth: lineWidth, color: primaryInk(isDark: isDark, alpha: isDark ? 0.18 : 0.16))

                if let pct = summary.percentRemaining {
                    let remaining = min(max(pct / 100.0, 0.001), 1.0)
                    let fractionUsed = 1.0 - remaining
                    let arcColor = ringHealthColor(fractionUsed: fractionUsed, isDark: isDark).withAlphaComponent(staleAlpha)
                    let center = CGPoint(x: rect.midX, y: rect.midY)
                    let radius = (ringDiameter - lineWidth) / 2
                    let startAngle = CGFloat.pi / 2
                    let endAngle = startAngle - 2 * CGFloat.pi * CGFloat(remaining)

                    ctx.saveGState()
                    ctx.setStrokeColor(arcColor.cgColor)
                    ctx.setLineWidth(lineWidth)
                    ctx.setLineCap(.round)
                    ctx.addArc(center: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
                    ctx.strokePath()
                    ctx.restoreGState()
                }

                let glyphColor = primaryInk(isDark: isDark, alpha: staleAlpha * (summary.percentRemaining == nil ? 0.55 : 0.94))
                drawProviderGlyph(
                    providerID: summary.providerID,
                    displayName: entry.displayName,
                    forRing: true,
                    pointSize: 8.2,
                    weight: .semibold,
                    color: glyphColor,
                    in: rect.insetBy(dx: 4.2, dy: 4.2)
                )

                x += ringDiameter
                if summary.hasMixedFreshness {
                    drawCenteredVertically("*", font: markerFont, color: primaryInk(isDark: isDark), x: x)
                    x += markerWidth
                }
            }
            if let spendText {
                drawDividerAndSpend(spendText, font: spendFont, isDark: isDark, startX: x)
            }
        }
    }

    private static func drawDivider(isDark: Bool, x: CGFloat) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.setFillColor(primaryInk(isDark: isDark, alpha: 0.22).cgColor)
        ctx.fill(CGRect(x: x, y: 5, width: 1, height: barHeight - 10))
        ctx.restoreGState()
    }

    private static func drawDividerAndSpend(_ text: String, font: NSFont, isDark: Bool, startX: CGFloat) {
        drawDivider(isDark: isDark, x: startX + 5)
        drawCenteredVertically(text, font: font, color: primaryInk(isDark: isDark, alpha: 0.85), x: startX + 11)
    }

    private static func drawStackedSpend(_ text: String, codeFont: NSFont, valueFont: NSFont, isDark: Bool, startX: CGFloat, width: CGFloat) {
        drawDivider(isDark: isDark, x: startX + 5)
        let colX = startX + 11
        drawCentered("USD", font: codeFont, color: primaryInk(isDark: isDark, alpha: 0.58), kerning: 0.35,
                     in: NSRect(x: colX, y: 12, width: width, height: 9))
        drawCentered(text, font: valueFont, color: primaryInk(isDark: isDark, alpha: 0.90),
                     in: NSRect(x: colX, y: 1, width: width, height: 10.5))
    }

    // MARK: - Drawing Primitives

    private static func makeImage(size: NSSize, fallbackDark: Bool, draw: @escaping (Bool) -> Void) -> NSImage {
        let image = NSImage(size: size, flipped: false) { _ in
            let isDark: Bool
            if let match = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) {
                isDark = match == .darkAqua
            } else {
                isDark = fallbackDark
            }
            draw(isDark)
            return true
        }
        image.isTemplate = false
        return image
    }

    private static func drawRingTrack(ctx: CGContext, rect: NSRect, lineWidth: CGFloat, color: NSColor) {
        ctx.saveGState()
        ctx.setStrokeColor(color.cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.strokeEllipse(in: rect.insetBy(dx: lineWidth / 2, dy: lineWidth / 2))
        ctx.restoreGState()
    }

    private static func drawProviderGlyph(
        providerID: String,
        displayName: String,
        forRing: Bool,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        color: NSColor,
        in rect: NSRect
    ) {
        let symbolName: String?
        if forRing && providerID == "antigravity" {
            // Avoid a circle symbol nested inside a circular progress ring.
            symbolName = "arrow.up"
        } else {
            symbolName = ProviderGlyph.symbols[providerID]
        }
        let fallback = String(displayName.prefix(1)).uppercased()
        drawSymbol(symbolName, fallbackText: fallback, pointSize: pointSize, weight: weight, color: color, in: rect)
    }

    private static func drawSymbol(
        _ symbolName: String?,
        fallbackText: String?,
        pointSize: CGFloat,
        weight: NSFont.Weight,
        color: NSColor,
        in rect: NSRect
    ) {
        if let symbolName,
           let base = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil) {
            let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
                .applying(NSImage.SymbolConfiguration(paletteColors: [color]))
            let img = base.withSymbolConfiguration(config) ?? base
            let imgSize = img.size
            if imgSize.width > 0 && imgSize.height > 0 {
                let scale = min(rect.width / imgSize.width, rect.height / imgSize.height, 1.0)
                let drawSize = NSSize(width: imgSize.width * scale, height: imgSize.height * scale)
                let drawRect = NSRect(
                    x: rect.midX - drawSize.width / 2,
                    y: rect.midY - drawSize.height / 2,
                    width: drawSize.width,
                    height: drawSize.height
                )
                img.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
                return
            }
        }

        if let fallbackText, !fallbackText.isEmpty {
            let font = NSFont.systemFont(ofSize: pointSize, weight: .bold)
            drawCentered(fallbackText, font: font, color: color, in: rect)
        }
    }

    private static func drawCenteredVertically(_ text: String, font: NSFont, color: NSColor, x: CGFloat) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let str = NSAttributedString(string: text, attributes: attrs)
        let size = str.size()
        let y = floor((barHeight - size.height) / 2) + 0.5
        str.draw(at: NSPoint(x: x, y: y))
    }

    private static func drawCentered(
        _ text: String,
        font: NSFont,
        color: NSColor,
        kerning: CGFloat = 0,
        in rect: NSRect
    ) {
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if kerning != 0 { attrs[.kern] = kerning }
        let str = NSAttributedString(string: text, attributes: attrs)
        let size = str.size()
        let pt = NSPoint(
            x: rect.midX - size.width / 2,
            y: rect.midY - size.height / 2
        )
        str.draw(at: pt)
    }

    private static func measure(_ text: String, font: NSFont, kerning: CGFloat = 0) -> NSSize {
        var attrs: [NSAttributedString.Key: Any] = [.font: font]
        if kerning != 0 { attrs[.kern] = kerning }
        return (text as NSString).size(withAttributes: attrs)
    }

    // MARK: - Tidegauge Palette

    private static func primaryInk(isDark: Bool, alpha: CGFloat = 1.0) -> NSColor {
        isDark
            ? NSColor(white: 0.96, alpha: alpha)
            : NSColor(white: 0.10, alpha: alpha)
    }

    /// Percentages stay calm white/black when healthy (>50% left), and highlight
    /// warm amber / orange / coral red when quota gets tight (matching Tidegauge).
    private static func percentageColor(for percentRemaining: Double?, isStale: Bool, isDark: Bool) -> NSColor {
        let alpha: CGFloat = isStale ? 0.52 : 1.0
        guard let pct = percentRemaining else {
            return primaryInk(isDark: isDark, alpha: 0.55)
        }
        let fractionUsed = min(max(1.0 - pct / 100.0, 0), 1)
        guard fractionUsed >= Tokens.moderateThreshold else {
            return primaryInk(isDark: isDark, alpha: alpha)
        }
        return ringHealthColor(fractionUsed: fractionUsed, isDark: isDark).withAlphaComponent(alpha)
    }

    /// Full 4-tier Tidegauge semantic ring palette (emerald green -> amber -> orange -> coral red).
    private static func ringHealthColor(fractionUsed: Double, isDark: Bool) -> NSColor {
        if fractionUsed >= Tokens.criticalThreshold {
            return isDark
                ? NSColor(srgbRed: 0.98, green: 0.37, blue: 0.35, alpha: 1)
                : NSColor(srgbRed: 0.80, green: 0.16, blue: 0.16, alpha: 1)
        }
        if fractionUsed >= Tokens.warnThreshold {
            return isDark
                ? NSColor(srgbRed: 0.98, green: 0.58, blue: 0.22, alpha: 1)
                : NSColor(srgbRed: 0.82, green: 0.38, blue: 0.04, alpha: 1)
        }
        if fractionUsed >= Tokens.moderateThreshold {
            return isDark
                ? NSColor(srgbRed: 0.95, green: 0.74, blue: 0.28, alpha: 1)
                : NSColor(srgbRed: 0.74, green: 0.49, blue: 0.03, alpha: 1)
        }
        return isDark
            ? NSColor(srgbRed: 0.34, green: 0.84, blue: 0.48, alpha: 1)
            : NSColor(srgbRed: 0.11, green: 0.60, blue: 0.26, alpha: 1)
    }
}
#endif
