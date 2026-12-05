#if os(macOS)
import AppKit
import Foundation
import Observation
import OpenQuotaCore
import QuartzCore
import SwiftUI

enum ConfettiPreferences {
    static let enabledKey = "confettiOnQuotaReset"
    static let scopeKey = "confettiQuotaResetScope"
}

extension QuotaResetConfettiScope {
    var title: String {
        switch self {
        case .both: L("Weekly & hourly/daily", "Ukentlig samt time/dag")
        case .weekly: L("Weekly only", "Kun ukentlig")
        case .hourlyOrDaily: L("Hourly & daily only", "Kun time og dag")
        }
    }
}

/// Manages opt-in click-through desktop confetti celebrations when a quota resets.
/// Works in both bundled `.app` and unbundled `swift run` builds, never steals focus,
/// and releases its overlay window completely once the animation finishes.
@MainActor @Observable
final class ConfettiController {
    static let shared = ConfettiController()

    private var evaluator = QuotaResetConfettiEvaluator()
    private var activeSession: OverlaySession?

    private init() {}

    private var config: QuotaResetConfettiConfig {
        let defaults = UserDefaults.standard
        return QuotaResetConfettiConfig(
            enabled: defaults.bool(forKey: ConfettiPreferences.enabledKey),
            scope: .resolve(defaults.string(forKey: ConfettiPreferences.scopeKey) ?? "")
        )
    }

    /// Evaluates current snapshots (including scheduled `resetsAt` crossings) and
    /// celebrates any newly reset weekly or hourly/daily quota windows.
    func evaluate(snapshots: [UsageSnapshot], providerName: (String) -> String) {
        let events = evaluator.evaluate(snapshots: snapshots, config: config)
        guard !events.isEmpty else { return }
        celebrate(events: events, providerName: providerName)
    }

    /// Plays a live preview celebration for Settings.
    func preview(cadence: QuotaResetCadence) {
        let title: String = switch cadence {
        case .weekly:
            L("Weekly quota reset", "Ukentlig kvote nullstilt")
        case .hourlyOrDaily:
            L("Hourly / daily quota reset", "Time- / daglig kvote nullstilt")
        }
        let banner = ConfettiBannerModel(
            providerID: nil,
            providerName: nil,
            title: title,
            percentText: "100%",
            cadence: cadence
        )
        playOverlay(cadence: cadence, banner: banner)
    }

    func celebrate(events: [QuotaResetEvent], providerName: (String) -> String) {
        guard !events.isEmpty else { return }
        let cadence: QuotaResetCadence = events.contains { $0.cadence == .weekly }
            ? .weekly
            : .hourlyOrDaily
        let banner = Self.makeBanner(for: events, cadence: cadence, providerName: providerName)
        playOverlay(cadence: cadence, banner: banner)
    }

    private func playOverlay(cadence: QuotaResetCadence, banner: ConfettiBannerModel) {
        guard let screen = Self.targetScreen() else { return }
        activeSession?.teardown()
        let session = OverlaySession(screen: screen, cadence: cadence, banner: banner) { [weak self] finished in
            guard let self, self.activeSession === finished else { return }
            self.activeSession = nil
        }
        activeSession = session
        session.present()
    }

    private static func targetScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) }
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private static func makeBanner(
        for events: [QuotaResetEvent],
        cadence: QuotaResetCadence,
        providerName: (String) -> String
    ) -> ConfettiBannerModel {
        let uniqueAccounts = Set(events.map(\.accountID))
        if uniqueAccounts.count == 1, let first = events.first {
            let provider = providerName(first.providerID)
            let source: String
            if let label = first.accountLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
               !label.isEmpty,
               label.caseInsensitiveCompare(provider) != .orderedSame {
                source = "\(provider) · \(label)"
            } else {
                source = provider
            }
            var seenWindows = Set<String>()
            let windowLabels = events.compactMap { event -> String? in
                let translated = Localized.windowLabel(event.windowLabel)
                return seenWindows.insert(translated).inserted ? translated : nil
            }
            let joinedWindows = windowLabels.joined(separator: " & ")
            let title = L("\(source) · \(joinedWindows) reset",
                          "\(source) · \(joinedWindows) nullstilt")
            let minRemaining = events.map(\.percentRemaining).min() ?? 100
            return ConfettiBannerModel(
                providerID: first.providerID,
                providerName: provider,
                title: title,
                percentText: "\(minRemaining)%",
                cadence: cadence
            )
        }

        let uniqueProviders = Set(events.map(\.providerID))
        if uniqueProviders.count == 1, let first = events.first {
            let provider = providerName(first.providerID)
            let title = L("\(provider) · \(events.count) quotas reset",
                          "\(provider) · \(events.count) kvoter nullstilt")
            return ConfettiBannerModel(
                providerID: first.providerID,
                providerName: provider,
                title: title,
                percentText: "100%",
                cadence: cadence
            )
        }

        let title = L("\(events.count) quotas reset", "\(events.count) kvoter nullstilt")
        return ConfettiBannerModel(
            providerID: nil,
            providerName: nil,
            title: title,
            percentText: "100%",
            cadence: cadence
        )
    }
}

// MARK: - Overlay Panel & Lifecycle

private struct ConfettiBannerModel {
    var providerID: String?
    var providerName: String?
    var title: String
    var percentText: String
    var cadence: QuotaResetCadence
}

@MainActor
private final class OverlaySession {
    private let panel: ConfettiOverlayPanel
    private let canvasView: ConfettiCanvasView
    private let bannerState = BannerVisibilityState()
    private let onComplete: (OverlaySession) -> Void
    private var dismissTask: Task<Void, Never>?
    private var bannerHideTask: Task<Void, Never>?
    private var isTornDown = false

    init(
        screen: NSScreen,
        cadence: QuotaResetCadence,
        banner: ConfettiBannerModel,
        onComplete: @escaping (OverlaySession) -> Void
    ) {
        self.onComplete = onComplete

        let frame = screen.frame
        let menuBarHeight = max(frame.maxY - screen.visibleFrame.maxY, 24)
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        let panel = ConfettiOverlayPanel(contentRect: frame)
        let container = NSView(frame: NSRect(origin: .zero, size: frame.size))
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor

        let canvas = ConfettiCanvasView(
            frame: NSRect(origin: .zero, size: frame.size),
            menuBarInset: menuBarHeight,
            cadence: cadence,
            reduceMotion: reduceMotion
        )
        canvas.autoresizingMask = [.width, .height]
        container.addSubview(canvas)

        let bannerView = ConfettiBannerHostView(
            model: banner,
            visibility: bannerState,
            topInset: menuBarHeight + 12,
            reduceMotion: reduceMotion
        )
        let hostingView = NSHostingView(rootView: bannerView)
        hostingView.frame = NSRect(origin: .zero, size: frame.size)
        hostingView.autoresizingMask = [.width, .height]
        hostingView.wantsLayer = true
        hostingView.layer?.backgroundColor = NSColor.clear.cgColor
        container.addSubview(hostingView)

        panel.contentView = container
        self.panel = panel
        self.canvasView = canvas

        canvas.onFinished = { [weak self] in
            self?.finish()
        }
    }

    func present() {
        guard !isTornDown else { return }
        panel.orderFrontRegardless()
        canvasView.start()

        let holdDuration = canvasView.bannerHoldDuration
        bannerHideTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !self.isTornDown else { return }
            self.bannerState.visible = true
            try? await Task.sleep(for: .seconds(holdDuration))
            guard !self.isTornDown else { return }
            self.bannerState.visible = false
        }

        // Safety deadline guarantees panel teardown even if display links pause (e.g. sleep).
        let maxDuration = canvasView.totalDuration + 0.6
        dismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(maxDuration))
            self?.finish()
        }
    }

    func teardown() {
        guard !isTornDown else { return }
        isTornDown = true
        bannerHideTask?.cancel()
        bannerHideTask = nil
        dismissTask?.cancel()
        dismissTask = nil
        canvasView.stop()
        panel.orderOut(nil)
        panel.close()
    }

    private func finish() {
        guard !isTornDown else { return }
        teardown()
        onComplete(self)
    }
}

private final class ConfettiOverlayPanel: NSPanel {
    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        level = .statusBar
        collectionBehavior = [
            .canJoinAllSpaces,
            .fullScreenAuxiliary,
            .stationary,
            .ignoresCycle,
            .transient
        ]
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Floating Reset Pill

@MainActor @Observable
private final class BannerVisibilityState {
    var visible = false
}

private struct ConfettiBannerHostView: View {
    var model: ConfettiBannerModel
    var visibility: BannerVisibilityState
    var topInset: CGFloat
    var reduceMotion: Bool

    var body: some View {
        VStack {
            ConfettiBannerPill(model: model)
                .opacity(visibility.visible ? 1 : 0)
                .scaleEffect(visibility.visible ? 1 : (reduceMotion ? 1 : 0.92))
                .offset(y: visibility.visible ? 0 : (reduceMotion ? 0 : -10))
                .animation(
                    reduceMotion
                        ? .easeInOut(duration: 0.25)
                        : .spring(response: 0.36, dampingFraction: 0.76),
                    value: visibility.visible
                )
                .padding(.top, topInset)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

private struct ConfettiBannerPill: View {
    @Environment(\.colorScheme) private var colorScheme
    var model: ConfettiBannerModel

    private var accentColor: Color {
        switch model.cadence {
        case .weekly:
            colorScheme == .dark
                ? Color(red: 0.98, green: 0.78, blue: 0.28)
                : Color(red: 0.80, green: 0.52, blue: 0.04)
        case .hourlyOrDaily:
            Tokens.healthColor(fractionUsed: 0, colorScheme: colorScheme)
        }
    }

    private var emerald: Color {
        Tokens.healthColor(fractionUsed: 0, colorScheme: colorScheme)
    }

    var body: some View {
        let isDark = colorScheme == .dark
        let shape = Capsule(style: .continuous)
        HStack(spacing: 8) {
            if let providerID = model.providerID, let name = model.providerName {
                ProviderGlyph(providerID: providerID, name: name, size: 20)
            } else {
                ZStack {
                    Circle()
                        .fill(accentColor.opacity(isDark ? 0.22 : 0.14))
                    Image(systemName: model.cadence == .weekly ? "sparkles" : "party.popper.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(accentColor)
                }
                .frame(width: 20, height: 20)
            }

            Text(model.title)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            Text(model.percentText)
                .font(.system(size: 11, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(emerald)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(emerald.opacity(isDark ? 0.18 : 0.13), in: Capsule(style: .continuous))
        }
        .padding(.leading, 8)
        .padding(.trailing, 10)
        .padding(.vertical, 7)
        .background {
            ZStack {
                shape.fill(Color(nsColor: .windowBackgroundColor).opacity(isDark ? 0.52 : 0.72))
                shape.fill(.ultraThinMaterial)
                LinearGradient(
                    colors: [
                        accentColor.opacity(isDark ? 0.16 : 0.10),
                        Color.clear
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
                .clipShape(shape)
            }
        }
        .overlay {
            shape.strokeBorder(
                LinearGradient(
                    colors: [
                        accentColor.opacity(isDark ? 0.42 : 0.30),
                        (isDark ? Color.white : Color.black).opacity(isDark ? 0.14 : 0.10)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 1
            )
        }
        .shadow(color: Color.black.opacity(isDark ? 0.38 : 0.16), radius: 14, y: 6)
    }
}

// MARK: - CoreGraphics Confetti Renderer

private final class ConfettiCanvasView: NSView {
    private enum ShapeKind: CaseIterable {
        case rectangle
        case ribbon
        case circle
        case diamond
        case sparkle
    }

    private struct Particle {
        var x: CGFloat
        var y: CGFloat
        var vx: CGFloat
        var vy: CGFloat
        var gravity: CGFloat
        var drag: CGFloat
        var terminalFall: CGFloat
        var width: CGFloat
        var height: CGFloat
        var roll: CGFloat
        var rollSpeed: CGFloat
        var tilt: CGFloat
        var tiltSpeed: CGFloat
        var swayAmplitude: CGFloat
        var swayFrequency: CGFloat
        var swayPhase: CGFloat
        var delay: Double
        var lifetime: Double
        var shape: ShapeKind
        var frontColor: CGColor
        var backColor: CGColor
    }

    let totalDuration: Double
    let bannerHoldDuration: Double
    var onFinished: (() -> Void)?

    private let menuBarInset: CGFloat
    private let cadence: QuotaResetCadence
    private let reduceMotion: Bool
    private var particles: [Particle] = []
    private var displayLink: CADisplayLink?
    private var startTime: CFTimeInterval = 0
    private var lastFrameTime: CFTimeInterval = 0
    private var elapsed: Double = 0
    private var isRunning = false

    init(
        frame: NSRect,
        menuBarInset: CGFloat,
        cadence: QuotaResetCadence,
        reduceMotion: Bool
    ) {
        self.menuBarInset = menuBarInset
        self.cadence = cadence
        self.reduceMotion = reduceMotion
        if reduceMotion {
            self.totalDuration = 2.3
            self.bannerHoldDuration = 1.75
        } else {
            self.totalDuration = cadence == .weekly ? 4.1 : 3.1
            self.bannerHoldDuration = cadence == .weekly ? 3.2 : 2.35
        }
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        spawnParticles()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    func start() {
        guard !isRunning else { return }
        isRunning = true
        startTime = CACurrentMediaTime()
        lastFrameTime = startTime
        elapsed = 0

        let link = displayLink(target: self, selector: #selector(handleDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        isRunning = false
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func handleDisplayLink(_ link: CADisplayLink) {
        guard isRunning else { return }
        let now = CACurrentMediaTime()
        let dt = min(max(now - lastFrameTime, 1.0 / 240.0), 1.0 / 20.0)
        lastFrameTime = now
        elapsed = now - startTime

        stepParticles(dt: dt)
        needsDisplay = true

        if elapsed >= totalDuration {
            stop()
            onFinished?()
        }
    }

    private func spawnParticles() {
        let width = max(bounds.width, 640)
        let palette = Self.palette(for: cadence)

        if reduceMotion {
            let count = cadence == .weekly ? 34 : 24
            particles = (0..<count).map { idx in
                let color = palette[idx % palette.count]
                let spreadX = width * 0.5 + CGFloat.random(in: -220...220)
                let startY = menuBarInset + CGFloat.random(in: 4...46)
                let size = CGFloat.random(in: 5...9)
                return Particle(
                    x: spreadX,
                    y: startY,
                    vx: CGFloat.random(in: -14...14),
                    vy: CGFloat.random(in: 12...28),
                    gravity: 6,
                    drag: 1.2,
                    terminalFall: 36,
                    width: size,
                    height: size,
                    roll: CGFloat.random(in: 0...(2 * .pi)),
                    rollSpeed: CGFloat.random(in: -0.4...0.4),
                    tilt: 0,
                    tiltSpeed: 0,
                    swayAmplitude: CGFloat.random(in: 4...10),
                    swayFrequency: CGFloat.random(in: 1.0...1.8),
                    swayPhase: CGFloat.random(in: 0...(2 * .pi)),
                    delay: Double.random(in: 0...0.25),
                    lifetime: Double.random(in: 1.4...2.0),
                    shape: idx.isMultiple(of: 2) ? .circle : .sparkle,
                    frontColor: color.front,
                    backColor: color.back
                )
            }
            return
        }

        var list: [Particle] = []
        switch cadence {
        case .hourlyOrDaily:
            // Two crisp bursts below the menu bar + light central fan.
            list.reserveCapacity(98)
            addBurst(
                into: &list,
                count: 40,
                originX: width * 0.34,
                originY: menuBarInset,
                spreadX: width * 0.10,
                angleRange: (0.20 * .pi)...(0.75 * .pi),
                speedRange: 210...560,
                delayRange: 0...0.08,
                lifetimeRange: 2.1...2.9,
                palette: palette
            )
            addBurst(
                into: &list,
                count: 40,
                originX: width * 0.66,
                originY: menuBarInset,
                spreadX: width * 0.10,
                angleRange: (0.25 * .pi)...(0.80 * .pi),
                speedRange: 210...560,
                delayRange: 0...0.08,
                lifetimeRange: 2.1...2.9,
                palette: palette
            )
            addBurst(
                into: &list,
                count: 18,
                originX: width * 0.50,
                originY: menuBarInset,
                spreadX: width * 0.24,
                angleRange: (0.32 * .pi)...(0.68 * .pi),
                speedRange: 140...380,
                delayRange: 0.04...0.16,
                lifetimeRange: 2.0...2.8,
                palette: palette
            )

        case .weekly:
            // Grand 3-point celebration + staggered shimmering second wave.
            list.reserveCapacity(176)
            addBurst(
                into: &list,
                count: 48,
                originX: width * 0.22,
                originY: menuBarInset,
                spreadX: width * 0.09,
                angleRange: (0.16 * .pi)...(0.72 * .pi),
                speedRange: 240...680,
                delayRange: 0...0.09,
                lifetimeRange: 2.8...3.8,
                palette: palette
            )
            addBurst(
                into: &list,
                count: 48,
                originX: width * 0.50,
                originY: menuBarInset,
                spreadX: width * 0.14,
                angleRange: (0.18 * .pi)...(0.82 * .pi),
                speedRange: 240...660,
                delayRange: 0...0.09,
                lifetimeRange: 2.8...3.8,
                palette: palette
            )
            addBurst(
                into: &list,
                count: 48,
                originX: width * 0.78,
                originY: menuBarInset,
                spreadX: width * 0.09,
                angleRange: (0.28 * .pi)...(0.84 * .pi),
                speedRange: 240...680,
                delayRange: 0...0.09,
                lifetimeRange: 2.8...3.8,
                palette: palette
            )
            // Staggered second cascade across the upper screen.
            addBurst(
                into: &list,
                count: 32,
                originX: width * 0.50,
                originY: menuBarInset,
                spreadX: width * 0.36,
                angleRange: (0.34 * .pi)...(0.66 * .pi),
                speedRange: 150...420,
                delayRange: 0.20...0.42,
                lifetimeRange: 2.6...3.5,
                palette: palette
            )
        }

        particles = list
    }

    private func addBurst(
        into list: inout [Particle],
        count: Int,
        originX: CGFloat,
        originY: CGFloat,
        spreadX: CGFloat,
        angleRange: ClosedRange<CGFloat>,
        speedRange: ClosedRange<CGFloat>,
        delayRange: ClosedRange<Double>,
        lifetimeRange: ClosedRange<Double>,
        palette: [(front: CGColor, back: CGColor)]
    ) {
        let shapes: [ShapeKind] = cadence == .weekly
            ? [.rectangle, .rectangle, .ribbon, .ribbon, .circle, .diamond, .sparkle]
            : [.rectangle, .rectangle, .ribbon, .circle, .diamond]

        for i in 0..<count {
            let color = palette[Int.random(in: 0..<palette.count)]
            let shape = shapes[i % shapes.count]
            let angle = CGFloat.random(in: angleRange)
            let speed = CGFloat.random(in: speedRange)

            let (w, h): (CGFloat, CGFloat) = switch shape {
            case .rectangle:
                (CGFloat.random(in: 8...13), CGFloat.random(in: 4.5...7))
            case .ribbon:
                (CGFloat.random(in: 12...17), CGFloat.random(in: 3.2...4.6))
            case .circle:
                {
                    let d = CGFloat.random(in: 5.5...8.5)
                    return (d, d)
                }()
            case .diamond:
                {
                    let s = CGFloat.random(in: 7...10)
                    return (s, s)
                }()
            case .sparkle:
                {
                    let s = CGFloat.random(in: 8...12)
                    return (s, s)
                }()
            }

            list.append(Particle(
                x: originX + CGFloat.random(in: -spreadX...spreadX),
                y: originY - CGFloat.random(in: 0...14),
                vx: cos(angle) * speed,
                vy: sin(angle) * speed * 0.72,
                gravity: CGFloat.random(in: 300...440),
                drag: CGFloat.random(in: 1.55...2.35),
                terminalFall: CGFloat.random(in: 150...255),
                width: w,
                height: h,
                roll: CGFloat.random(in: 0...(2 * .pi)),
                rollSpeed: CGFloat.random(in: -5.2...5.2),
                tilt: CGFloat.random(in: 0...(2 * .pi)),
                tiltSpeed: CGFloat.random(in: 5.5...11.5) * (Bool.random() ? 1 : -1),
                swayAmplitude: CGFloat.random(in: 22...58),
                swayFrequency: CGFloat.random(in: 2.2...4.4),
                swayPhase: CGFloat.random(in: 0...(2 * .pi)),
                delay: Double.random(in: delayRange),
                lifetime: Double.random(in: lifetimeRange),
                shape: shape,
                frontColor: color.front,
                backColor: color.back
            ))
        }
    }

    private func stepParticles(dt: Double) {
        let dtCG = CGFloat(dt)
        for index in particles.indices {
            let age = elapsed - particles[index].delay
            guard age > 0, age <= particles[index].lifetime else { continue }

            let dragFactor = exp(-particles[index].drag * dtCG)
            particles[index].vx *= dragFactor
            particles[index].vy = min(
                particles[index].vy * dragFactor + particles[index].gravity * dtCG,
                particles[index].terminalFall
            )

            let swayVx = particles[index].swayAmplitude
                * cos(CGFloat(age) * particles[index].swayFrequency + particles[index].swayPhase)
            particles[index].x += (particles[index].vx + swayVx) * dtCG
            particles[index].y += particles[index].vy * dtCG
            particles[index].roll += particles[index].rollSpeed * dtCG
            particles[index].tilt += particles[index].tiltSpeed * dtCG
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(dirtyRect)
        ctx.setShouldAntialias(true)

        let maxHeight = bounds.height

        for particle in particles {
            let age = elapsed - particle.delay
            guard age > 0, age < particle.lifetime else { continue }
            guard particle.y < maxHeight + 24 else { continue }

            let progress = age / particle.lifetime
            var alpha: CGFloat = 1
            if age < 0.12 {
                alpha = CGFloat(age / 0.12)
            } else if progress > 0.72 {
                alpha = CGFloat(max(0, (1 - progress) / 0.28))
            }
            if particle.y > maxHeight * 0.84 {
                let edgeFade = max(0, (maxHeight - particle.y) / (maxHeight * 0.16))
                alpha *= edgeFade
            }
            guard alpha > 0.01 else { continue }

            let tiltCos = reduceMotion ? 1.0 : cos(particle.tilt)
            let tiltScaleY = reduceMotion ? 1.0 : max(abs(tiltCos), 0.15)
            let color = tiltCos >= 0 ? particle.frontColor : particle.backColor

            ctx.saveGState()
            ctx.translateBy(x: particle.x, y: particle.y)
            ctx.rotate(by: particle.roll)
            ctx.scaleBy(x: 1, y: tiltScaleY)
            ctx.setAlpha(alpha)
            ctx.setFillColor(color)

            switch particle.shape {
            case .rectangle, .ribbon:
                let rect = CGRect(
                    x: -particle.width * 0.5,
                    y: -particle.height * 0.5,
                    width: particle.width,
                    height: particle.height
                )
                let radius = min(particle.width, particle.height) * 0.28
                let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
                ctx.addPath(path)
                ctx.fillPath()

            case .circle:
                let rect = CGRect(
                    x: -particle.width * 0.5,
                    y: -particle.height * 0.5,
                    width: particle.width,
                    height: particle.height
                )
                ctx.fillEllipse(in: rect)

            case .diamond:
                let hw = particle.width * 0.5
                let hh = particle.height * 0.5
                ctx.beginPath()
                ctx.move(to: CGPoint(x: 0, y: -hh))
                ctx.addLine(to: CGPoint(x: hw, y: 0))
                ctx.addLine(to: CGPoint(x: 0, y: hh))
                ctx.addLine(to: CGPoint(x: -hw, y: 0))
                ctx.closePath()
                ctx.fillPath()

            case .sparkle:
                let outer = particle.width * 0.55
                let inner = outer * 0.28
                ctx.beginPath()
                ctx.move(to: CGPoint(x: 0, y: -outer))
                ctx.addLine(to: CGPoint(x: inner, y: -inner))
                ctx.addLine(to: CGPoint(x: outer, y: 0))
                ctx.addLine(to: CGPoint(x: inner, y: inner))
                ctx.addLine(to: CGPoint(x: 0, y: outer))
                ctx.addLine(to: CGPoint(x: -inner, y: inner))
                ctx.addLine(to: CGPoint(x: -outer, y: 0))
                ctx.addLine(to: CGPoint(x: -inner, y: -inner))
                ctx.closePath()
                ctx.fillPath()
            }

            ctx.restoreGState()
        }
    }

    private static func palette(for cadence: QuotaResetCadence) -> [(front: CGColor, back: CGColor)] {
        let baseRGB: [(CGFloat, CGFloat, CGFloat)]
        switch cadence {
        case .hourlyOrDaily:
            baseRGB = [
                (0.24, 0.84, 0.54), // Emerald (OpenQuota healthy)
                (0.22, 0.74, 0.97), // Sky azure
                (0.98, 0.75, 0.22), // Warm gold
                (0.98, 0.45, 0.55), // Coral rose
                (0.66, 0.55, 0.98), // Violet
                (0.20, 0.85, 0.78), // Mint teal
            ]
        case .weekly:
            baseRGB = [
                (0.99, 0.84, 0.26), // Champagne gold
                (0.96, 0.65, 0.14), // Deep amber gold
                (0.22, 0.85, 0.52), // Vibrant emerald
                (0.24, 0.74, 0.98), // Electric sky
                (0.96, 0.36, 0.52), // Festive rose
                (0.64, 0.48, 0.98), // Iris violet
                (0.98, 0.97, 0.92), // Pearl highlight
            ]
        }

        return baseRGB.map { r, g, b in
            let front = NSColor(srgbRed: r, green: g, blue: b, alpha: 0.96).cgColor
            let back = NSColor(
                srgbRed: r * 0.76,
                green: g * 0.76,
                blue: b * 0.76,
                alpha: 0.92
            ).cgColor
            return (front, back)
        }
    }
}
#endif
